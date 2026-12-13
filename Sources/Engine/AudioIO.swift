import AVFoundation
import Foundation

struct DecodedAudio {
    var channels: [[Float]]
    var sampleRate: Double
}

enum AudioIOError: LocalizedError {
    case unreadable(String), encodeFailed(String), unsupported(String)
    var errorDescription: String? {
        switch self {
        case .unreadable(let s): return "Couldn't read \(s)."
        case .encodeFailed(let s): return "Export failed: \(s)."
        case .unsupported(let s): return "\(s) isn't supported."
        }
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case wav16, wav24, wav32f, aiff16, aiff24, caf32f, flac16, flac24, alac, aac, ogg, mp3
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wav16: return "WAV · 16-bit PCM"
        case .wav24: return "WAV · 24-bit PCM"
        case .wav32f: return "WAV · 32-bit float"
        case .aiff16: return "AIFF · 16-bit PCM"
        case .aiff24: return "AIFF · 24-bit PCM"
        case .caf32f: return "CAF · 32-bit float"
        case .flac16: return "FLAC · 16-bit"
        case .flac24: return "FLAC · 24-bit"
        case .alac: return "Apple Lossless (M4A)"
        case .aac: return "AAC (M4A)"
        case .ogg: return "Ogg Vorbis"
        case .mp3: return "MP3"
        }
    }
    var fileExtension: String {
        switch self {
        case .wav16, .wav24, .wav32f: return "wav"
        case .aiff16, .aiff24: return "aiff"
        case .caf32f: return "caf"
        case .flac16, .flac24: return "flac"
        case .alac, .aac: return "m4a"
        case .ogg: return "ogg"
        case .mp3: return "mp3"
        }
    }
    var isLossy: Bool { self == .aac || self == .ogg || self == .mp3 }
}

struct ExportOptions {
    var format: ExportFormat = .ogg
    var sampleRate: Double? = nil        // nil = project rate
    var mono = false
    var oggQuality: Float = 0.6          // -0.1 ... 1.0
    var mp3Bitrate: Int = 320            // 0 = VBR
    var mp3VBRQuality: Int = 2
    var aacBitrate: Int = 256_000
    var title = ""
    var artist = ""
}

enum AudioIO {
    static let importableExtensions = ["wav", "wave", "aif", "aiff", "aifc", "caf", "mp3", "m4a", "aac", "mp4",
                                       "flac", "alac", "ogg", "oga", "mp2", "ac3", "3gp", "m4r", "amr", "au", "snd", "sd2"]

    // MARK: Decode

    static func decode(url: URL) throws -> DecodedAudio {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        if ext == "ogg" || ext == "oga" {
            do { return try decodeOgg(url: url) } catch { NSLog("RIO ogg decode failed for %@: %@", url.path, "\(error)") }
        }
        do {
            return try decodeAV(url: url)
        } catch {
            NSLog("RIO AV decode failed for %@: %@", url.path, "\(error)")
            // Some files carry the wrong extension — try Vorbis as a last resort.
            if let d = try? decodeOgg(url: url) { return d }
            throw AudioIOError.unreadable(url.lastPathComponent)
        }
    }

    private static func decodeAV(url: URL) throws -> DecodedAudio {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let fmt = file.processingFormat
        let nch = Int(fmt.channelCount)
        let total = Int(file.length)
        var channels = [[Float]](repeating: [], count: nch)
        for c in 0..<nch { channels[c].reserveCapacity(total) }
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else {
            throw AudioIOError.unreadable(url.lastPathComponent)
        }
        while file.framePosition < file.length {
            try file.read(into: buf, frameCount: chunk)
            let n = Int(buf.frameLength)
            if n == 0 { break }
            for c in 0..<nch {
                channels[c].append(contentsOf: UnsafeBufferPointer(start: buf.floatChannelData![c], count: n))
            }
        }
        return DecodedAudio(channels: channels, sampleRate: fmt.sampleRate)
    }

    private static func decodeOgg(url: URL) throws -> DecodedAudio {
        var nch: Int32 = 0, rate: Int = 0, frames: Int64 = 0
        guard let h = url.path.withCString({ rio_ogg_open($0, &nch, &rate, &frames) }) else {
            throw AudioIOError.unreadable(url.lastPathComponent)
        }
        defer { rio_ogg_close(h) }
        let ch = Int(nch)
        var channels = [[Float]](repeating: [], count: ch)
        for c in 0..<ch { channels[c].reserveCapacity(Int(frames)) }
        let chunk = 8192
        var tmp = [Float](repeating: 0, count: chunk * ch)
        while true {
            let got = tmp.withUnsafeMutableBufferPointer { rio_ogg_read(h, $0.baseAddress, chunk) }
            if got <= 0 { break }
            for i in 0..<got { for c in 0..<ch { channels[c].append(tmp[i * ch + c]) } }
        }
        return DecodedAudio(channels: channels, sampleRate: Double(rate))
    }

