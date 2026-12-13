import Accelerate
import AVFoundation
import Foundation

struct EffectParam: Identifiable {
    var id: String
    var name: String
    var range: ClosedRange<Double> = 0...1
    var defaultValue: Double = 0
    var step: Double = 0.01
    var unit: String = ""
    var choices: [String]? = nil      // shows a picker; value is the index
    var isToggle = false
}

enum EffectCategory: String, CaseIterable { case effect = "Effect", generate = "Generate", analyze = "Analyze" }

struct EffectContext {
    var noiseProfile: [Float]?
}

struct EffectSpec: Identifiable {
    var id: String
    var name: String
    var category: EffectCategory
    var group: String
    var symbol: String
    var params: [EffectParam] = []
    var summary: String = ""
    /// Effects: transforms the selected audio. Generators: input is empty, returns new audio.
    var process: ([[Float]], Double, [String: Double], EffectContext) throws -> [[Float]]

    func defaults() -> [String: Double] {
        Dictionary(uniqueKeysWithValues: params.map { ($0.id, $0.defaultValue) })
    }
}

enum EffectError: LocalizedError {
    case needsNoiseProfile, tooShort
    var errorDescription: String? {
        switch self {
        case .needsNoiseProfile: return "Select a few seconds of pure noise and tap “Get Noise Profile” first."
        case .tooShort: return "The selection is too short for this effect."
        }
    }
}

enum EffectCatalog {
    static let all: [EffectSpec] = effects + generators

