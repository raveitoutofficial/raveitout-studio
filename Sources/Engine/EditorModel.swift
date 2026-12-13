import AVFoundation
import Combine
import SwiftUI

enum PencilMode: String, CaseIterable, Identifiable {
    case scrub = "Scrub", select = "Select", draw = "Draw"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .scrub: return "dial.low"
        case .select: return "selection.pin.in.out"
        case .draw: return "pencil.tip"
        }
    }
}

enum FingerMode: String, CaseIterable, Identifiable {
    case select = "Select", shift = "Time Shift"
    var id: String { rawValue }
    var symbol: String { self == .select ? "i.cursor" : "arrow.left.and.right" }
}

/// Everything about one open editor window: the document, selection, viewport,
/// transport and the editing commands. Edits register with the document's UndoManager.
@MainActor
final class EditorModel: ObservableObject {
    let document: StudioDocument
    let engine = PlaybackEngine()
    var undoManager: UndoManager? {
        didSet {
            undoObservers.forEach { NotificationCenter.default.removeObserver($0) }
            undoObservers = []
            guard let um = undoManager else { return }
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                         .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerCheckpoint] {
                undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: um, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshUndoState() }
                })
            }
            refreshUndoState()
        }
    }
    private var undoObservers: [NSObjectProtocol] = []
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var undoName = ""
    @Published var redoName = ""
    func refreshUndoState() {
        canUndo = undoManager?.canUndo ?? false
        canRedo = undoManager?.canRedo ?? false
        undoName = undoManager?.undoActionName ?? ""
        redoName = undoManager?.redoActionName ?? ""
    }

    // Selection
    @Published var selStart: Double = 0
    @Published var selEnd: Double = 0
    @Published var selectedTracks: Set<UUID> = []
    var hasRange: Bool { selEnd - selStart > 1e-6 }

    // Viewport (seconds at left edge, pixels per second, vertical scroll)
    @Published var scrollX: Double = 0
    @Published var pxPerSec: Double = 60
    @Published var scrollY: CGFloat = 0
    @Published var viewWidth: CGFloat = 800
    /// Set by the track-header column to fling the timeline vertically with momentum.
    @Published var flingY: CGFloat?

    // Tools
    @Published var pencilMode: PencilMode = .scrub
    @Published var fingerMode: FingerMode = .select
    @Published var snapToBeats = false
    @Published var loopPlayback = false
    @Published var playSpeed: Double = 1

    // Transport state (playhead published at display rate by TransportClock)
    @Published var isPlaying = false
    @Published var isRecording = false
    let clock = TransportClock()

    // Misc
    @Published var labelToEdit: LabelRef?
    @Published var showBeatGrid = true
    // Sheets and panels any menu can open
    @Published var showImporter = false
    @Published var showExport = false
    @Published var effectToEdit: EffectSpec?
    @Published var showSpectrum = false
    @Published var showProject = false
    @Published var showCommandPanel = false
    /// Where the command panel points (canvas coordinates); nil = bottom centre.
    @Published var commandPanelAnchor: CGPoint?
    @Published var noiseProfile: [Float]?
    @Published var errorMessage: String?
    @Published var busyMessage: String?
    @Published var infoMessage: String?
    var clipboard: [[[Float]]] = []   // per copied track: channels
    var clipboardDuration: Double = 0

    private var cancellables: Set<AnyCancellable> = []
    private var displayLink: CADisplayLink?

    var rate: Double { document.sampleRate }
    var tracks: [Track] { document.tracks }

    init(document: StudioDocument) {
        self.document = document
        engine.configure(sampleRate: document.sampleRate)
        engine.setTracks(document.tracks, rate: document.sampleRate)
        document.objectWillChange
            .debounce(for: .milliseconds(10), scheduler: RunLoop.main)
            .sink { [weak self] in self?.syncEngine() }
            .store(in: &cancellables)
        if let first = document.tracks.first { selectedTracks = [first.id] }
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    deinit { displayLink?.invalidate() }

    func syncEngine() {
        engine.setTracks(document.tracks, rate: rate)
    }

    fileprivate func tick() {
        let mode = engine.mode
        let pos = engine.positionSeconds
        clock.position = pos
        let m = engine.meters
        clock.meterL = m.0; clock.meterR = m.1
        if isRecording { clock.recordedSeconds = engine.recordedSeconds }
        let playing = mode == .playing
        if playing != isPlaying && !isRecording { isPlaying = playing }
        if engine.pollFinished() { isPlaying = false; if isRecording { stopRecording() } }
        // Auto-scroll: keep the playhead on screen while playing.
        if playing {
            let visible = Double(viewWidth) / pxPerSec
            if pos > scrollX + visible * 0.92 || pos < scrollX { scrollX = max(0, pos - visible * 0.1) }
        }
    }

    // MARK: Geometry helpers

    var projectDuration: Double { document.tracks.map { $0.end(rate: rate) }.max() ?? 0 }
    func x(for time: Double) -> CGFloat { CGFloat((time - scrollX) * pxPerSec) }
    func time(for x: CGFloat) -> Double { max(0, scrollX + Double(x) / pxPerSec) }

    func snapped(_ t: Double) -> Double {
        guard snapToBeats, document.bpm > 0 else { return t }
        let beat = 60 / document.bpm / 4   // 16th notes
        return (t / beat).rounded() * beat
    }

    func zoom(by factor: Double, around x: CGFloat) {
        let anchor = time(for: x)
        let maxZoom = rate * 4        // ~4 px per sample when fully zoomed in
        pxPerSec = min(maxZoom, max(0.5, pxPerSec * factor))
        scrollX = max(0, anchor - Double(x) / pxPerSec)
    }
    func zoomIn() { zoom(by: 2, around: viewWidth / 2) }
    func zoomOut() { zoom(by: 0.5, around: viewWidth / 2) }
    func zoomToFit() {
        let d = max(projectDuration, 1)
        pxPerSec = Double(max(viewWidth - 20, 100)) / d
        scrollX = 0
    }
    func zoomToSelection() {
        guard hasRange else { return }
        pxPerSec = Double(viewWidth) / (selEnd - selStart) * 0.95
        scrollX = max(0, selStart - (selEnd - selStart) * 0.025)
    }

    // MARK: Undo

    /// Wraps a mutation of the track list so it can be undone/redone.
    func perform(_ name: String, _ body: (inout [Track]) throws -> Void) {
        let before = document.tracks
        let selBefore = (selStart, selEnd, selectedTracks)
        var t = document.tracks
        do { try body(&t) } catch { errorMessage = error.localizedDescription; return }
        document.tracks = t
        syncEngine()
        registerUndo(name: name, restore: before, sel: selBefore)
    }

    private func registerUndo(name: String, restore: [Track], sel: (Double, Double, Set<UUID>)) {
        guard let um = undoManager else { return }
        let current = document.tracks
        let selNow = (selStart, selEnd, selectedTracks)
        um.registerUndo(withTarget: self) { model in
            model.document.tracks = restore
            model.syncEngine()
            (model.selStart, model.selEnd, model.selectedTracks) = sel
            model.registerUndo(name: name, restore: current, sel: selNow)
        }
        um.setActionName(name)
        DispatchQueue.main.async { self.refreshUndoState() }
    }

    func undo() { undoManager?.undo(); refreshUndoState() }
    func redo() { undoManager?.redo(); refreshUndoState() }

    // MARK: Selection

    func selectAll() {
        selectedTracks = Set(document.tracks.map(\.id))
        selStart = 0; selEnd = projectDuration
    }
    func selectNone() { selEnd = selStart }
    func setCursor(_ t: Double) { selStart = snapped(t); selEnd = selStart }
    func selectTrackOnly(_ id: UUID) { selectedTracks = [id] }
    func toggleTrackSelection(_ id: UUID) {
        if selectedTracks.contains(id) { selectedTracks.remove(id) } else { selectedTracks.insert(id) }
    }
    func selectionToStart() { selStart = 0 }
    func selectionToEnd() { selEnd = projectDuration }

    private var targetIndices: [Int] {
        document.tracks.indices.filter { selectedTracks.contains(document.tracks[$0].id) && document.tracks[$0].kind == .audio }
    }

    // MARK: Transport

    func togglePlay() {
        if isRecording { stopRecording(); return }
        if engine.mode == .playing { stop() } else { play() }
    }

    func play() {
        syncEngine()
        let from: Double, to: Double?
        if hasRange { from = selStart; to = selEnd } else { from = selStart; to = nil }
        engine.setSpeed(playSpeed)
        engine.play(from: from, to: to, loop: loopPlayback && hasRange, speed: playSpeed)
        isPlaying = true
    }

    func play(from t: Double) {
        syncEngine()
        engine.play(from: t, to: nil, loop: false, speed: playSpeed)
        isPlaying = true
    }

    func stop() {
        engine.stop()
        isPlaying = false
        clock.position = selStart
    }

    func skipToStart() { stop(); setCursor(0); scrollX = 0 }
    func skipToEnd() { stop(); setCursor(projectDuration) }

    func record() {
        Task {
            guard await PlaybackEngine.requestMicPermission() else {
                errorMessage = "Microphone access is off. Turn it on in Settings › Privacy › Microphone."
                return
            }
            do {
                try engine.startRecording(at: selStart)
                isRecording = true
                isPlaying = true
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        isPlaying = false
        guard let (chans, start) = engine.stopRecording() else { return }
        perform("Record") { tracks in
            var t = Track(name: "Recording \(tracks.filter { $0.name.hasPrefix("Recording") }.count + 1)")
            t.channels = chans; t.offset = start; t.colorIndex = tracks.count % RIO.trackColors.count
            tracks.append(t)
            selectedTracks = [t.id]
        }
        selStart = start; selEnd = start + Double(chans[0].count) / rate
    }

    // MARK: Import

    func importFiles(_ urls: [URL]) {
        busyMessage = urls.count == 1
            ? "Loading \(urls[0].deletingPathExtension().lastPathComponent)…"
            : "Loading \(urls.count) files…"
        let rate = self.rate
        let isEmpty = document.tracks.isEmpty
        Task.detached(priority: .userInitiated) {
            var results: [(String, DecodedAudio)] = []
            var failures: [String] = []
            for url in urls {
                do { results.append((url.deletingPathExtension().lastPathComponent, try AudioIO.decode(url: url))) }
                catch { failures.append(url.lastPathComponent) }
            }
            // A new, empty project adopts the first file's sample rate (like Audacity).
            let projectRate = isEmpty ? (results.first?.1.sampleRate ?? rate) : rate
            let converted = results.map { ($0.0, AudioIO.resample($0.1.channels, from: $0.1.sampleRate, to: projectRate)) }
            await MainActor.run {
                self.busyMessage = nil
                if projectRate != self.document.sampleRate {
                    self.document.sampleRate = projectRate
                    self.engine.configure(sampleRate: projectRate)
                }
                if !converted.isEmpty {
                    self.perform(converted.count == 1 ? "Import \(converted[0].0)" : "Import Audio") { tracks in
                        for (name, chans) in converted {
                            var t = Track(name: name)
                            t.channels = chans
                            t.colorIndex = tracks.count % RIO.trackColors.count
                            tracks.append(t)
                        }
                    }
                    if self.document.title.isEmpty { self.document.title = converted[0].0 }
                    if let last = self.document.tracks.last { self.selectedTracks = [last.id] }
                    self.zoomToFit()
                }
                if !failures.isEmpty { self.errorMessage = "Couldn't import: " + failures.joined(separator: ", ") }
            }
        }
    }

    // MARK: Editing

    func cut() { copy(); deleteSelection(name: "Cut") }

    func copy() {
        guard hasRange else { return }
        clipboard = targetIndices.map { i in
            let t = document.tracks[i]
            let r = t.frameRange(selStart, selEnd, rate: rate)
            return t.channels.map { Array($0[r]) }
        }
        clipboardDuration = selEnd - selStart
    }

    func paste() {
        guard !clipboard.isEmpty else { return }
        let at = selStart
        let replace = hasRange
        let (s0, s1) = (selStart, selEnd)
        perform("Paste") { tracks in
            var targets = tracks.indices.filter { selectedTracks.contains(tracks[$0].id) && tracks[$0].kind == .audio }
            if targets.isEmpty {
                // Paste into new tracks.
                for clip in clipboard {
                    var t = Track(name: "Pasted Audio"); t.channels = clip; t.offset = at
                    t.colorIndex = tracks.count % RIO.trackColors.count
                    tracks.append(t)
                    targets.append(tracks.count - 1)
                }
                return
            }
            for (k, i) in targets.enumerated() {
                var clip = clipboard[min(k, clipboard.count - 1)]
                var t = tracks[i]
                if replace { let r = t.frameRange(s0, s1, rate: rate); t.channels = t.channels.map { var c = $0; c.removeSubrange(r); return c } }
                let f = t.ensureCovers(at, rate: rate)
                if clip.count < t.channelCount { clip += [[Float]](repeating: clip[0], count: t.channelCount - clip.count) }
                t.channels = t.channels.enumerated().map { c, ch in var x = ch; x.insert(contentsOf: clip[c], at: f); return x }
                tracks[i] = t
            }
        }
        selEnd = at + clipboardDuration
    }

    func deleteSelection(name: String = "Delete") {
        guard hasRange else { return }
        let (s0, s1) = (selStart, selEnd)
        perform(name) { tracks in
            for i in tracks.indices where selectedTracks.contains(tracks[i].id) {
                if tracks[i].kind == .label {
                    let d = s1 - s0
                    tracks[i].labels = tracks[i].labels.compactMap { l in
                        if l.start >= s0 && l.end <= s1 { return nil }
                        var l = l
                        if l.start >= s1 { l.start -= d; l.end -= d }
                        return l
                    }
                    continue
                }
                let r = tracks[i].frameRange(s0, s1, rate: rate)
                tracks[i].channels = tracks[i].channels.map { var c = $0; c.removeSubrange(r); return c }
                if tracks[i].offset > s0 { tracks[i].offset = max(s0, tracks[i].offset - (s1 - s0)) }
            }
        }
        selEnd = selStart
    }

    func silenceSelection() {
        guard hasRange else { return }
        let (s0, s1) = (selStart, selEnd)
        perform("Silence") { tracks in
            for i in targetIndicesIn(tracks) {
                let r = tracks[i].frameRange(s0, s1, rate: rate)
                tracks[i].channels = tracks[i].channels.map { var c = $0; c.replaceSubrange(r, with: repeatElement(0, count: r.count)); return c }
            }
        }
    }

    func trimToSelection() {
        guard hasRange else { return }
        let (s0, s1) = (selStart, selEnd)
        perform("Trim Audio") { tracks in
            for i in targetIndicesIn(tracks) {
                let r = tracks[i].frameRange(s0, s1, rate: rate)
                let newOffset = max(tracks[i].offset, s0)
                tracks[i].channels = tracks[i].channels.map { Array($0[r]) }
                tracks[i].offset = newOffset
            }
        }
    }

    func duplicate() {
        guard hasRange else { return }
        let (s0, s1) = (selStart, selEnd)
        perform("Duplicate") { tracks in
            for i in targetIndicesIn(tracks) {
                let src = tracks[i]
                let r = src.frameRange(s0, s1, rate: rate)
                var t = Track(name: src.name + " copy")
                t.channels = src.channels.map { Array($0[r]) }
                t.offset = max(src.offset, s0)
                t.colorIndex = (src.colorIndex + 1) % RIO.trackColors.count
                tracks.append(t)
            }
        }
    }

    func splitNew() {
        guard hasRange else { return }
        let (s0, s1) = (selStart, selEnd)
        perform("Split New") { tracks in
            for i in targetIndicesIn(tracks) {
                let r = tracks[i].frameRange(s0, s1, rate: rate)
                var t = Track(name: tracks[i].name + " split")
                t.channels = tracks[i].channels.map { Array($0[r]) }
                t.offset = max(tracks[i].offset, s0)
                t.colorIndex = (tracks[i].colorIndex + 2) % RIO.trackColors.count
                tracks[i].channels = tracks[i].channels.map { var c = $0; c.replaceSubrange(r, with: repeatElement(0, count: r.count)); return c }
                tracks.append(t)
            }
        }
    }

    func insertSilenceAtCursor(seconds: Double) {
        let at = selStart
        perform("Insert Silence") { tracks in
            for i in targetIndicesIn(tracks) {
                let f = tracks[i].ensureCovers(at, rate: rate)
                let n = Int(seconds * rate)
                tracks[i].channels = tracks[i].channels.map { var c = $0; c.insert(contentsOf: repeatElement(0, count: n), at: f); return c }
            }
        }
        selEnd = at + seconds
    }

    private func targetIndicesIn(_ tracks: [Track]) -> [Int] {
        tracks.indices.filter { selectedTracks.contains(tracks[$0].id) && tracks[$0].kind == .audio }
    }

    // MARK: Tracks

    func addLabelTrack() {
        perform("New Label Track") { tracks in
            var t = Track(name: "Labels", kind: .label); t.height = 64
            tracks.append(t)
        }
    }

    func addAudioTrack(stereo: Bool) {
        perform("New Track") { tracks in
            var t = Track(name: stereo ? "Stereo Track" : "Mono Track")
            t.channels = stereo ? [[], []] : [[]]
            t.colorIndex = tracks.count % RIO.trackColors.count
            tracks.append(t)
        }
    }

    func addLabel(text: String = "") {
        let (s0, s1) = (selStart, selEnd)
        perform("Add Label") { tracks in
            if !tracks.contains(where: { $0.kind == .label }) {
                var t = Track(name: "Labels", kind: .label); t.height = 64; tracks.append(t)
            }
            let i = tracks.lastIndex { $0.kind == .label }!
            let n = tracks[i].labels.count + 1
            tracks[i].labels.append(StudioLabel(start: s0, end: s1, text: text.isEmpty ? "\(n)" : text))
            tracks[i].labels.sort { $0.start < $1.start }
        }
    }

    func renameLabel(_ ref: LabelRef, to text: String) {
        updateTrack(ref.trackID, name: "Edit Label") { t in
            if let k = t.labels.firstIndex(where: { $0.id == ref.labelID }) { t.labels[k].text = text }
        }
    }

    func deleteLabel(_ ref: LabelRef) {
        updateTrack(ref.trackID, name: "Delete Label") { t in t.labels.removeAll { $0.id == ref.labelID } }
    }

    private var liveSnapshot: [Track]?
    /// Continuous changes (sliders, resizing) apply immediately; `commitLive` makes them one undo step.
    func updateTrackLive(_ id: UUID, _ change: (inout Track) -> Void) {
        if liveSnapshot == nil { liveSnapshot = document.tracks }
        if let i = document.tracks.firstIndex(where: { $0.id == id }) { change(&document.tracks[i]) }
        syncEngine()
    }

    func commitLive(_ name: String) {
        guard let before = liveSnapshot else { return }
        liveSnapshot = nil
        registerUndo(name: name, restore: before, sel: (selStart, selEnd, selectedTracks))
    }

    func updateTrack(_ id: UUID, name: String, _ change: @escaping (inout Track) -> Void) {
        perform(name) { tracks in
            if let i = tracks.firstIndex(where: { $0.id == id }) { change(&tracks[i]) }
        }
    }

    func removeTrack(_ id: UUID) {
        perform("Remove Track") { tracks in tracks.removeAll { $0.id == id } }
        selectedTracks.remove(id)
    }

    func moveTrack(_ id: UUID, by delta: Int) {
        perform("Move Track") { tracks in
            guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
            let j = max(0, min(tracks.count - 1, i + delta))
            let t = tracks.remove(at: i); tracks.insert(t, at: j)
        }
    }

    func duplicateTrack(_ id: UUID) {
        perform("Duplicate Track") { tracks in
            guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
            var t = tracks[i]; t.id = UUID(); t.name += " copy"
            tracks.insert(t, at: i + 1)
        }
    }

    func makeMono(_ id: UUID) {
        updateTrack(id, name: "Mix Stereo Down to Mono") { t in
            guard t.channelCount > 1 else { return }
            let n = t.frameCount
            var m = [Float](repeating: 0, count: n)
            for c in t.channels { for i in 0..<n { m[i] += c[i] } }
            let k = 1 / Float(t.channelCount)
            t.channels = [m.map { $0 * k }]
        }
    }

    func splitStereo(_ id: UUID) {
        perform("Split Stereo Track") { tracks in
            guard let i = tracks.firstIndex(where: { $0.id == id }), tracks[i].channelCount == 2 else { return }
            var l = tracks[i], r = tracks[i]
            l.channels = [tracks[i].channels[0]]; l.name += " L"; l.pan = -1
            r.id = UUID(); r.channels = [tracks[i].channels[1]]; r.name += " R"; r.pan = 1
            tracks[i] = l; tracks.insert(r, at: i + 1)
        }
    }

    func makeStereo(_ id: UUID) {
        updateTrack(id, name: "Make Stereo") { t in
            if t.channelCount == 1 { t.channels = [t.channels[0], t.channels[0]] }
        }
    }

    func resampleProject(to newRate: Double) {
        let old = rate
        guard newRate != old else { return }
        perform("Resample Project") { tracks in
            for i in tracks.indices where tracks[i].kind == .audio {
                tracks[i].channels = AudioIO.resample(tracks[i].channels, from: old, to: newRate)
            }
        }
        document.sampleRate = newRate
        engine.configure(sampleRate: newRate)
    }

    // MARK: Time shift & drawing

    func shiftTrack(_ id: UUID, to offset: Double, commit: Bool, original: Double) {
        guard let i = document.tracks.firstIndex(where: { $0.id == id }) else { return }
        if commit {
            document.tracks[i].offset = original
            updateTrack(id, name: "Time Shift") { $0.offset = max(0, self.snapped(offset)) }
        } else {
            document.tracks[i].offset = max(0, offset)
        }
    }

    private var drawSnapshot: [Track]?
    func beginDraw() { drawSnapshot = document.tracks }
    func drawSample(trackID: UUID, channel: Int, from t0: Double, v0: Float, to t1: Double, v1: Float) {
        guard let i = document.tracks.firstIndex(where: { $0.id == trackID }), document.tracks[i].kind == .audio else { return }
        var t = document.tracks[i]
        guard channel < t.channelCount else { return }
        let a = t.frame(at: min(t0, t1), rate: rate), b = t.frame(at: max(t0, t1), rate: rate)
        let (va, vb) = t0 <= t1 ? (v0, v1) : (v1, v0)
        guard b >= 0, a < t.frameCount else { return }
        for f in max(0, a)...min(t.frameCount - 1, b) {
            let k = b == a ? 1 : Float(f - a) / Float(b - a)
            t.channels[channel][f] = max(-1, min(1, va + (vb - va) * k))
        }
        document.tracks[i] = t
        syncEngine()
    }
    func endDraw() {
        guard let before = drawSnapshot else { return }
        drawSnapshot = nil
        registerUndo(name: "Draw", restore: before, sel: (selStart, selEnd, selectedTracks))
    }

    // MARK: Effects

    var selectedAudio: [[Float]] {
        guard let i = targetIndices.first else { return [] }
        let t = document.tracks[i]
        let r = hasRange ? t.frameRange(selStart, selEnd, rate: rate) : 0..<t.frameCount
        return t.channels.map { Array($0[r]) }
    }

    func captureNoiseProfile() {
        let a = selectedAudio
        guard !a.isEmpty, (a.first?.count ?? 0) > NoiseReducer.fftSize else {
            errorMessage = "Select at least a fraction of a second of noise first."; return
        }
        noiseProfile = NoiseReducer.profile(a)
        infoMessage = "Noise profile captured. Now select the audio to clean and apply Noise Reduction."
    }

    func applyEffect(_ spec: EffectSpec, params: [String: Double]) {
        let ctx = EffectContext(noiseProfile: noiseProfile)
        let rate = self.rate
        if spec.category == .generate {
            busyMessage = "Generating \(spec.name)…"
            Task.detached(priority: .userInitiated) {
                do {
                    let out = try spec.process([], rate, params, ctx)
                    await MainActor.run { self.busyMessage = nil; self.insertGenerated(out, name: spec.name) }
                } catch {
                    await MainActor.run { self.busyMessage = nil; self.errorMessage = error.localizedDescription }
                }
            }
            return
        }
        let targets = targetIndices
        guard !targets.isEmpty else { errorMessage = "Select a track (tap its header) first."; return }
        let hadRange = hasRange
        let (s0, s1) = (selStart, selEnd)
        let inputs: [(Int, Range<Int>, [[Float]])] = targets.map { i in
            let t = document.tracks[i]
            let r = hadRange ? t.frameRange(s0, s1, rate: rate) : 0..<t.frameCount
            return (i, r, t.channels.map { Array($0[r]) })
        }
        busyMessage = "Applying \(spec.name)…"
        Task.detached(priority: .userInitiated) {
            do {
                var outputs: [(Int, Range<Int>, [[Float]])] = []
                for (i, r, x) in inputs where !r.isEmpty {
                    outputs.append((i, r, try spec.process(x, rate, params, ctx)))
                }
                await MainActor.run {
                    self.busyMessage = nil
                    var newLen: Double? = nil
                    self.perform(spec.name) { tracks in
                        for (i, r, y) in outputs where i < tracks.count {
                            tracks[i].channels = tracks[i].channels.enumerated().map { c, ch in
                                var z = ch; z.replaceSubrange(r, with: y[min(c, y.count - 1)]); return z
                            }
                            newLen = Double(y.first?.count ?? 0) / rate
                        }
                    }
                    if hadRange, let l = newLen { self.selEnd = self.selStart + l }
                }
            } catch {
                await MainActor.run { self.busyMessage = nil; self.errorMessage = error.localizedDescription }
            }
        }
    }

    func previewEffect(_ spec: EffectSpec, params: [String: Double]) {
        let ctx = EffectContext(noiseProfile: noiseProfile)
        let rate = self.rate
        var input = selectedAudio
        let maxN = Int(rate * 6)
        input = input.map { Array($0.prefix(maxN)) }
        Task.detached(priority: .userInitiated) {
            if let out = try? spec.process(spec.category == .generate ? [] : input, rate, params, ctx) {
                let clipped = out.map { Array($0.prefix(maxN)) }
                await MainActor.run { self.engine.playPreview(clipped) }
            }
        }
    }

    private func insertGenerated(_ audio: [[Float]], name: String) {
        guard let len = audio.first?.count, len > 0 else { return }
        let at = selStart
        let (s0, s1, had) = (selStart, selEnd, hasRange)
        perform("Generate \(name)") { tracks in
            var targets = tracks.indices.filter { selectedTracks.contains(tracks[$0].id) && tracks[$0].kind == .audio }
            if targets.isEmpty {
                var t = Track(name: name); t.channels = [[]]; t.offset = at
                t.colorIndex = tracks.count % RIO.trackColors.count
                tracks.append(t); targets = [tracks.count - 1]
                selectedTracks = [t.id]
                tracks[targets[0]].channels = audio
                return
            }
            for i in targets {
                var t = tracks[i]
                if had { let r = t.frameRange(s0, s1, rate: rate); t.channels = t.channels.map { var c = $0; c.removeSubrange(r); return c } }
                let f = t.ensureCovers(at, rate: rate)
                t.channels = t.channels.enumerated().map { c, ch in var x = ch; x.insert(contentsOf: audio[min(c, audio.count - 1)], at: f); return x }
                tracks[i] = t
            }
        }
        selEnd = at + Double(len) / rate
    }

    // MARK: Analysis

    func findBeats() {
        let a = selectedAudio, rate = self.rate
        let origin = hasRange ? selStart : (document.tracks.first { selectedTracks.contains($0.id) }?.offset ?? 0)
        guard !a.isEmpty else { errorMessage = "Select a track first."; return }
        busyMessage = "Finding the tempo…"
        Task.detached {
            let r = DSP.estimateBPM(a, rate: rate)
            await MainActor.run {
                self.busyMessage = nil
                guard let r else { self.errorMessage = "Need at least 4 seconds of music to find the tempo."; return }
                self.document.bpm = (r.bpm * 1000).rounded() / 1000
                self.infoMessage = String(format: "Estimated tempo: %.3f BPM · first beat at %.3f s. Project BPM updated.", r.bpm, origin + r.firstBeat)
            }
        }
    }

    func findClipping() {
        let rate = self.rate
        var spots: [Double] = []
        for i in targetIndices {
            let t = document.tracks[i]
            for ch in t.channels {
                var run = 0
                for (k, v) in ch.enumerated() {
                    if abs(v) >= 0.999 { run += 1; if run == 3 { spots.append(t.offset + Double(k) / rate) } } else { run = 0 }
                }
            }
        }
        guard !spots.isEmpty else { infoMessage = "No clipping found."; return }
        let merged = spots.sorted().reduce(into: [Double]()) { acc, s in if (acc.last ?? -1) + 0.05 < s { acc.append(s) } }
        perform("Find Clipping") { tracks in
            var t = Track(name: "Clipping", kind: .label); t.height = 64
            t.labels = merged.prefix(2000).map { StudioLabel(start: $0, end: $0, text: "clip") }
            tracks.append(t)
        }
        infoMessage = "Found \(merged.count) clipped spots — marked on a new label track."
    }

    // MARK: Export

    func mixdown(range: ClosedRange<Double>?, selectedOnly: Bool) -> [[Float]] {
        let tracks = document.tracks.filter { $0.kind == .audio && (!selectedOnly || selectedTracks.contains($0.id)) }
        let anySolo = tracks.contains { $0.isSolo }
        let live = tracks.filter { !$0.isMuted && (!anySolo || $0.isSolo) }
        let start = range?.lowerBound ?? 0
        let end = range?.upperBound ?? (live.map { $0.end(rate: rate) }.max() ?? 0)
        let n = max(0, Int((end - start) * rate))
        let stereo = live.contains { $0.channelCount > 1 || abs($0.pan) > 0.001 }
        var out = [[Float]](repeating: [Float](repeating: 0, count: n), count: stereo ? 2 : 1)
        for t in live {
            let g = powf(10, t.gainDB / 20)
            let angle = (Double(t.pan) + 1) * .pi / 4
            let gl = stereo ? g * Float(cos(angle) * 2.0.squareRoot()) : g
            let gr = g * Float(sin(angle) * 2.0.squareRoot())
            let base = Int(((t.offset - start) * rate).rounded())
            for i in 0..<t.frameCount {
                let o = base + i
                if o < 0 { continue }; if o >= n { break }
                let l = t.channels[0][i]
                let r = t.channelCount > 1 ? t.channels[1][i] : l
                out[0][o] += l * gl
                if stereo { out[1][o] += r * gr }
            }
        }
        return out
    }

    func labelsText() -> String {
        document.tracks.filter { $0.kind == .label }.flatMap(\.labels).sorted { $0.start < $1.start }
            .map { String(format: "%.6f\t%.6f\t%@", $0.start, $0.end, $0.text) }.joined(separator: "\n")
    }
}

struct LabelRef: Identifiable { var trackID: UUID; var labelID: UUID; var id: UUID { labelID } }

/// High-frequency values (playhead, meters) kept out of EditorModel so they don't redraw everything.
final class TransportClock: ObservableObject {
    @Published var position: Double = 0
    @Published var meterL: Float = 0
    @Published var meterR: Float = 0
    @Published var recordedSeconds: Double = 0
}

private final class DisplayLinkProxy {
    weak var model: EditorModel?
    init(_ m: EditorModel) { model = m }
    @MainActor @objc func tick() { model?.tick() }
}
