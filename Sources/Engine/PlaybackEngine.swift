import AVFoundation
import Foundation
import os

/// Real-time playback, Apple Pencil scrubbing, preview and recording.
///
/// The render callback reads an immutable snapshot of the mix (swapped under a lock),
/// so editing never blocks audio for long.
final class PlaybackEngine {
    enum Mode: Equatable { case stopped, playing, scrubbing, preview }

    struct MixTrack {
        var channels: [[Float]]
        var startFrame: Int        // timeline frame where sample 0 sits
        var gainL: Float
        var gainR: Float
    }

    private struct State {
        var tracks: [MixTrack] = []
        var mode: Mode = .stopped
        var position: Double = 0          // timeline frames
        var speed: Double = 1
        var endFrame: Double = .infinity  // stop (or loop) here
        var loopStart: Double? = nil
        var scrubTarget: Double = 0
        var scrubVelocity: Double = 0
        var scrubGain: Float = 1
        var preview: [[Float]] = []
        var peakL: Float = 0
        var peakR: Float = 0
        var finished = false
    }

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode!
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private(set) var sampleRate: Double = 44100
    private var isConfigured = false

    // Recording
    private var recordBuffers: [[Float]] = []
    private let recordLock = OSAllocatedUnfairLock()
    private(set) var isRecording = false
    private var recordStartFrame: Double = 0
    private var recordInputRate: Double = 44100

    var onFinished: (() -> Void)?

    init() {}

    // MARK: Setup

    func configure(sampleRate: Double) {
        if isConfigured && sampleRate == self.sampleRate { return }
        self.sampleRate = sampleRate
        if isConfigured {
            engine.stop()
            engine.detach(source)
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setPreferredSampleRate(sampleRate)
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)

        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        source = AVAudioSourceNode(format: fmt) { [weak self] _, _, frameCount, abl in
            self?.render(frames: Int(frameCount), abl: abl) ?? noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: fmt)
        engine.prepare()
        do { try engine.start() } catch { NSLog("RIO engine start failed: %@", "\(error)") }
        isConfigured = true
    }

    var isRunning: Bool { engine.isRunning }

    private func ensureRunning() {
        if !engine.isRunning {
            do { try engine.start() } catch { NSLog("RIO engine start failed: %@", "\(error)") }
        }
    }

    // MARK: Snapshot of the mix

    func setTracks(_ tracks: [Track], rate: Double) {
        let anySolo = tracks.contains { $0.isSolo && $0.kind == .audio }
        let mix: [MixTrack] = tracks.compactMap { t in
            guard t.kind == .audio, !t.channels.isEmpty else { return nil }
            if t.isMuted || (anySolo && !t.isSolo) { return nil }
            let g = powf(10, t.gainDB / 20)
            let p = max(-1, min(1, t.pan))
            // Constant-power pan law.
            let angle = (Double(p) + 1) * .pi / 4
            return MixTrack(channels: t.channels, startFrame: Int((t.offset * rate).rounded()),
                            gainL: g * Float(cos(angle)) * Float(2.0.squareRoot()),
                            gainR: g * Float(sin(angle)) * Float(2.0.squareRoot()))
        }
        lock.withLock { $0.tracks = mix }
    }

    // MARK: Transport

    var mode: Mode { lock.withLock { $0.mode } }
    var positionSeconds: Double { lock.withLock { $0.position } / sampleRate }
    var meters: (Float, Float) {
        lock.withLock { s in
            let v = (s.peakL, s.peakR); s.peakL *= 0.5; s.peakR *= 0.5; return v
        }
    }

    func play(from seconds: Double, to end: Double? = nil, loop: Bool = false, speed: Double = 1) {
        ensureRunning()
        let sr = sampleRate
        lock.withLock { s in
            s.position = seconds * sr
            s.endFrame = end.map { $0 * sr } ?? .infinity
            s.loopStart = loop ? seconds * sr : nil
            s.speed = speed
            s.mode = .playing
            s.finished = false
        }
    }

    func setSpeed(_ speed: Double) { lock.withLock { $0.speed = speed } }

    func stop() { lock.withLock { $0.mode = .stopped; $0.scrubVelocity = 0 } }

    func seek(to seconds: Double) {
        let sr = sampleRate
        lock.withLock { $0.position = seconds * sr; $0.scrubTarget = seconds * sr }
    }

    func beginScrub(at seconds: Double) {
        ensureRunning()
        let sr = sampleRate
        lock.withLock { s in
            s.position = seconds * sr
            s.scrubTarget = seconds * sr
            s.scrubVelocity = 0
            s.mode = .scrubbing
        }
    }

    /// Moves the scrub target. `pressure` (0...1) from the Pencil shapes loudness.
    func scrub(to seconds: Double, pressure: Double = 1) {
        let sr = sampleRate
        lock.withLock { s in
            s.scrubTarget = seconds * sr
            s.scrubGain = Float(0.35 + 0.65 * min(1, max(0, pressure)))
        }
    }

    func endScrub() { lock.withLock { s in if s.mode == .scrubbing { s.mode = .stopped } } }

    func playPreview(_ channels: [[Float]]) {
        ensureRunning()
        lock.withLock { s in s.preview = channels; s.position = 0; s.mode = .preview; s.finished = false }
    }

    func pollFinished() -> Bool {
        lock.withLock { s in let f = s.finished; s.finished = false; return f }
    }

    // MARK: Render