    static let effects: [EffectSpec] = [
        // Volume & dynamics
        EffectSpec(id: "amplify", name: "Amplify", category: .effect, group: "Volume and Compression", symbol: "speaker.wave.3",
                   params: [EffectParam(id: "gain", name: "Gain", range: -48...48, defaultValue: 3, step: 0.1, unit: "dB")],
                   summary: "Raise or lower the volume.") { x, _, p, _ in
            let g = DSP.gain(p["gain"]!); return x.map { vDSP.multiply(g, $0) }
        },
        EffectSpec(id: "normalize", name: "Normalize", category: .effect, group: "Volume and Compression", symbol: "waveform.path.ecg",
                   params: [EffectParam(id: "peak", name: "Peak amplitude", range: -24...0, defaultValue: -1, step: 0.1, unit: "dB"),
                            EffectParam(id: "dc", name: "Remove DC offset", defaultValue: 1, isToggle: true),
                            EffectParam(id: "indep", name: "Normalize channels independently", defaultValue: 0, isToggle: true)],
                   summary: "Scale so the loudest peak hits a target.") { x, _, p, _ in
            var y = x
            if p["dc"]! > 0.5 { y = y.map { c in c.isEmpty ? c : vDSP.add(-vDSP.mean(c), c) } }
            let target = DSP.gain(p["peak"]!)
            if p["indep"]! > 0.5 {
                return y.map { c in let pk = c.isEmpty ? 0 : vDSP.maximumMagnitude(c); return pk > 0 ? vDSP.multiply(target / pk, c) : c }
            }
            let pk = DSP.peak(y)
            return pk > 0 ? y.map { vDSP.multiply(target / pk, $0) } : y
        },
        EffectSpec(id: "loudness", name: "Loudness Normalization", category: .effect, group: "Volume and Compression", symbol: "dial.medium",
                   params: [EffectParam(id: "lufs", name: "Target loudness", range: -36 ... -5, defaultValue: -14, step: 0.5, unit: "LUFS"),
                            EffectParam(id: "ceiling", name: "Peak ceiling", range: -6...0, defaultValue: -1, step: 0.1, unit: "dB")],
                   summary: "Match perceived loudness (ITU-R BS.1770).") { x, rate, p, _ in
            let now = DSP.integratedLUFS(x, rate: rate)
            guard now.isFinite else { return x }
            var g = DSP.gain(p["lufs"]! - now)
            let pk = DSP.peak(x) * g, ceil = DSP.gain(p["ceiling"]!)
            if pk > ceil { g *= ceil / pk }
            return x.map { vDSP.multiply(g, $0) }
        },
        EffectSpec(id: "compressor", name: "Compressor", category: .effect, group: "Volume and Compression", symbol: "rectangle.compress.vertical",
                   params: [EffectParam(id: "thresh", name: "Threshold", range: -60...0, defaultValue: -18, step: 0.5, unit: "dB"),
                            EffectParam(id: "ratio", name: "Ratio", range: 1...20, defaultValue: 4, step: 0.1, unit: ":1"),
                            EffectParam(id: "attack", name: "Attack", range: 0.1...200, defaultValue: 10, step: 0.1, unit: "ms"),
                            EffectParam(id: "release", name: "Release", range: 10...2000, defaultValue: 150, step: 1, unit: "ms"),
                            EffectParam(id: "makeup", name: "Make-up gain", range: 0...24, defaultValue: 0, step: 0.1, unit: "dB")],
                   summary: "Even out loud and quiet parts.") { x, rate, p, _ in
            compress(x, rate: rate, thresh: p["thresh"]!, ratio: p["ratio"]!, attack: p["attack"]!, release: p["release"]!, makeup: p["makeup"]!)
        },
        EffectSpec(id: "limiter", name: "Limiter", category: .effect, group: "Volume and Compression", symbol: "arrow.down.to.line",
                   params: [EffectParam(id: "input", name: "Input gain", range: 0...24, defaultValue: 0, step: 0.1, unit: "dB"),
                            EffectParam(id: "ceiling", name: "Limit to", range: -12...0, defaultValue: -1, step: 0.1, unit: "dB"),
                            EffectParam(id: "release", name: "Release", range: 1...1000, defaultValue: 50, step: 1, unit: "ms")],
                   summary: "Brickwall limiter with 5 ms look-ahead.") { x, rate, p, _ in
            limit(x, rate: rate, input: p["input"]!, ceiling: p["ceiling"]!, release: p["release"]!)
        },
        EffectSpec(id: "gate", name: "Noise Gate", category: .effect, group: "Noise Removal and Repair", symbol: "door.left.hand.closed",
                   params: [EffectParam(id: "thresh", name: "Gate threshold", range: -96...0, defaultValue: -40, step: 0.5, unit: "dB"),
                            EffectParam(id: "reduce", name: "Level reduction", range: -100...0, defaultValue: -24, step: 0.5, unit: "dB"),
                            EffectParam(id: "attack", name: "Attack", range: 0.1...100, defaultValue: 2, step: 0.1, unit: "ms"),
                            EffectParam(id: "release", name: "Release", range: 5...2000, defaultValue: 100, step: 1, unit: "ms")]) { x, rate, p, _ in
            gate(x, rate: rate, thresh: p["thresh"]!, reduce: p["reduce"]!, attack: p["attack"]!, release: p["release"]!)
        },
        // Fades
        EffectSpec(id: "fadein", name: "Fade In", category: .effect, group: "Fading", symbol: "arrow.up.right",
                   params: [EffectParam(id: "curve", name: "Curve", defaultValue: 0, choices: ["Linear", "Logarithmic", "Exponential", "S-Curve"])]) { x, _, p, _ in
            fade(x, fadeIn: true, curve: Int(p["curve"]!))
        },
        EffectSpec(id: "fadeout", name: "Fade Out", category: .effect, group: "Fading", symbol: "arrow.down.right",
                   params: [EffectParam(id: "curve", name: "Curve", defaultValue: 0, choices: ["Linear", "Logarithmic", "Exponential", "S-Curve"])]) { x, _, p, _ in
            fade(x, fadeIn: false, curve: Int(p["curve"]!))
        },
        // EQ & filters
        EffectSpec(id: "basstreble", name: "Bass and Treble", category: .effect, group: "EQ and Filters", symbol: "slider.vertical.3",
                   params: [EffectParam(id: "bass", name: "Bass", range: -30...30, defaultValue: 0, step: 0.1, unit: "dB"),
                            EffectParam(id: "treble", name: "Treble", range: -30...30, defaultValue: 0, step: 0.1, unit: "dB"),
                            EffectParam(id: "gain", name: "Volume", range: -30...30, defaultValue: 0, step: 0.1, unit: "dB")]) { x, rate, p, _ in
            let lo = Biquad(.lowShelf, freq: 250, rate: rate, gainDB: p["bass"]!)
            let hi = Biquad(.highShelf, freq: 4000, rate: rate, gainDB: p["treble"]!)
            let g = DSP.gain(p["gain"]!)
            return x.map { c in var y = c; lo.process(&y); hi.process(&y); return vDSP.multiply(g, y) }
        },
        EffectSpec(id: "geq", name: "Graphic EQ", category: .effect, group: "EQ and Filters", symbol: "slider.horizontal.3",
                   params: [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map {
                       EffectParam(id: "b\($0)", name: $0 >= 1000 ? "\($0 / 1000) kHz" : "\($0) Hz", range: -20...20, defaultValue: 0, step: 0.1, unit: "dB")
                   }) { x, rate, p, _ in
            let freqs = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
            let filters = freqs.compactMap { f -> Biquad? in
                let g = p["b\(f)"] ?? 0
                return abs(g) < 0.05 ? nil : Biquad(.peak, freq: Double(f), rate: rate, q: 1.41, gainDB: g)
            }
            return x.map { c in var y = c; filters.forEach { $0.process(&y) }; return y }
        },
        EffectSpec(id: "lowpass", name: "Low-Pass Filter", category: .effect, group: "EQ and Filters", symbol: "line.diagonal",
                   params: [EffectParam(id: "freq", name: "Frequency", range: 20...20000, defaultValue: 1000, step: 1, unit: "Hz"),
                            EffectParam(id: "slope", name: "Rolloff", defaultValue: 1, choices: ["12 dB/oct", "24 dB/oct", "48 dB/oct"])]) { x, rate, p, _ in
            cascade(x, Biquad(.lowpass, freq: p["freq"]!, rate: rate), stages: [1, 2, 4][Int(p["slope"]!)])
        },
        EffectSpec(id: "highpass", name: "High-Pass Filter", category: .effect, group: "EQ and Filters", symbol: "line.diagonal",
                   params: [EffectParam(id: "freq", name: "Frequency", range: 10...20000, defaultValue: 80, step: 1, unit: "Hz"),
                            EffectParam(id: "slope", name: "Rolloff", defaultValue: 1, choices: ["12 dB/oct", "24 dB/oct", "48 dB/oct"])]) { x, rate, p, _ in
            cascade(x, Biquad(.highpass, freq: p["freq"]!, rate: rate), stages: [1, 2, 4][Int(p["slope"]!)])
        },
        EffectSpec(id: "notch", name: "Notch Filter", category: .effect, group: "EQ and Filters", symbol: "line.diagonal",
                   params: [EffectParam(id: "freq", name: "Frequency", range: 20...20000, defaultValue: 60, step: 1, unit: "Hz"),
                            EffectParam(id: "q", name: "Q", range: 0.1...30, defaultValue: 10, step: 0.1)]) { x, rate, p, _ in
            let f = Biquad(.peak, freq: p["freq"]!, rate: rate, q: p["q"]!, gainDB: -60)
            return x.map { c in var y = c; f.process(&y); return y }
        },
        // Noise
        EffectSpec(id: "noisereduce", name: "Noise Reduction", category: .effect, group: "Noise Removal and Repair", symbol: "wand.and.stars",
                   params: [EffectParam(id: "reduce", name: "Noise reduction", range: 0...48, defaultValue: 12, step: 0.5, unit: "dB"),
                            EffectParam(id: "sens", name: "Sensitivity", range: 0...24, defaultValue: 6, step: 0.1),
                            EffectParam(id: "smooth", name: "Frequency smoothing", range: 0...12, defaultValue: 3, step: 1, unit: "bands")],
                   summary: "Spectral noise reduction. Capture a noise profile first.") { x, rate, p, ctx in
            guard let prof = ctx.noiseProfile else { throw EffectError.needsNoiseProfile }
            return x.map { NoiseReducer.reduce($0, profile: prof, reductionDB: p["reduce"]!, sensitivity: p["sens"]!, smoothBands: Int(p["smooth"]!)) }
        },
        EffectSpec(id: "dcoffset", name: "Remove DC Offset", category: .effect, group: "Noise Removal and Repair", symbol: "minus") { x, _, _, _ in
            x.map { c in c.isEmpty ? c : vDSP.add(-vDSP.mean(c), c) }
        },
        EffectSpec(id: "clipfix", name: "Clip Fix", category: .effect, group: "Noise Removal and Repair", symbol: "bandage",
                   params: [EffectParam(id: "thresh", name: "Clipping threshold", range: 50...100, defaultValue: 95, step: 0.5, unit: "%"),
                            EffectParam(id: "reduce", name: "Reduce amplitude", range: -12...0, defaultValue: -6, step: 0.1, unit: "dB")]) { x, _, p, _ in
            clipFix(x, threshold: Float(p["thresh"]! / 100), reduceDB: p["reduce"]!)
        },
        // Pitch & tempo
        EffectSpec(id: "tempo", name: "Change Tempo", category: .effect, group: "Pitch and Tempo", symbol: "metronome",
                   params: [EffectParam(id: "pct", name: "Tempo change", range: -75...300, defaultValue: 0, step: 0.1, unit: "%")],
                   summary: "Speed up or slow down without changing pitch.") { x, rate, p, _ in
            let r = 1 + p["pct"]! / 100
            let u = AVAudioUnitTimePitch(); u.rate = Float(r); u.overlap = 32
            return try OfflineAU.process(x, rate: rate, units: [u], outputFrames: Int(Double(x.first?.count ?? 0) / r))
        },
        EffectSpec(id: "pitch", name: "Change Pitch", category: .effect, group: "Pitch and Tempo", symbol: "music.note",
                   params: [EffectParam(id: "semi", name: "Semitones", range: -24...24, defaultValue: 0, step: 0.01, unit: "st")],
                   summary: "Change pitch without changing tempo.") { x, rate, p, _ in
            let u = AVAudioUnitTimePitch(); u.pitch = Float(p["semi"]! * 100); u.overlap = 32
            return try OfflineAU.process(x, rate: rate, units: [u], outputFrames: x.first?.count ?? 0)
        },
        EffectSpec(id: "speed", name: "Change Speed and Pitch", category: .effect, group: "Pitch and Tempo", symbol: "hare",
                   params: [EffectParam(id: "pct", name: "Speed change", range: -90...400, defaultValue: 0, step: 0.1, unit: "%")]) { x, _, p, _ in
            let r = 1 + p["pct"]! / 100
            return x.map { DSP.varispeed($0, ratio: r) }
        },
        EffectSpec(id: "bpmstretch", name: "Change BPM", category: .effect, group: "Pitch and Tempo", symbol: "metronome.fill",
                   params: [EffectParam(id: "from", name: "From BPM", range: 30...400, defaultValue: 120, step: 0.001),
                            EffectParam(id: "to", name: "To BPM", range: 30...400, defaultValue: 128, step: 0.001)],
                   summary: "Retime a song to an exact BPM — handy for charts.") { x, rate, p, _ in
            let r = p["to"]! / p["from"]!
            let u = AVAudioUnitTimePitch(); u.rate = Float(r); u.overlap = 32
            return try OfflineAU.process(x, rate: rate, units: [u], outputFrames: Int(Double(x.first?.count ?? 0) / r))
        },
        // Delay & reverb
        EffectSpec(id: "echo", name: "Echo", category: .effect, group: "Delay and Reverb", symbol: "dot.radiowaves.right",
                   params: [EffectParam(id: "delay", name: "Delay time", range: 0.01...5, defaultValue: 0.25, step: 0.001, unit: "s"),
                            EffectParam(id: "decay", name: "Decay factor", range: 0...0.95, defaultValue: 0.5, step: 0.01)]) { x, rate, p, _ in
            let d = Int(p["delay"]! * rate), k = Float(p["decay"]!)
            return x.map { c in var y = c; if d > 0 { for i in d..<y.count { y[i] += y[i - d] * k } }; return y }
        },
        EffectSpec(id: "reverb", name: "Reverb", category: .effect, group: "Delay and Reverb", symbol: "building.columns",
                   params: [EffectParam(id: "preset", name: "Room", defaultValue: 4,
                                        choices: ["Small Room", "Medium Room", "Large Room", "Medium Hall", "Large Hall", "Plate", "Cathedral", "Large Chamber"]),
                            EffectParam(id: "wet", name: "Wet mix", range: 0...100, defaultValue: 35, step: 1, unit: "%")]) { x, rate, p, _ in
            let presets: [AVAudioUnitReverbPreset] = [.smallRoom, .mediumRoom, .largeRoom, .mediumHall, .largeHall, .plate, .cathedral, .largeChamber]
            let u = AVAudioUnitReverb(); u.loadFactoryPreset(presets[Int(p["preset"]!)]); u.wetDryMix = Float(p["wet"]!)
            return try OfflineAU.process(x, rate: rate, units: [u], outputFrames: x.first?.count ?? 0)
        },
        EffectSpec(id: "delay", name: "Tape Delay", category: .effect, group: "Delay and Reverb", symbol: "repeat",
                   params: [EffectParam(id: "time", name: "Delay", range: 0.01...2, defaultValue: 0.375, step: 0.001, unit: "s"),
                            EffectParam(id: "fb", name: "Feedback", range: -100...100, defaultValue: 40, step: 1, unit: "%"),
                            EffectParam(id: "lp", name: "Low-pass cutoff", range: 200...16000, defaultValue: 8000, step: 10, unit: "Hz"),
                            EffectParam(id: "wet", name: "Wet mix", range: 0...100, defaultValue: 30, step: 1, unit: "%")]) { x, rate, p, _ in
            let u = AVAudioUnitDelay(); u.delayTime = p["time"]!; u.feedback = Float(p["fb"]!)
            u.lowPassCutoff = Float(p["lp"]!); u.wetDryMix = Float(p["wet"]!)
            return try OfflineAU.process(x, rate: rate, units: [u], outputFrames: x.first?.count ?? 0)
        },
        // Distortion & modulation
        EffectSpec(id: "distortion", name: "Distortion", category: .effect, group: "Distortion and Modulation", symbol: "bolt",
                   params: [EffectParam(id: "preset", name: "Type", defaultValue: 0,
                                        choices: ["Drums Bit Brush", "Drums Buffer Beats", "Drums LoFi", "Broken Speaker", "Cellphone Concert", "Decimated", "Distorted Cubed", "Distorted Funk", "Multi Echo", "Radio Tower", "Waves", "Overdrive"]),
                            EffectParam(id: "wet", name: "Wet mix", range: 0...100, defaultValue: 50, step: 1, unit: "%")]) { x, rate, p, _ in
            let presets: [AVAudioUnitDistortionPreset] = [.drumsBitBrush, .drumsBufferBeats, .drumsLoFi, .multiBrokenSpeaker, .multiCellphoneConcert,
                                                          .multiDecimated1, .multiDistortedCubed, .multiDistortedFunk, .multiEcho1, .speechRadioTower, .speechWaves, .multiDistortedSquared]
            let u = AVAudioUnitDistortion(); u.loadFactoryPreset(presets[Int(p["preset"]!)]); u.wetDryMix = Float(p["wet"]!)
            return try OfflineAU.process(x, rate: rate, units: [u], outputFrames: x.first?.count ?? 0)
        },
        EffectSpec(id: "tremolo", name: "Tremolo", category: .effect, group: "Distortion and Modulation", symbol: "waveform",
                   params: [EffectParam(id: "rate", name: "Frequency", range: 0.1...40, defaultValue: 6, step: 0.1, unit: "Hz"),
                            EffectParam(id: "depth", name: "Depth", range: 0...100, defaultValue: 40, step: 1, unit: "%")]) { x, rate, p, _ in
            let w = 2 * Double.pi * p["rate"]! / rate, d = Float(p["depth"]! / 100)
            return x.map { c in var y = c; for i in y.indices { y[i] *= 1 - d * Float(0.5 + 0.5 * cos(w * Double(i))) }; return y }
        },
        EffectSpec(id: "bitcrush", name: "Bitcrusher", category: .effect, group: "Distortion and Modulation", symbol: "square.grid.3x3",
                   params: [EffectParam(id: "bits", name: "Bit depth", range: 1...16, defaultValue: 8, step: 1),
                            EffectParam(id: "down", name: "Downsample", range: 1...64, defaultValue: 4, step: 1, unit: "×")]) { x, _, p, _ in
            let levels = Float(pow(2, p["bits"]! - 1)), hold = Int(p["down"]!)
            return x.map { c in var y = c; var v: Float = 0
                for i in y.indices { if i % hold == 0 { v = (c[i] * levels).rounded() / levels }; y[i] = v }; return y }
        },
        // Special
        EffectSpec(id: "reverse", name: "Reverse", category: .effect, group: "Special", symbol: "arrow.left.arrow.right") { x, _, _, _ in
            x.map { Array($0.reversed()) }
        },
        EffectSpec(id: "invert", name: "Invert", category: .effect, group: "Special", symbol: "arrow.up.arrow.down") { x, _, _, _ in
            x.map { vDSP.multiply(-1, $0) }
        },
        EffectSpec(id: "repeat", name: "Repeat", category: .effect, group: "Special", symbol: "repeat.1",
                   params: [EffectParam(id: "n", name: "Number of repeats", range: 1...128, defaultValue: 1, step: 1)]) { x, _, p, _ in
            let n = Int(p["n"]!) + 1
            return x.map { c in Array([[Float]](repeating: c, count: n).joined()) }
        },
        EffectSpec(id: "truncate", name: "Truncate Silence", category: .effect, group: "Special", symbol: "scissors",
                   params: [EffectParam(id: "thresh", name: "Threshold", range: -80 ... -20, defaultValue: -50, step: 1, unit: "dB"),
                            EffectParam(id: "min", name: "Minimum silence", range: 0.01...10, defaultValue: 0.5, step: 0.01, unit: "s"),
                            EffectParam(id: "to", name: "Truncate to", range: 0...10, defaultValue: 0.5, step: 0.01, unit: "s")]) { x, rate, p, _ in
            truncateSilence(x, rate: rate, threshDB: p["thresh"]!, minDur: p["min"]!, truncateTo: p["to"]!)
        },
        EffectSpec(id: "stereowidth", name: "Stereo Width", category: .effect, group: "Special", symbol: "arrow.left.and.right",
                   params: [EffectParam(id: "width", name: "Width", range: 0...200, defaultValue: 100, step: 1, unit: "%")]) { x, _, p, _ in
            guard x.count == 2 else { return x }
            let w = Float(p["width"]! / 100)
            var l = x[0], r = x[1]
            for i in l.indices { let m = (l[i] + r[i]) / 2, s = (l[i] - r[i]) / 2 * w; l[i] = m + s; r[i] = m - s }
            return [l, r]
        },
    ]

    static let generators: [EffectSpec] = [
        EffectSpec(id: "tone", name: "Tone", category: .generate, group: "Generate", symbol: "waveform.path",
                   params: [EffectParam(id: "wave", name: "Waveform", defaultValue: 0, choices: ["Sine", "Square", "Sawtooth", "Triangle"]),
                            EffectParam(id: "freq", name: "Frequency", range: 1...20000, defaultValue: 440, step: 1, unit: "Hz"),
                            EffectParam(id: "amp", name: "Amplitude", range: 0...1, defaultValue: 0.8, step: 0.01),
                            EffectParam(id: "dur", name: "Duration", range: 0.01...600, defaultValue: 5, step: 0.01, unit: "s")]) { _, rate, p, _ in
            let n = Int(p["dur"]! * rate), f = p["freq"]!, a = Float(p["amp"]!), wave = Int(p["wave"]!)
            var y = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let ph = (Double(i) * f / rate).truncatingRemainder(dividingBy: 1)
                let v: Double
                switch wave {
                case 1: v = ph < 0.5 ? 1 : -1
                case 2: v = 2 * ph - 1
                case 3: v = 1 - 4 * abs(ph - 0.5)
                default: v = sin(2 * .pi * ph)
                }
                y[i] = Float(v) * a
            }
            return [y]
        },
        EffectSpec(id: "chirp", name: "Chirp", category: .generate, group: "Generate", symbol: "chart.line.uptrend.xyaxis",
                   params: [EffectParam(id: "f0", name: "Start frequency", range: 1...20000, defaultValue: 100, step: 1, unit: "Hz"),
                            EffectParam(id: "f1", name: "End frequency", range: 1...20000, defaultValue: 4000, step: 1, unit: "Hz"),
                            EffectParam(id: "amp", name: "Amplitude", range: 0...1, defaultValue: 0.8, step: 0.01),
                            EffectParam(id: "dur", name: "Duration", range: 0.01...600, defaultValue: 5, step: 0.01, unit: "s")]) { _, rate, p, _ in
            let n = Int(p["dur"]! * rate), f0 = p["f0"]!, f1 = p["f1"]!, a = Float(p["amp"]!)
            var ph = 0.0
            return [(0..<n).map { i in
                let f = f0 + (f1 - f0) * Double(i) / Double(max(n, 1))
                ph += 2 * .pi * f / rate
                return Float(sin(ph)) * a
            }]
        },
        EffectSpec(id: "noise", name: "Noise", category: .generate, group: "Generate", symbol: "aqi.medium",
                   params: [EffectParam(id: "kind", name: "Type", defaultValue: 0, choices: ["White", "Pink", "Brownian"]),
                            EffectParam(id: "amp", name: "Amplitude", range: 0...1, defaultValue: 0.5, step: 0.01),
                            EffectParam(id: "dur", name: "Duration", range: 0.01...600, defaultValue: 5, step: 0.01, unit: "s")]) { _, rate, p, _ in
            let n = Int(p["dur"]! * rate), a = Float(p["amp"]!), kind = Int(p["kind"]!)
            var y = [Float](repeating: 0, count: n)
            var b0: Float = 0, b1: Float = 0, b2: Float = 0, brown: Float = 0
            for i in 0..<n {
                let w = Float.random(in: -1...1)
                switch kind {
                case 1:
                    b0 = 0.99765 * b0 + w * 0.0990460; b1 = 0.96300 * b1 + w * 0.2965164; b2 = 0.57000 * b2 + w * 1.0526913
                    y[i] = (b0 + b1 + b2 + w * 0.1848) * 0.25 * a
                case 2:
                    brown = max(-1, min(1, brown + w * 0.02)); y[i] = brown * a
                default: y[i] = w * a
                }
            }
            return [y]
        },
        EffectSpec(id: "silence", name: "Silence", category: .generate, group: "Generate", symbol: "speaker.slash",
                   params: [EffectParam(id: "dur", name: "Duration", range: 0.001...3600, defaultValue: 1, step: 0.001, unit: "s")]) { _, rate, p, _ in
            [[Float](repeating: 0, count: Int(p["dur"]! * rate))]
        },
        EffectSpec(id: "click", name: "Rhythm Track", category: .generate, group: "Generate", symbol: "metronome",
                   params: [EffectParam(id: "bpm", name: "Tempo", range: 30...400, defaultValue: 140, step: 0.001, unit: "BPM"),
                            EffectParam(id: "beats", name: "Beats per bar", range: 1...16, defaultValue: 4, step: 1),
                            EffectParam(id: "bars", name: "Bars", range: 1...1000, defaultValue: 16, step: 1),
                            EffectParam(id: "amp", name: "Amplitude", range: 0...1, defaultValue: 0.8, step: 0.01)],
                   summary: "A metronome click — line it up with a song to check sync.") { _, rate, p, _ in
            let spb = 60 / p["bpm"]!, beats = Int(p["beats"]!), total = beats * Int(p["bars"]!)
            let n = Int(Double(total) * spb * rate)
            var y = [Float](repeating: 0, count: n)
            let len = Int(0.03 * rate), a = Float(p["amp"]!)
            for b in 0..<total {
                let start = Int(Double(b) * spb * rate)
                let f = b % beats == 0 ? 1760.0 : 880.0
                for i in 0..<len where start + i < n {
                    let env = Float(exp(-Double(i) / (0.006 * rate)))
                    y[start + i] = Float(sin(2 * .pi * f * Double(i) / rate)) * env * a
                }
            }
            return [y]
        },
    ]

