import SwiftUI

/// Every command in the app, grouped the way Audacity's menu bar groups them.
/// The same menus power the top menu bar and the long-press command panel,
/// so nothing is ever hidden in only one place.
enum StudioMenu: String, CaseIterable, Identifiable {
    case file = "File", edit = "Edit", select = "Select", view = "View", transport = "Transport"
    case tracks = "Tracks", generate = "Generate", effect = "Effect", analyze = "Analyze"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .file: "folder"
        case .edit: "scissors"
        case .select: "selection.pin.in.out"
        case .view: "magnifyingglass"
        case .transport: "play.circle"
        case .tracks: "square.stack.3d.up"
        case .generate: "waveform.path.badge.plus"
        case .effect: "wand.and.stars"
        case .analyze: "chart.xyaxis.line"
        }
    }

    var blurb: String {
        switch self {
        case .file: "Import, export, project"
        case .edit: "Split, trim, cut, paste"
        case .select: "All, none, extend"
        case .view: "Zoom, beat grid"
        case .transport: "Play, record, loop"
        case .tracks: "Add, duplicate, stereo"
        case .generate: "Tones, noise, silence"
        case .effect: "Fades, EQ, pitch, more"
        case .analyze: "Spectrum, tempo, loudness"
        }
    }
}

/// The items of one menu. `done` runs after any item is chosen (the command panel closes itself with it).
struct StudioMenuItems: View {
    let menu: StudioMenu
    @ObservedObject var model: EditorModel
    var done: () -> Void = {}

    private var selectedTrack: Track? {
        model.tracks.first { model.selectedTracks.contains($0.id) }
    }