    private func render(frames total: Int, abl: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let n = min(total, 8192)
        let list = UnsafeMutableAudioBufferListPointer(abl)
        let L = list[0].mData!.assumingMemoryBound(to: Float.self)
        let R = list[1].mData!.assumingMemoryBound(to: Float.self)
        L.update(repeating: 0, count: total)
        R.update(repeating: 0, count: total)

        lock.withLock { s in
            switch s.mode {
            case .stopped:
                break
            case .preview:
                let ch = s.preview
                guard let first = ch.first else { s.mode = .stopped; return }
                let start = Int(s.position)
                for i in 0..<n {
                    let idx = start + i
                    if idx >= first.count { s.mode = .stopped; s.finished = true; break }
                    L[i] = ch[0][idx]
                    R[i] = ch.count > 1 ? ch[1][idx] : ch[0][idx]
                }
                s.position += Double(n)
            case .playing:
                var pos = s.position
                var count = 0
                for i in 0..<n {
                    if pos >= s.endFrame {
                        if let ls = s.loopStart { pos = ls } else {
                            s.mode = .stopped; s.finished = true; break
                        }
                    }
                    posBuf[i] = pos; gainBuf[i] = 1
                    pos += s.speed
                    count += 1
                }
                s.position = pos
                mix(s.tracks, count: count, L: L, R: R)
                if s.mode == .playing, s.endFrame.isInfinite, pos > maxEnd(s.tracks) + sampleRate * 0.25 {
                    s.mode = .stopped; s.finished = true
                }
            case .scrubbing:
                // Vinyl-style scrub: the read head chases the Pencil with smoothed velocity.
                var pos = s.position
                var vel = s.scrubVelocity
                let desired = (s.scrubTarget - pos) / Double(n) * 0.9
                let clamped = max(-8, min(8, desired))
                for i in 0..<n {
                    vel += (clamped - vel) * 0.02
                    posBuf[i] = pos
                    gainBuf[i] = s.scrubGain * Float(min(1, abs(vel) * 1.5))
                    pos += vel
                }
                s.position = pos
                s.scrubVelocity = vel
                mix(s.tracks, count: n, L: L, R: R)
            }
            var pl: Float = 0, pr: Float = 0
            for i in 0..<n { pl = max(pl, abs(L[i])); pr = max(pr, abs(R[i])) }
            s.peakL = max(s.peakL, pl); s.peakR = max(s.peakR, pr)
        }
        return noErr
    }

    private func maxEnd(_ tracks: [MixTrack]) -> Double {
        tracks.map { Double($0.startFrame + ($0.channels.first?.count ?? 0)) }.max() ?? 0
    }

    private let posBuf = UnsafeMutablePointer<Double>.allocate(capacity: 8192)
    private let gainBuf = UnsafeMutablePointer<Float>.allocate(capacity: 8192)

    /// Mixes every track at the positions in posBuf (fractional frames, linear interpolation).
    private func mix(_ tracks: [MixTrack], count n: Int, L: UnsafeMutablePointer<Float>, R: UnsafeMutablePointer<Float>) {
        for t in tracks {
            let start = Double(t.startFrame)
            t.channels[0].withUnsafeBufferPointer { c0 in
                let c1arr = t.channels.count > 1 ? t.channels[1] : t.channels[0]
                c1arr.withUnsafeBufferPointer { c1 in
                    let last = Double(c0.count - 1)
                    for i in 0..<n {
                        let local = posBuf[i] - start
                        if local < 0 || local >= last { continue }
                        let i0 = Int(local)
                        let frac = Float(local - Double(i0))
                        let l = c0[i0] + (c0[i0 + 1] - c0[i0]) * frac
                        let r = c1[i0] + (c1[i0 + 1] - c1[i0]) * frac
                        let g = gainBuf[i]
                        L[i] += l * t.gainL * g
                        R[i] += r * t.gainR * g
                    }
                }
            }
        }
    }

    // MARK: Recording

    static func requestMicPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Starts recording (overdubbing what's already there) from `seconds`.
    func startRecording(at seconds: Double) throws {
        let session = AVAudioSession.sharedInstance()
        engine.stop()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowBluetooth])
        try session.setActive(true)
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.channelCount > 0 else { throw AudioIOError.unsupported("No microphone input") }
        recordInputRate = fmt.sampleRate
        recordLock.withLock { recordBuffers = [[Float]](repeating: [], count: Int(min(fmt.channelCount, 2))) }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { [weak self] buf, _ in
            guard let self else { return }
            let n = Int(buf.frameLength)
            self.recordLock.withLock {
                for c in 0..<self.recordBuffers.count {
                    self.recordBuffers[c].append(contentsOf: UnsafeBufferPointer(start: buf.floatChannelData![c], count: n))
                }
            }
        }
        recordStartFrame = seconds * sampleRate
        try engine.start()
        isRecording = true
        play(from: seconds)
    }

    /// Stops recording; returns the captured audio at the project rate and its start time.
    func stopRecording() -> (channels: [[Float]], start: Double)? {
        guard isRecording else { return nil }
        engine.inputNode.removeTap(onBus: 0)
        isRecording = false
        stop()
        let captured = recordLock.withLock { recordBuffers }
        engine.stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? engine.start()
        guard let first = captured.first, !first.isEmpty else { return nil }
        let out = AudioIO.resample(captured, from: recordInputRate, to: sampleRate)
        return (out, recordStartFrame / sampleRate)
    }

    var recordedSeconds: Double {
        recordLock.withLock { Double(recordBuffers.first?.count ?? 0) } / recordInputRate
    }
}