    // MARK: Implementations

    static func cascade(_ x: [[Float]], _ f: Biquad, stages: Int) -> [[Float]] {
        x.map { c in var y = c; for _ in 0..<stages { f.process(&y) }; return y }
    }

    static func fade(_ x: [[Float]], fadeIn: Bool, curve: Int) -> [[Float]] {
        x.map { c in
            var y = c
            let n = y.count
            guard n > 1 else { return y }
            for i in 0..<n {
                var t = Double(i) / Double(n - 1)
                if !fadeIn { t = 1 - t }
                let g: Double
                switch curve {
                case 1: g = log10(1 + 9 * t)
                case 2: g = (pow(10, t) - 1) / 9
                case 3: g = 0.5 - 0.5 * cos(.pi * t)
                default: g = t
                }
                y[i] *= Float(g)
            }
            return y
        }
    }

    static func envelopeCoeff(_ ms: Double, _ rate: Double) -> Float { Float(exp(-1 / (max(ms, 0.01) / 1000 * rate))) }

    static func compress(_ x: [[Float]], rate: Double, thresh: Double, ratio: Double, attack: Double, release: Double, makeup: Double) -> [[Float]] {
        guard let n = x.first?.count else { return x }
        let a = envelopeCoeff(attack, rate), r = envelopeCoeff(release, rate)
        let t = Float(thresh), rr = Float(ratio), mk = Float(makeup)
        var env: Float = -120
        var y = x
        for i in 0..<n {
            var lvl: Float = 0
            for c in x { lvl = max(lvl, abs(c[i])) }
            let db = DSP.dB(max(lvl, 1e-9))
            env = db > env ? a * env + (1 - a) * db : r * env + (1 - r) * db
            let over = env - t
            let gr = over > 0 ? over - over / rr : 0
            let g = powf(10, (mk - gr) / 20)
            for c in y.indices { y[c][i] *= g }
        }
        return y
    }

