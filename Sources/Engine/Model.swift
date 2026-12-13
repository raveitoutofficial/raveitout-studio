import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct StudioLabel: Identifiable, Codable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
}

enum TrackKind: String, Codable { case audio, label }

/// One track. Audio is stored as planar Float32 at the project sample rate,
/// starting at `offset` seconds on the timeline.
struct Track: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var kind: TrackKind = .audio
    var channels: [[Float]] = [] { didSet { revision &+= 1 } }
    var offset: Double = 0
    var gainDB: Float = 0
    var pan: Float = 0
    var isMuted = false
    var isSolo = false
    var colorIndex = 0
    var height: CGFloat = 170
    var labels: [StudioLabel] = []
    /// Bumped on every audio change; used for waveform caches.
    private(set) var revision: Int = 0

    static func == (a: Track, b: Track) -> Bool {
        a.id == b.id && a.revision == b.revision && a.name == b.name && a.offset == b.offset
            && a.gainDB == b.gainDB && a.pan == b.pan && a.isMuted == b.isMuted && a.isSolo == b.isSolo
            && a.colorIndex == b.colorIndex && a.height == b.height && a.labels == b.labels && a.kind == b.kind
    }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(revision) }

    var channelCount: Int { channels.count }
    var frameCount: Int { channels.first?.count ?? 0 }
    func duration(rate: Double) -> Double { Double(frameCount) / rate }
    func end(rate: Double) -> Double { offset + duration(rate: rate) }

    /// Timeline seconds → index into this track's sample arrays (may be out of bounds).
    func frame(at time: Double, rate: Double) -> Int { Int(((time - offset) * rate).rounded()) }

    /// Frame range covered by a time range, clamped to the track.
    func frameRange(_ start: Double, _ end: Double, rate: Double) -> Range<Int> {
        let a = min(max(frame(at: start, rate: rate), 0), frameCount)
        let b = min(max(frame(at: end, rate: rate), 0), frameCount)
        return a..<max(a, b)
    }

    /// Ensures the track covers [time] by padding silence before/after. Returns the frame index of `time`.
    @discardableResult
    mutating func ensureCovers(_ time: Double, rate: Double) -> Int {
        guard kind == .audio else { return 0 }
        if channels.isEmpty { channels = [[]] }
        var f = frame(at: time, rate: rate)
        if f < 0 {
            let pad = -f
            channels = channels.map { [Float](repeating: 0, count: pad) + $0 }
            offset -= Double(pad) / rate
            if offset < 0 { offset = 0 }
            f = 0
        }
        if f > frameCount {
            let pad = f - frameCount
            channels = channels.map { $0 + [Float](repeating: 0, count: pad) }
        }
        return f
    }
}

struct ProjectSnapshot {
    var tracks: [Track]
    var sampleRate: Double
    var bpm: Double
    var title: String
}

private struct ProjectFile: Codable {
    struct TrackEntry: Codable {
        var id: UUID; var name: String; var kind: TrackKind; var offset: Double
        var gainDB: Float; var pan: Float; var isMuted: Bool; var isSolo: Bool
        var colorIndex: Int; var height: Double; var channelCount: Int; var frameCount: Int
        var labels: [StudioLabel]
    }
    var format = "rave-it-out-studio"
    var version = 1
    var sampleRate: Double
    var bpm: Double
    var title: String
    var tracks: [TrackEntry]
}

extension UTType {
    static let rioStudioProject = UTType(exportedAs: "io.github.raveitoutofficial.studio.project")
    static let oggVorbis = UTType(importedAs: "org.xiph.ogg-vorbis", conformingTo: .audio)
}

/// The document. Saved as a `.riostudio` package: project.json + raw Float32 audio per channel.
/// Lives anywhere the Files app can reach: iCloud Drive, Dropbox, Google Drive, On My iPad.
final class StudioDocument: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.rioStudioProject] }

    @Published var tracks: [Track] = []
    @Published var sampleRate: Double = 44100
    @Published var bpm: Double = 120
    @Published var title: String = ""

    init() {}

    required init(configuration: ReadConfiguration) throws {
        guard let files = configuration.file.fileWrappers,
              let json = files["project.json"]?.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let pf = try JSONDecoder().decode(ProjectFile.self, from: json)
        sampleRate = pf.sampleRate
        bpm = pf.bpm
        title = pf.title
        let audio = files["audio"]?.fileWrappers ?? [:]
        tracks = pf.tracks.map { e in
            var t = Track(id: e.id, name: e.name, kind: e.kind)
            t.offset = e.offset; t.gainDB = e.gainDB; t.pan = e.pan; t.isMuted = e.isMuted
            t.isSolo = e.isSolo; t.colorIndex = e.colorIndex; t.height = e.height; t.labels = e.labels
            if e.kind == .audio {
                t.channels = (0..<e.channelCount).map { c in
                    guard let d = audio["\(e.id.uuidString)-\(c).f32"]?.regularFileContents else {
                        return [Float](repeating: 0, count: e.frameCount)
                    }
                    return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                }
            }
            return t
        }
    }

    func snapshot(contentType: UTType) throws -> ProjectSnapshot {
        ProjectSnapshot(tracks: tracks, sampleRate: sampleRate, bpm: bpm, title: title)
    }

    func fileWrapper(snapshot: ProjectSnapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        let entries = snapshot.tracks.map {
            ProjectFile.TrackEntry(id: $0.id, name: $0.name, kind: $0.kind, offset: $0.offset, gainDB: $0.gainDB,
                                   pan: $0.pan, isMuted: $0.isMuted, isSolo: $0.isSolo, colorIndex: $0.colorIndex,
                                   height: Double($0.height), channelCount: $0.channelCount,
                                   frameCount: $0.frameCount, labels: $0.labels)
        }
        let pf = ProjectFile(sampleRate: snapshot.sampleRate, bpm: snapshot.bpm, title: snapshot.title, tracks: entries)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var audioFiles: [String: FileWrapper] = [:]
        for t in snapshot.tracks where t.kind == .audio {
            for (c, ch) in t.channels.enumerated() {
                let name = "\(t.id.uuidString)-\(c).f32"
                let data = ch.withUnsafeBufferPointer { Data(buffer: $0) }
                let w = FileWrapper(regularFileWithContents: data)
                w.preferredFilename = name
                audioFiles[name] = w
            }
        }
        let audioDir = FileWrapper(directoryWithFileWrappers: audioFiles)
        let json = FileWrapper(regularFileWithContents: try enc.encode(pf))
        return FileWrapper(directoryWithFileWrappers: ["project.json": json, "audio": audioDir])
    }
}