    var body: some View {
        switch menu {
        case .file:
            item("Import Audio…", "square.and.arrow.down") { model.presentSheet(\.showImporter) }
            item("Export Audio…", "square.and.arrow.up", disabled: model.tracks.isEmpty) { model.presentSheet(\.showExport) }
            Divider()
            item("Project Settings…", "gearshape") { model.presentSheet(\.showProject) }

        case .edit:
            Section {
                item("Undo", "arrow.uturn.backward", disabled: !model.canUndo) { model.undo() }
                item("Redo", "arrow.uturn.forward", disabled: !model.canRedo) { model.redo() }
            }
            Section {
                item("Cut", "scissors", disabled: !model.hasRange) { model.cut() }
                item("Copy", "doc.on.doc", disabled: !model.hasRange) { model.copy() }
                item("Paste", "doc.on.clipboard", disabled: model.clipboard.isEmpty) { model.paste() }
                item("Delete", "delete.left", disabled: !model.hasRange, role: .destructive) { model.deleteSelection() }
            }
            Section("Audio") {
                item("Split New", "square.split.1x2", disabled: !model.hasRange) { model.splitNew() }
                item("Trim Audio", "crop", disabled: !model.hasRange) { model.trimToSelection() }
                item("Silence Audio", "speaker.slash", disabled: !model.hasRange) { model.silenceSelection() }
                item("Duplicate", "plus.square.on.square", disabled: !model.hasRange) { model.duplicate() }
                item("Insert 1 Second of Silence", "plus.rectangle") { model.insertSilenceAtCursor(seconds: 1) }
            }
            Section("Labels") {
                item("Add Label", "tag") { model.addLabel() }
            }
            if !model.hasRange {
                Section { Text("Tip: drag across a track to select a region") }
            }

        case .select:
            item("Select All", "checkmark.circle") { model.selectAll() }
            item("Select None", "circle.dashed") { model.selectNone() }
            Section("Extend Selection") {
                item("To Start of Project", "arrow.left.to.line") { model.selectionToStart() }
                item("To End of Project", "arrow.right.to.line") { model.selectionToEnd() }
            }
            Section {
                item("Zoom to Selection", "arrow.up.left.and.down.right.magnifyingglass", disabled: !model.hasRange) { model.zoomToSelection() }
            }

        case .view:
            item("Zoom In", "plus.magnifyingglass") { model.zoomIn() }
            item("Zoom Out", "minus.magnifyingglass") { model.zoomOut() }
            item("Zoom to Selection", "arrow.up.left.and.down.right.magnifyingglass", disabled: !model.hasRange) { model.zoomToSelection() }
            item("Fit Project to Width", "arrow.left.and.right.square") { model.zoomToFit() }
            Section("Beat Grid") {
                Toggle(isOn: $model.showBeatGrid) { Label("Show Beat Grid", systemImage: "grid") }
                Toggle(isOn: $model.snapToBeats) { Label("Snap to Beat Grid", systemImage: "squareshape.split.3x3") }
            }

        case .transport:
            item(model.isPlaying ? "Stop" : "Play", model.isPlaying ? "stop.fill" : "play.fill") { model.togglePlay() }
            item(model.isRecording ? "Stop Recording" : "Record", "record.circle") {
                model.isRecording ? model.stopRecording() : model.record()
            }
            Section {
                item("Skip to Start", "backward.end.fill") { model.skipToStart() }
                item("Skip to End", "forward.end.fill") { model.skipToEnd() }
                Toggle(isOn: $model.loopPlayback) { Label("Loop Selection", systemImage: "repeat") }
            }

        case .tracks:
            Section("Add New") {
                item("Mono Track", "waveform") { model.addAudioTrack(stereo: false) }
                item("Stereo Track", "waveform.badge.plus") { model.addAudioTrack(stereo: true) }
                item("Label Track", "tag") { model.addLabelTrack() }
            }
            if let t = selectedTrack {
                Section("Selected: \(t.name)") {
                    item("Duplicate Track", "plus.square.on.square") { model.duplicateTrack(t.id) }
                    item("Move Up", "arrow.up") { model.moveTrack(t.id, by: -1) }
                    item("Move Down", "arrow.down") { model.moveTrack(t.id, by: 1) }
                    if t.kind == .audio {
                        if t.channels.count == 2 {
                            item("Split Stereo Track", "arrow.triangle.branch") { model.splitStereo(t.id) }
                            item("Make Mono", "circle") { model.makeMono(t.id) }
                        } else {
                            item("Make Stereo", "circle.circle") { model.makeStereo(t.id) }
                        }
                    }
                    item("Remove Track", "trash", role: .destructive) { model.removeTrack(t.id) }
                }
            } else {
                Section { Text("Tap a track to select it for more options") }
            }

        case .generate:
            ForEach(EffectCatalog.generators) { e in item(e.name, e.symbol) { model.presentEffect(e) } }

        case .effect:
            let groups = Dictionary(grouping: EffectCatalog.effects, by: \.group)
            ForEach(groups.keys.sorted(), id: \.self) { g in
                Section(g) {
                    ForEach(groups[g]!) { e in item(e.name, e.symbol) { model.presentEffect(e) } }
                }
            }
            Section("Noise Reduction") {
                item("Get Noise Profile", "waveform.badge.magnifyingglass") { model.captureNoiseProfile() }
            }

        case .analyze:
            item("Plot Spectrum", "chart.bar.xaxis") { model.presentSheet(\.showSpectrum) }
            item("Find Tempo (BPM)", "metronome") { model.findBeats() }
            item("Find Clipping", "exclamationmark.triangle") { model.findClipping() }
            item("Measure Loudness", "gauge.with.dots.needle.33percent") { model.measureLoudness() }
        }
    }

    @ViewBuilder
    private func item(_ title: String, _ symbol: String, disabled: Bool = false,
                      role: ButtonRole? = nil, _ action: @escaping () -> Void) -> some View {
        Button(role: role) {
            action()
            done()
        } label: { Label(title, systemImage: symbol) }
        .disabled(disabled)
    }
}

/// Audacity-style menu bar: always visible across the top of the editor.
struct StudioMenuBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(StudioMenu.allCases) { m in
                    Menu {
                        StudioMenuItems(menu: m, model: model)
                    } label: {
                        Text(m.rawValue)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(RIO.silver)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                    }
                    .menuOrder(.fixed)
                    .buttonStyle(MenuBarItemStyle())
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 40)
        .background(RIO.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(RIO.barGradient).frame(height: 1).opacity(0.6) }
    }
}

private struct MenuBarItemStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(configuration.isPressed ? RIO.pink.opacity(0.22) : .clear))
    }
}