    static func limit(_ x: [[Float]], rate: Double, input: Double, ceiling: Double, release: Double) -> [[Float]] {
        guard let n = x.first?.count else { return x }
        let look = Int(0.005 * rate)
        let ing = DSP.gain(input), ceil = DSP.gain(ceiling), rel = envelopeCoeff(release, rate)
        var need = [Float](repeating: 1, count: n)
        for i in 0..<n {
            var lvl: Float = 0
            for c in x { lvl = max(lvl, abs(c[i] * ing)) }
            need[i] = lvl > ceil ? ceil / lvl : 1
        }
        // Look-ahead: sliding-window minimum (monotonic deque), then smooth release.
        var gains = [Float](repeating: 1, count: n)
        var g: Float = 1
        var dq = [Int](repeating: 0, count: n + look + 1)
        var head = 0, tail = 0
        var pushed = 0
        for i in 0..<n {
            let ahead = min(n - 1, i + look)
            while pushed <= ahead {
                while tail > head && need[dq[tail - 1]] >= need[pushed] { tail -= 1 }
                dq[tail] = pushed; tail += 1; pushed += 1
            }
            while dq[head] < i { head += 1 }
            let target = need[dq[head]]
            g = target < g ? target : rel * g + (1 - rel) * target
            gains[i] = g
        }
        return x.map { c in (0..<n).map { i in max(-ceil, min(ceil, c[i] * ing * gains[i])) } }
    }

