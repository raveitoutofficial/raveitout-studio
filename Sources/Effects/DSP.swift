import Accelerate
import AVFoundation
import Foundation

/// RBJ "Audio EQ Cookbook" biquad.
struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    enum Kind { case lowpass, highpass, lowShelf, highShelf, peak, bandpass }

    init(_ kind: Kind, freq: Double, rate: Double, q: Double = 0.7071, gainDB: Double = 0) {
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * min(freq, rate * 0.49) / rate
        let cw = cos(w0), sw = sin(w0)
        let alpha = sw / (2 * q)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch kind {
        case .lowpass:
            b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2; a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .highpass:
            b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2; a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .bandpass:
            b0 = alpha; b1 = 0; b2 = -alpha; a0 = 1 + alpha; a1 = -2 * cw; a2 = 1 - alpha
        case .peak:
            b0 = 1 + alpha * A; b1 = -2 * cw; b2 = 1 - alpha * A; a0 = 1 + alpha / A; a1 = -2 * cw; a2 = 1 - alpha / A
        case .lowShelf:
            let s = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) - (A - 1) * cw + s); b1 = 2 * A * ((A - 1) - (A + 1) * cw)
            b2 = A * ((A + 1) - (A - 1) * cw - s); a0 = (A + 1) + (A - 1) * cw + s
            a1 = -2 * ((A - 1) + (A + 1) * cw); a2 = (A + 1) + (A - 1) * cw - s
        case .highShelf:
            let s = 2 * sqrt(A) * alpha
            b0 = A * ((A + 1) + (A - 1) * cw + s); b1 = -2 * A * ((A - 1) + (A + 1) * cw)
            b2 = A * ((A + 1) + (A - 1) * cw - s); a0 = (A + 1) - (A - 1) * cw + s
            a1 = 2 * ((A - 1) - (A + 1) * cw); a2 = (A + 1) - (A - 1) * cw - s
        }
        self.b0 = b0 / a0; self.b1 = b1 / a0; self.b2 = b2 / a0; self.a1 = a1 / a0; self.a2 = a2 / a0
    }

    func process(_ x: inout [Float]) {
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in x.indices {
            let xi = Double(x[i])
            let y = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = xi; y2 = y1; y1 = y
            x[i] = Float(y)
        }
    }
}

enum DSP {
    static func peak(_ chans: [[Float]]) -> Float {
        chans.map { $0.isEmpty ? 0 : vDSP.maximumMagnitude($0) }.max() ?? 0
    }

    static func rms(_ chans: [[Float]]) -> Float {
        let v = chans.filter { !$0.isEmpty }.map { vDSP.rootMeanSquare($0) }
        return v.isEmpty ? 0 : sqrt(v.map { $0 * $0 }.reduce(0, +) / Float(v.count))
    }

    static func dB(_ x: Float) -> Float { x <= 0 ? -.infinity : 20 * log10(x) }
    static func gain(_ db: Double) -> Float { Float(pow(10, db / 20)) }

    /// Linear-interpolating resample by ratio (used for Change Speed: pitch and tempo together).
    static func varispeed(_ x: [Float], ratio: Double) -> [Float] {
        guard ratio > 0, x.count > 1 else { return x }
        let outN = Int(Double(x.count) / ratio)
        var out = [Float](repeating: 0, count: outN)
        for i in 0..<outN {
            let p = Double(i) * ratio
            let i0 = Int(p)
            if i0 + 1 >= x.count { out[i] = x[x.count - 1]; continue }
            let f = Float(p - Double(i0))
            out[i] = x[i0] + (x[i0 + 1] - x[i0]) * f
        }
        return out
    }

    // MARK: Integrated loudness (ITU-R BS.1770-4)

