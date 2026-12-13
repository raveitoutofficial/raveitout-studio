#if DEBUG
import Foundation

/// Debug-only pipeline check: every effect/generator and every export format on real audio.
/// Run with the RIO_SELFTEST environment variable; writes selftest.txt to Documents.
enum SelfTest {
    static func run(audio full: [[Float]], rate: Double) async -> String {
        var log: [String] = []
        let n = min(full.first?.count ?? 0, Int(rate * 8))
        let start = min(Int(rate * 30), max(0, (full.first?.count ?? 0) - n))
        let x = full.map { Array($0[start..<(start + n)]) }
        let profile = NoiseReducer.profile(x.map { Array($0.prefix(Int(rate))) })
        let ctx = EffectContext(noiseProfile: profile)
        var failures = 0
        for spec in EffectCatalog.all {
            let t0 = Date()
            do {
                let y = try spec.process(spec.category == .generate ? [] : x, rate, spec.defaults(), ctx)
                let ok = !(y.first?.isEmpty ?? true) && y.allSatisfy { $0.allSatisfy { $0.isFinite } }
                if !ok { failures += 1 }
                log.append(String(format: "%@ %-26@ frames=%8d peak=%6.2f dB  %.2fs", ok ? "PASS" : "FAIL", spec.name as NSString,
                                  y.first?.count ?? 0, DSP.dB(DSP.peak(y)), Date().timeIntervalSince(t0)))
            } catch {
                failures += 1
                log.append("FAIL \(spec.name): \(error.localizedDescription)")
            }
        }
        let bpm = DSP.estimateBPM(full, rate: rate)
        log.append(String(format: "BPM estimate: %.3f (first beat %.3f s)", bpm?.bpm ?? -1, bpm?.firstBeat ?? -1))
        log.append(String(format: "Integrated loudness: %.2f LUFS", DSP.integratedLUFS(full, rate: rate)))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for f in ExportFormat.allCases {
            let url = dir.appendingPathComponent("test-\(f.rawValue).\(f.fileExtension)")
            do {
                var o = ExportOptions(format: f); o.title = "Self Test"; o.artist = "RIO"
                try AudioIO.encode(x, rate: rate, to: url, options: o)
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                let back = try AudioIO.decode(url: url)
                let dur = Double(back.channels.first?.count ?? 0) / back.sampleRate
                let ok = abs(dur - Double(n) / rate) < 0.2 && back.channels.count == x.count
                if !ok { failures += 1 }
                log.append(String(format: "%@ export %-22@ %8d bytes  decoded %.3fs %dch %.0f Hz", ok ? "PASS" : "FAIL",
                                  f.title as NSString, size, dur, back.channels.count, back.sampleRate))
            } catch {
                failures += 1
                log.append("FAIL export \(f.title): \(error.localizedDescription)")
            }
        }
        log.append(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
        return log.joined(separator: "\n")
    }
}
#endif