    static func gate(_ x: [[Float]], rate: Double, thresh: Double, reduce: Double, attack: Double, release: Double) -> [[Float]] {
        guard let n = x.first?.count else { return x }
        let a = envelopeCoeff(attack, rate), r = envelopeCoeff(release, rate)
        let t = DSP.gain(thresh), floorG = DSP.gain(reduce)
        var g: Float = floorG
        var y = x
        for i in 0..<n {
            var lvl: Float = 0
            for c in x { lvl = max(lvl, abs(c[i])) }
            let target: Float = lvl >= t ? 1 : floorG
            g = target > g ? a * g + (1 - a) * target : r * g + (1 - r) * target
            for c in y.indices { y[c][i] *= g }
        }
        return y
    }

    static func clipFix(_ x: [[Float]], threshold: Float, reduceDB: Double) -> [[Float]] {
        let red = DSP.gain(reduceDB)
        return x.map { c in
            var y = vDSP.multiply(red, c)
            let lim = threshold * (c.isEmpty ? 1 : vDSP.maximumMagnitude(c))
            var i = 1
            while i < c.count - 1 {
                if abs(c[i]) >= lim {
                    var j = i
                    while j < c.count - 1 && abs(c[j]) >= lim { j += 1 }
                    // Cubic-ish bridge through the clipped run using slopes at both ends.
                    let a = Float(y[i - 1]), b = Float(y[j])
                    let s0 = (y[i - 1] - (i >= 2 ? y[i - 2] : y[i - 1]))
                    let len = Float(j - i + 1)
                    for k in i..<j {
                        let t = Float(k - i + 1) / len
                        let linear = a + (b - a) * t
                        let bump = s0 * len * t * (1 - t)
                        y[k] = linear + bump
                    }
                    i = j
                }
                i += 1
            }
            return y
        }
    }