    static func integratedLUFS(_ chans: [[Float]], rate: Double) -> Double {
        guard let n = chans.first?.count, n > Int(rate * 0.4) else { return -.infinity }
        // K-weighting: high-shelf (+4 dB @ ~1681 Hz) then RLB high-pass (~38 Hz).
        let shelf = Biquad(.highShelf, freq: 1681.974, rate: rate, q: 0.7071, gainDB: 3.99984)
        let hp = Biquad(.highpass, freq: 38.135, rate: rate, q: 0.5003)
        let weighted: [[Float]] = chans.prefix(2).map { c in
            var y = c; shelf.process(&y); hp.process(&y); return y
        }
        let block = Int(rate * 0.4), hop = Int(rate * 0.1)
        var energies: [Double] = []
        var start = 0
        while start + block <= n {
            var e = 0.0
            for ch in weighted {
                ch.withUnsafeBufferPointer { p in
                    e += Double(vDSP.sumOfSquares(UnsafeBufferPointer(rebasing: p[start..<(start + block)]))) / Double(block)
                }
            }
            energies.append(e)
            start += hop
        }
        func lufs(_ e: Double) -> Double { -0.691 + 10 * log10(max(e, 1e-12)) }
        let abs = energies.filter { lufs($0) > -70 }
        guard !abs.isEmpty else { return -.infinity }
        let rel = lufs(abs.reduce(0, +) / Double(abs.count)) - 10
        let gated = abs.filter { lufs($0) > rel }
        guard !gated.isEmpty else { return -.infinity }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    // MARK: Spectrum

    /// Averaged magnitude spectrum in dB (Hann window), size bins = fftSize/2.
    static func spectrum(_ x: [Float], fftSize: Int = 4096) -> [Float] {
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard x.count >= fftSize, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return [Float](repeating: -120, count: fftSize / 2)
        }
        defer { vDSP_destroy_fftsetup(setup) }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)
        var acc = [Float](repeating: 0, count: fftSize / 2)
        var real = [Float](repeating: 0, count: fftSize / 2), imag = real
        var frames = 0
        var start = 0
        let hop = fftSize / 2
        while start + fftSize <= x.count && frames < 2000 {
            let seg = vDSP.multiply(Array(x[start..<(start + fftSize)]), window)
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    seg.withUnsafeBufferPointer { sp in
                        sp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    var mags = [Float](repeating: 0, count: fftSize / 2)
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(fftSize / 2))
                    vDSP.add(acc, mags, result: &acc)
                }
            }
            frames += 1
            start += hop
        }
        let scale = 1 / Float(max(frames, 1) * fftSize / 2)
        return acc.map { 20 * log10(max($0 * scale, 1e-7)) }
    }

    // MARK: Tempo estimate

    /// Estimates BPM from an onset-strength envelope via autocorrelation.
    static func estimateBPM(_ chans: [[Float]], rate: Double, lo: Double = 70, hi: Double = 200) -> (bpm: Double, firstBeat: Double)? {
        guard let n = chans.first?.count, n > Int(rate * 4) else { return nil }
        let hop = 512
        var mono = [Float](repeating: 0, count: n)
        for c in chans { vDSP.add(mono, c, result: &mono) }
        var env: [Float] = []
        var prev: Float = 0
        var i = 0
        while i + hop <= n {
            let e = mono.withUnsafeBufferPointer { vDSP.sumOfSquares(UnsafeBufferPointer(rebasing: $0[i..<(i + hop)])) }
            let le = log1p(e)
            env.append(max(0, le - prev))
            prev = le
            i += hop
        }
        let mean = vDSP.mean(env)
        env = env.map { $0 - mean }
        let fps = rate / Double(hop)
        let minLag = Int(fps * 60 / hi), maxLag = Int(fps * 60 / lo)
        guard maxLag < env.count / 2 else { return nil }
        var best = 0.0, bestLag = minLag
        for lag in minLag...maxLag {
            var s: Float = 0
            env.withUnsafeBufferPointer { p in
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(env.count - lag))
            }
            // Mild preference for the 100–160 BPM range common in rhythm games.
            let bpm = 60 * fps / Double(lag)
            let w = exp(-pow(log2(bpm / 130), 2) * 0.5)
            if Double(s) * w > best { best = Double(s) * w; bestLag = lag }
        }
        // Parabolic refinement.
        func ac(_ lag: Int) -> Double {
            var s: Float = 0
            env.withUnsafeBufferPointer { p in vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(env.count - lag)) }
            return Double(s)
        }
        let y0 = ac(bestLag - 1), y1 = ac(bestLag), y2 = ac(bestLag + 1)
        let denom = y0 - 2 * y1 + y2
        let shift = denom != 0 ? 0.5 * (y0 - y2) / denom : 0
        var period = Double(bestLag) + max(-0.5, min(0.5, shift))
        // Fine search: sum the autocorrelation at many beat multiples (fractional lags, interpolated);
        // long spans make tiny tempo errors add up, so this pins the BPM to ~0.01.
        let maxMult = max(1, min(32, (env.count / 2) / max(1, Int(period.rounded()))))
        var acCache: [Int: Double] = [:]
        func acAt(_ l: Double) -> Double {
            let i = Int(l), f = l - Double(i)
            guard i + 1 < env.count else { return 0 }
            let a = acCache[i] ?? { let v = ac(i); acCache[i] = v; return v }()
            let b = acCache[i + 1] ?? { let v = ac(i + 1); acCache[i + 1] = v; return v }()
            return a + (b - a) * f
        }
        var bestScore = -Double.infinity, bestP = period
        var cand = period - 0.6
        while cand <= period + 0.6 {
            var sc = 0.0
            for k in 1...maxMult { sc += acAt(cand * Double(k)) }
            if sc > bestScore { bestScore = sc; bestP = cand }
            cand += 0.005
        }
        period = bestP
        let bpm = 60 * fps / period
        // Phase: pick the offset whose comb sum over the envelope is strongest.
        var bestPhase = 0, bestSum: Float = -1
        let p = Int(period.rounded())
        for ph in 0..<max(p, 1) {
            var s: Float = 0
            var k = ph
            while k < env.count { s += env[k]; k += p }
            if s > bestSum { bestSum = s; bestPhase = ph }
        }
        return (bpm, Double(bestPhase * hop) / rate)
    }
}

/// Renders audio through one of Apple's built-in Audio Units offline.
enum OfflineAU {
    static func process(_ input: [[Float]], rate: Double, units: [AVAudioUnit], outputFrames: Int? = nil, tail: Double = 0) throws -> [[Float]] {
        let nch = AVAudioChannelCount(max(1, input.count))
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: nch, interleaved: false),
              let inBuf = AudioIO.makeBuffer(input, format: fmt) else { throw AudioIOError.unsupported("Audio format") }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        var last: AVAudioNode = player
        for u in units { engine.attach(u); engine.connect(last, to: u, format: fmt); last = u }
        engine.connect(last, to: engine.mainMixerNode, format: fmt)
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
        try engine.start()
        player.scheduleBuffer(inBuf, completionHandler: nil)
        player.play()
        let total = outputFrames ?? (Int(inBuf.frameLength) + Int(tail * rate))
        var out = [[Float]](repeating: [], count: Int(nch))
        for c in 0..<Int(nch) { out[c].reserveCapacity(total) }
        guard let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { return input }
        var produced = 0
        while produced < total {
            let want = AVAudioFrameCount(min(4096, total - produced))
            let st = try engine.renderOffline(want, to: buf)
            if st == .error { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            for c in 0..<Int(nch) {
                out[c].append(contentsOf: UnsafeBufferPointer(start: buf.floatChannelData![c], count: n))
            }
            produced += n
        }
        player.stop(); engine.stop()
        return out
    }
}