/// Long-press panel: the most-used edits as big buttons, then every menu as a tile.
struct CommandPanel: View {
    @ObservedObject var model: EditorModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if model.hasRange {
                    sectionTitle("Selection")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                        quick("Split New", "square.split.1x2") { model.splitNew() }
                        quick("Trim", "crop") { model.trimToSelection() }
                        quick("Cut", "scissors") { model.cut() }
                        quick("Copy", "doc.on.doc") { model.copy() }
                        quick("Delete", "delete.left") { model.deleteSelection() }
                        quick("Silence", "speaker.slash") { model.silenceSelection() }
                        quick("Duplicate", "plus.square.on.square") { model.duplicate() }
                        quick("Play", "play.fill") { model.play() }
                    }
                } else {
                    sectionTitle("Quick")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                        quick("Select All", "checkmark.circle") { model.selectAll() }
                        quick("Paste", "doc.on.clipboard", disabled: model.clipboard.isEmpty) { model.paste() }
                        quick("Add Label", "tag") { model.addLabel() }
                        quick(model.isPlaying ? "Stop" : "Play", model.isPlaying ? "stop.fill" : "play.fill") { model.togglePlay() }
                    }
                }
                sectionTitle("All Menus")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: sizeClass == .compact ? 2 : 3), spacing: 10) {
                    ForEach(StudioMenu.allCases) { m in
                        Menu {
                            StudioMenuItems(menu: m, model: model) { model.showCommandPanel = false }
                        } label: { tile(m) }
                        .menuOrder(.fixed)
                    }
                }
            }
            .padding(18)
        }
        .frame(idealWidth: 540, idealHeight: 780)
        .background(LinearGradient(colors: [Color(hex: 0x241332), RIO.panel], startPoint: .top, endPoint: .bottom))
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("What do you want to do?").font(.system(size: 20, weight: .heavy))
                Text(model.hasRange
                     ? "Selected \(TimeFormat.clock(model.selStart)) – \(TimeFormat.clock(model.selEnd))"
                     : "Nothing selected yet. Drag across a track to select a region.")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(RIO.blush.opacity(0.8))
            }
            Spacer()
            Button { model.showCommandPanel = false } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 26)).symbolRenderingMode(.hierarchical)
            }
            .tint(RIO.blush)
            .accessibilityLabel("Close")
        }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 11, weight: .heavy)).tracking(1.4).foregroundStyle(RIO.pinkSoft)
    }

    private func quick(_ title: String, _ symbol: String, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            model.showCommandPanel = false
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                Text(title).font(.system(size: 13, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [RIO.pink.opacity(0.85), RIO.violet.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .shadow(color: RIO.pink.opacity(0.35), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    private func tile(_ m: StudioMenu) -> some View {
        HStack(spacing: 10) {
            Image(systemName: m.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(RIO.pink).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.rawValue).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                Text(m.blurb).font(.system(size: 11, weight: .medium)).foregroundStyle(RIO.blush.opacity(0.7))
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(RIO.blush.opacity(0.5))
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(RIO.pink.opacity(0.3)))
    }
}

extension EditorModel {
    /// Opens a sheet once the command panel (if showing) has finished closing.
    func presentSheet(_ flag: ReferenceWritableKeyPath<EditorModel, Bool>) {
        let delay = showCommandPanel ? 0.45 : 0
        showCommandPanel = false
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self[keyPath: flag] = true }
    }

    func presentEffect(_ e: EffectSpec) {
        let delay = showCommandPanel ? 0.45 : 0
        showCommandPanel = false
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.open(e) }
    }

    func open(_ e: EffectSpec) {
        if e.params.isEmpty { applyEffect(e, params: [:]) } else { effectToEdit = e }
    }

    func measureLoudness() {
        let a = selectedAudio, r = rate
        guard !a.isEmpty else { errorMessage = "Select a track first."; return }
        let lufs = DSP.integratedLUFS(a, rate: r)
        let peak = DSP.dB(DSP.peak(a)), rms = DSP.dB(DSP.rms(a))
        infoMessage = String(format: "Peak %.2f dBFS · RMS %.2f dBFS · Loudness %@ LUFS", peak, rms,
                             lufs.isFinite ? String(format: "%.1f", lufs) : "—")
    }
}