    static func truncateSilence(_ x: [[Float]], rate: Double, threshDB: Double, minDur: Double, truncateTo: Double) -> [[Float]] {
        guard let n = x.first?.count else { return x }
        let t = DSP.gain(threshDB), minN = Int(minDur * rate), keepN = Int(min(truncateTo, minDur) * rate)
        var keep = [Bool](repeating: true, count: n)
        var runStart = -1
        func closeRun(_ end: Int) {
            guard runStart >= 0 else { return }
            let len = end - runStart
            if len >= minN {
                let cutStart = runStart + keepN / 2, cutEnd = end - (keepN - keepN / 2)
                if cutEnd > cutStart { for k in cutStart..<cutEnd { keep[k] = false } }
            }
            runStart = -1
        }
        for i in 0..<n {
            var lvl: Float = 0
            for c in x { lvl = max(lvl, abs(c[i])) }
            if lvl < t { if runStart < 0 { runStart = i } } else { closeRun(i) }
        }
        closeRun(n)
        return x.map { c in c.indices.compactMap { keep[$0] ? c[$0] : nil } }
    }
}

/// Spectral-subtraction noise reduction in the spirit of Audacity's: learn a per-bin noise
/// floor, then attenuate bins that don't rise clearly above it, with smoothing.
enum NoiseReducer {
    static let fftSize = 2048
    static let hop = 512