    // MARK: Resample

    static func resample(_ channels: [[Float]], from src: Double, to dst: Double) -> [[Float]] {
        guard src != dst, let first = channels.first, !first.isEmpty else { return channels }
        let nch = AVAudioChannelCount(channels.count)
        guard let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: src, channels: nch, interleaved: false),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: dst, channels: nch, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt),
              let inBuf = makeBuffer(channels, format: inFmt) else { return channels }
        conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        conv.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        let outCap = AVAudioFrameCount(Double(first.count) * dst / src + 4096)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outCap) else { return channels }
        var fed = false
        var err: NSError?
        conv.convert(to: outBuf, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return inBuf
        }
        return extract(outBuf)
    }

    static func makeBuffer(_ channels: [[Float]], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = channels.first?.count ?? 0
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(n, 1))) else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        for (c, ch) in channels.enumerated() where c < Int(format.channelCount) {
            ch.withUnsafeBufferPointer { src in
                buf.floatChannelData![c].update(from: src.baseAddress!, count: n)
            }
        }
        return buf
    }

    static func extract(_ buf: AVAudioPCMBuffer) -> [[Float]] {
        let n = Int(buf.frameLength)
        return (0..<Int(buf.format.channelCount)).map {
            Array(UnsafeBufferPointer(start: buf.floatChannelData![$0], count: n))
        }
    }

    // MARK: Encode

    static func encode(_ input: [[Float]], rate inputRate: Double, to url: URL, options: ExportOptions) throws {
        var channels = input
        if options.mono && channels.count > 1 {
            let n = channels[0].count
            var m = [Float](repeating: 0, count: n)
            for ch in channels { for i in 0..<n { m[i] += ch[i] } }
            let k = 1 / Float(channels.count)
            for i in 0..<n { m[i] *= k }
            channels = [m]
        }
        var rate = inputRate
        if let r = options.sampleRate, r != rate {
            channels = resample(channels, from: rate, to: r)
            rate = r
        }
        try? FileManager.default.removeItem(at: url)
        switch options.format {
        case .ogg:
            let rc = withPlanarPointers(channels) { ptrs in
                rio_ogg_encode(url.path, ptrs, Int32(channels.count), Int(rate), Int64(channels[0].count),
                               options.oggQuality, options.title, options.artist)
            }
            if rc != 0 { throw AudioIOError.encodeFailed("Ogg Vorbis encoder error \(rc)") }
        case .mp3:
            if channels.count > 2 { channels = Array(channels.prefix(2)) }
            let validRates: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
            if !validRates.contains(rate) { channels = resample(channels, from: rate, to: 44100); rate = 44100 }
            let rc = withPlanarPointers(channels) { ptrs in
                rio_mp3_encode(url.path, ptrs, Int32(channels.count), Int(rate), Int64(channels[0].count),
                               Int32(options.mp3Bitrate), Int32(options.mp3VBRQuality), options.title, options.artist)
            }
            if rc != 0 { throw AudioIOError.encodeFailed("MP3 encoder error \(rc)") }
        case .flac16, .flac24, .alac:
            let bits = options.format == .flac16 ? 16 : 24
            let ch = bits == 16 ? dither16(channels) : channels
            try encodeLossless(ch, rate: rate, to: url,
                               fileType: options.format == .alac ? kAudioFileM4AType : kAudioFileFLACType,
                               formatID: options.format == .alac ? kAudioFormatAppleLossless : kAudioFormatFLAC, bits: bits)
        case .wav16, .aiff16:
            try encodeAV(dither16(channels), rate: rate, to: url, options: options)
        default:
            try encodeAV(channels, rate: rate, to: url, options: options)
        }
    }

    /// TPDF dither to 16-bit, like Audacity's default "triangle" dither.
    static func dither16(_ chans: [[Float]]) -> [[Float]] {
        let lsb: Float = 1 / 32768
        return chans.map { c in
            var y = c
            for i in y.indices { y[i] += (Float.random(in: -0.5...0.5) + Float.random(in: -0.5...0.5)) * lsb }
            return y
        }
    }

    /// FLAC / ALAC through ExtAudioFile so the source bit depth (16 or 24) is honoured.
    private static func encodeLossless(_ chans: [[Float]], rate: Double, to url: URL, fileType: AudioFileTypeID,
                                       formatID: AudioFormatID, bits: Int) throws {
        var asbd = AudioStreamBasicDescription()
        asbd.mFormatID = formatID
        asbd.mSampleRate = rate
        asbd.mChannelsPerFrame = UInt32(chans.count)
        asbd.mFormatFlags = bits == 16 ? kAppleLosslessFormatFlag_16BitSourceData : kAppleLosslessFormatFlag_24BitSourceData
        var sz = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var st = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, nil, &sz, &asbd)
        guard st == noErr else { throw AudioIOError.encodeFailed("format info \(st)") }
        var ext: ExtAudioFileRef?
        st = ExtAudioFileCreateWithURL(url as CFURL, fileType, &asbd, nil, AudioFileFlags.eraseFile.rawValue, &ext)
        guard st == noErr, let ext else { throw AudioIOError.encodeFailed("create file \(st)") }
        defer { ExtAudioFileDispose(ext) }
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                      channels: AVAudioChannelCount(chans.count), interleaved: false) else { return }
        var client = fmt.streamDescription.pointee
        st = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client)
        guard st == noErr else { throw AudioIOError.encodeFailed("client format \(st)") }
        let n = chans.first?.count ?? 0
        var pos = 0
        while pos < n {
            let len = min(32768, n - pos)
            guard let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(len)) else { break }
            b.frameLength = AVAudioFrameCount(len)
            for c in 0..<chans.count {
                chans[c].withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress! + pos, count: len) }
            }
            st = ExtAudioFileWrite(ext, UInt32(len), b.audioBufferList)
            guard st == noErr else { throw AudioIOError.encodeFailed("write \(st)") }
            pos += len
        }
    }

    private static func withPlanarPointers<R>(_ channels: [[Float]], _ body: (UnsafePointer<UnsafePointer<Float>?>) -> R) -> R {
        var bases: [UnsafeMutablePointer<Float>] = []
        for ch in channels {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: max(ch.count, 1))
            ch.withUnsafeBufferPointer { if let b = $0.baseAddress { p.update(from: b, count: ch.count) } }
            bases.append(p)
        }
        defer { bases.forEach { $0.deallocate() } }
        let ptrs: [UnsafePointer<Float>?] = bases.map { UnsafePointer($0) }
        return ptrs.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    private static func encodeAV(_ channels: [[Float]], rate: Double, to url: URL, options: ExportOptions) throws {
        let nch = channels.count
        var s: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: nch]
        switch options.format {
        case .wav16, .wav24, .wav32f, .aiff16, .aiff24, .caf32f:
            let isFloat = options.format == .wav32f || options.format == .caf32f
            let bits = [ExportFormat.wav16, .aiff16].contains(options.format) ? 16 : (isFloat ? 32 : 24)
            s[AVFormatIDKey] = kAudioFormatLinearPCM
            s[AVLinearPCMBitDepthKey] = bits
            s[AVLinearPCMIsFloatKey] = isFloat
            s[AVLinearPCMIsBigEndianKey] = options.format == .aiff16 || options.format == .aiff24
            s[AVLinearPCMIsNonInterleaved] = false
        case .aac:
            s[AVFormatIDKey] = kAudioFormatMPEG4AAC
            s[AVEncoderBitRateKey] = options.aacBitrate
            s[AVEncoderAudioQualityKey] = AVAudioQuality.max.rawValue
        default:
            throw AudioIOError.unsupported(options.format.title)
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: s, commonFormat: .pcmFormatFloat32, interleaved: false)
            let fmt = file.processingFormat
            let n = channels.first?.count ?? 0
            let chunk = 1 << 16
            var pos = 0
            while pos < n {
                let len = min(chunk, n - pos)
                guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(len)) else { break }
                buf.frameLength = AVAudioFrameCount(len)
                for c in 0..<nch {
                    channels[c].withUnsafeBufferPointer { src in
                        buf.floatChannelData![c].update(from: src.baseAddress! + pos, count: len)
                    }
                }
                try file.write(from: buf)
                pos += len
            }
        } catch {
            throw AudioIOError.encodeFailed(error.localizedDescription)
        }
    }
}