    static func profile(_ chans: [[Float]]) -> [Float]? {
        let bins = fftSize / 2
        var acc = [Float](repeating: 0, count: bins)
        var frames = 0
        for c in chans {
            stft(c) { mags, _, _ in vDSP.add(acc, mags, result: &acc); frames += 1 }
        }
        guard frames > 0 else { return nil }
        return vDSP.multiply(1 / Float(frames), acc)
    }

    static func reduce(_ x: [Float], profile: [Float], reductionDB: Double, sensitivity: Double, smoothBands: Int) -> [Float] {
        guard x.count > fftSize else { return x }
        let bins = fftSize / 2
        let floorGain = DSP.gain(-reductionDB)
        let thresh = vDSP.multiply(Float(pow(10, sensitivity / 20)), profile)
        var out = [Float](repeating: 0, count: x.count + fftSize)
        var norm = [Float](repeating: 0, count: x.count + fftSize)
        var prevGain = [Float](repeating: 1, count: bins)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)
        let winSq = vDSP.multiply(window, window)
        stft(x) { mags, split, start in
            var gains = [Float](repeating: 1, count: bins)
            for b in 0..<bins { gains[b] = mags[b] > thresh[b] ? 1 : floorGain }
            if smoothBands > 0 {
                var sm = gains
                for b in 0..<bins {
                    let lo = max(0, b - smoothBands), hi = min(bins - 1, b + smoothBands)
                    var s: Float = 0
                    for k in lo...hi { s += gains[k] }
                    sm[b] = s / Float(hi - lo + 1)
                }
                gains = sm
            }
            // Time smoothing: fast attack (opening), slower decay (closing).
            for b in 0..<bins {
                gains[b] = gains[b] > prevGain[b] ? gains[b] : max(gains[b], prevGain[b] * 0.6)
            }
            prevGain = gains
            var re = [Float](repeating: 0, count: bins), im = re
            for b in 0..<bins { re[b] = split.realp[b] * gains[b]; im[b] = split.imagp[b] * gains[b] }
            let frame = inverse(re, im)
            for i in 0..<fftSize where start + i < out.count {
                out[start + i] += frame[i] * window[i]
                norm[start + i] += winSq[i]
            }
        }
        var y = [Float](repeating: 0, count: x.count)
        // Interior frames sum to a constant (1.5 for Hann² at 75% overlap); at the very edges, where
        // only part of a window covers the signal, keep the original instead of dividing by ~0.
        for i in 0..<x.count { y[i] = norm[i] > 0.75 ? out[i] / norm[i] : x[i] }
        return y
    }

    private static var setup: FFTSetup = vDSP_create_fftsetup(vDSP_Length(log2(Double(fftSize))), FFTRadix(kFFTRadix2))!

    private static func stft(_ x: [Float], _ body: ([Float], DSPSplitComplex, Int) -> Void) {
        let n = fftSize, half = n / 2
        let log2n = vDSP_Length(log2(Double(n)))
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        var real = [Float](repeating: 0, count: half), imag = real
        var start = 0
        while start + n <= x.count {
            let seg = vDSP.multiply(Array(x[start..<(start + n)]), window)
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    seg.withUnsafeBufferPointer { sp in
                        sp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    var mags = [Float](repeating: 0, count: half)
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(half))
                    body(mags, split, start)
                }
            }
            start += hop
        }
    }

    private static func inverse(_ re: [Float], _ im: [Float]) -> [Float] {
        let n = fftSize, half = n / 2
        let log2n = vDSP_Length(log2(Double(n)))
        var r = re, i = im
        var out = [Float](repeating: 0, count: n)
        r.withUnsafeMutableBufferPointer { rp in
            i.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                out.withUnsafeMutableBufferPointer { op in
                    op.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
                    }
                }
            }
        }
        // vDSP's forward+inverse real FFT scales by 2n.
        return vDSP.multiply(1 / Float(2 * n), out)
    }
}
