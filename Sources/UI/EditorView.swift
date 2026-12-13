import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @ObservedObject var document: StudioDocument
    @StateObject private var model: EditorModel
    @Environment(\.undoManager) private var undoManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showImporter = false
    @State private var showExport = false
    @State private var effectToEdit: EffectSpec?
    @State private var showSpectrum = false
    @State private var showProject = false
    @State private var labelText = ""

    init(document: StudioDocument) {
        self.document = document
        _model = StateObject(wrappedValue: EditorModel(document: document))
    }

    var body: some View {
        VStack(spacing: 0) {
            TransportBar(model: model, clock: model.clock)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ToolPicker(model: model)
                        .frame(height: 30)
                    TrackHeaderColumn(model: model, document: document)
                }
                .frame(width: sizeClass == .compact ? 58 : 210)
                .background(RIO.panel)
                Rectangle().fill(Color.black).frame(width: 1)
                VStack(spacing: 0) {
                    RulerView(model: model).frame(height: 30)
                    TimelineCanvas(model: model, document: document)
                        .dropDestination(for: URL.self) { urls, _ in model.importFiles(urls); return true }
                }
            }
            EditBar(model: model, showImporter: $showImporter, showExport: $showExport,
                    effectToEdit: $effectToEdit, showSpectrum: $showSpectrum, showProject: $showProject)
        }
        .background(RIO.ink)
        .preferredColorScheme(.dark)
        .tint(RIO.pink)
        .toolbarBackground(RIO.panel, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { RIOWordmark(size: 18) }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showImporter = true } label: { Label("Import", systemImage: "square.and.arrow.down") }
                Button { showExport = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .disabled(document.tracks.isEmpty)
            }
        }
        .onAppear {
            model.undoManager = undoManager
            #if DEBUG
            if document.tracks.isEmpty, let p = ProcessInfo.processInfo.environment["RIO_AUTOIMPORT"] {
                model.importFiles([URL(fileURLWithPath: p)])
                if ProcessInfo.processInfo.environment["RIO_SELFTEST"] != nil {
                    Task {
                        while document.tracks.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
                        let chans = document.tracks[0].channels, rate = document.sampleRate
                        let report = await Task.detached { await SelfTest.run(audio: chans, rate: rate) }.value
                        let out = URL.documentsDirectory.appendingPathComponent("selftest.txt")
                        try? report.write(to: out, atomically: true, encoding: .utf8)
                        model.infoMessage = report.hasSuffix("ALL PASSED") ? "Self-test: all passed" : "Self-test: failures — see selftest.txt"
                    }
                }
            }
            #endif
        }
        .onChange(of: undoManager) { _, um in model.undoManager = um }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio, .oggVorbis, .movie], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { model.importFiles(urls) }
        }
        .sheet(isPresented: $showExport) { ExportSheet(model: model) }
        .sheet(item: $effectToEdit) { spec in EffectSheet(model: model, spec: spec) }
        .sheet(isPresented: $showSpectrum) { SpectrumSheet(model: model) }
        .sheet(isPresented: $showProject) { ProjectSheet(model: model, document: document) }
        .alert("Edit Label", isPresented: Binding(get: { model.labelToEdit != nil }, set: { if !$0 { model.labelToEdit = nil } })) {
            TextField("Label", text: $labelText)
            Button("Save") { if let r = model.labelToEdit { model.renameLabel(r, to: labelText) } }
            Button("Delete", role: .destructive) { if let r = model.labelToEdit { model.deleteLabel(r) } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.labelToEdit?.labelID) { _, id in
            if let r = model.labelToEdit, let t = document.tracks.first(where: { $0.id == r.trackID }),
               let l = t.labels.first(where: { $0.id == id }) { labelText = l.text }
        }
        .alert("Rave It Out Studio", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
        .overlay(alignment: .top) { Toast(model: model) }
        .overlay { if let busy = model.busyMessage { BusyOverlay(text: busy) } }
        .focusedSceneValue(\.editor, model)
    }
}

struct Toast: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        if let msg = model.infoMessage {
            Text(msg)
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(RIO.panelRaised).overlay(Capsule().stroke(RIO.pink.opacity(0.6))))
                .shadow(color: RIO.pink.opacity(0.4), radius: 12)
                .padding(.top, 90)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { model.infoMessage = nil }
                .task(id: msg) { try? await Task.sleep(for: .seconds(5)); if model.infoMessage == msg { model.infoMessage = nil } }
        }
    }
}

/// Shown while importing, applying effects and exporting: the logo over a live, dancing waveform.
struct BusyOverlay: View {
    var text: String
    @State private var appeared = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            RIO.ink.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 22) {
                Image("RIOStudioLogo")
                    .resizable().scaledToFit()
                    .frame(width: 230)
                    .shadow(color: RIO.pink.opacity(0.5), radius: 18)
                LoadingWave()
                    .frame(width: 240, height: 56)
                Text(text)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(RIO.silver)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: 280)
                    .contentTransition(.opacity)
            }
            .padding(.horizontal, 34).padding(.vertical, 30)
            .background(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(RIO.panelRaised.opacity(0.92))
                    .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [RIO.pink.opacity(0.7), RIO.violet.opacity(0.3)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1))
            )
            .shadow(color: RIO.pink.opacity(0.25), radius: 40)
            .scaleEffect(appeared ? 1 : 0.92)
            .opacity(appeared ? 1 : 0)
        }
        .onAppear { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { appeared = true } }
        .accessibilityElement(children: .combine)
    }
}

/// Mirrored gradient bars that ripple like a playing waveform.
struct LoadingWave: View {
    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                let bars = 26
                let gap = size.width / CGFloat(bars)
                let bw = gap * 0.55
                for i in 0..<bars {
                    let p = Double(i) / Double(bars - 1)
                    let env = sin(p * .pi)
                    let v = 0.18 + 0.82 * env * (0.55 + 0.45 * sin(t * 5.2 - p * 9) * cos(t * 2.1 + p * 4))
                    let h = max(4, size.height * CGFloat(abs(v)))
                    let rect = CGRect(x: CGFloat(i) * gap + (gap - bw) / 2, y: (size.height - h) / 2, width: bw, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: bw / 2),
                             with: .linearGradient(Gradient(colors: [RIO.pinkSoft, RIO.pink, RIO.violet]),
                                                   startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY)))
                }
            }
        }
        .shadow(color: RIO.pink.opacity(0.6), radius: 10)
    }
}

// MARK: Transport

struct TransportBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var clock: TransportClock
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Group {
                Button { model.skipToStart() } label: { Image(systemName: "backward.end.fill") }
                    .keyboardShortcut(.home, modifiers: [])
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 22, weight: .bold))
                }
                .buttonStyle(RIOButtonStyle(prominent: true))
                .frame(width: 52, height: 52)
                Button { model.stop() } label: { Image(systemName: "stop.fill") }
                Button { model.isRecording ? model.stopRecording() : model.record() } label: {
                    Image(systemName: model.isRecording ? "stop.circle.fill" : "record.circle").font(.system(size: 20, weight: .bold))
                }
                .buttonStyle(RIOButtonStyle(prominent: true, tint: .red))
                .frame(width: 46, height: 46)
                if !compact {
                    Button { model.skipToEnd() } label: { Image(systemName: "forward.end.fill") }
                        .keyboardShortcut(.end, modifiers: [])
                }
                if !compact {
                    Toggle(isOn: $model.loopPlayback) { Image(systemName: "repeat") }
                        .toggleStyle(.button)
                        .help("Loop the selection")
                }
            }
            .buttonStyle(RIOButtonStyle())

            TimeDisplay(model: model, clock: clock)

            if !compact {
            VStack(alignment: .leading, spacing: 2) {
                Text("SPEED").font(.system(size: 9, weight: .heavy)).tracking(1.5).foregroundStyle(RIO.blush.opacity(0.7))
                HStack(spacing: 6) {
                    Slider(value: $model.playSpeed, in: 0.25...2, step: 0.05) { Text("Speed") }
                        .frame(width: 110)
                        .onChange(of: model.playSpeed) { _, s in model.engine.setSpeed(s) }
                    Text(String(format: "%.2f×", model.playSpeed)).font(.caption.monospacedDigit()).foregroundStyle(RIO.silver)
                        .onTapGesture(count: 2) { model.playSpeed = 1 }
                }
            }
            Spacer(minLength: 8)
            LevelMeter(clock: clock).frame(width: 160, height: 26)
            }
        }
        .padding(.horizontal, compact ? 8 : 14)
        .padding(.vertical, 8)
        .background(LinearGradient(colors: [RIO.panelRaised, RIO.panel], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .bottom) { Rectangle().fill(RIO.barGradient).frame(height: 2).opacity(0.85) }
    }
}

struct TimeDisplay: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var clock: TransportClock
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        let t = model.isRecording ? model.selStart + clock.recordedSeconds : (model.isPlaying ? clock.position : model.selStart)
        VStack(alignment: .leading, spacing: 0) {
            Text(TimeFormat.clock(t))
                .font(.system(size: sizeClass == .compact ? 22 : 30, weight: .heavy, design: .rounded).monospacedDigit().italic())
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(RIO.logoGradient)
                .shadow(color: RIO.pink.opacity(0.45), radius: 8)
            HStack(spacing: 8) {
                Text(model.isRecording ? "● REC" : (model.isPlaying ? "PLAYING" : "STOPPED"))
                    .foregroundStyle(model.isRecording ? .red : RIO.blush.opacity(0.75))
                if sizeClass != .compact {
                    Text("\(Int(model.document.sampleRate)) Hz")
                    Text(String(format: "%.2f BPM", model.document.bpm))
                }
            }
            .lineLimit(1)
            .fixedSize()
            .font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(RIO.blush.opacity(0.6))
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(RIO.pink.opacity(0.25)))
    }
}

struct LevelMeter: View {
    @ObservedObject var clock: TransportClock
    var body: some View {
        VStack(spacing: 3) {
            bar(clock.meterL)
            bar(clock.meterR)
        }
    }
    private func bar(_ v: Float) -> some View {
        GeometryReader { g in
            let db = max(-60, DSP.dB(v))
            let frac = CGFloat((db + 60) / 60)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.07))
                Capsule()
                    .fill(LinearGradient(colors: [RIO.violet, RIO.pink, v > 0.98 ? .red : RIO.pinkSoft], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, g.size.width * frac))
                    .animation(.linear(duration: 0.05), value: frac)
            }
        }
    }
}

// MARK: Tools & track headers

struct ToolPicker: View {
    @ObservedObject var model: EditorModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    var body: some View {
        if sizeClass == .compact { compactBody } else { fullBody }
    }
    /// Narrow screens: one icon menu with both pickers (the Pencil picker only on iPad).
    private var compactBody: some View {
        Menu {
            if UIDevice.current.userInterfaceIdiom == .pad {
                Picker("Apple Pencil", selection: $model.pencilMode) {
                    ForEach(PencilMode.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                }
            }
            Picker("Finger", selection: $model.fingerMode) {
                ForEach(FingerMode.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
        } label: {
            Image(systemName: model.fingerMode == .select ? "hand.point.up.left.fill" : "arrow.left.and.right")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(RIO.pink)
                .frame(width: 58, height: 30)
                .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RIO.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black).frame(height: 1) }
    }
    private var fullBody: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("Apple Pencil", selection: $model.pencilMode) {
                    ForEach(PencilMode.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                }
            } label: {
                Label(model.pencilMode.rawValue, systemImage: "applepencil")
                    .font(.caption.weight(.bold))
            }
            Spacer()
            Menu {
                Picker("Finger", selection: $model.fingerMode) {
                    ForEach(FingerMode.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
                }
            } label: {
                Label(model.fingerMode.rawValue, systemImage: "hand.point.up.left")
                    .font(.caption.weight(.bold))
            }
        }
        .padding(.horizontal, 8)
        .foregroundStyle(RIO.pink)
        .background(RIO.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black).frame(height: 1) }
    }
}

struct AdaptiveLabelStyle: LabelStyle {
    var compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        if compact { configuration.icon.font(.title3) } else { Label(configuration) }
    }
}

struct TrackHeaderColumn: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var document: StudioDocument
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var dragStartY: CGFloat?
    var body: some View {
        GeometryReader { _ in
            VStack(spacing: 0) {
                ForEach(document.tracks) { t in
                    TrackHeader(model: model, track: t)
                        .frame(height: t.height)
                }
                Menu {
                    Button { model.addAudioTrack(stereo: true) } label: { Label("Stereo Track", systemImage: "waveform") }
                    Button { model.addAudioTrack(stereo: false) } label: { Label("Mono Track", systemImage: "waveform") }
                    Button { model.addLabelTrack() } label: { Label("Label Track", systemImage: "tag") }
                } label: {
                    Label("Add Track", systemImage: "plus.circle.fill")
                        .labelStyle(AdaptiveLabelStyle(compact: sizeClass == .compact))
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .foregroundStyle(RIO.pink)
            }
            .offset(y: -model.scrollY)
        }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 8)
            .onChanged { v in
                if dragStartY == nil { dragStartY = model.scrollY }
                let total = document.tracks.reduce(0) { $0 + $1.height }
                model.scrollY = min(max(0, total - 120), max(0, (dragStartY ?? 0) - v.translation.height))
            }
            .onEnded { v in
                dragStartY = nil
                model.flingY = v.predictedEndTranslation.height - v.translation.height
            })
    }
}

struct TrackHeader: View {
    @ObservedObject var model: EditorModel
    var track: Track
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showMixer = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var resizeStart: CGFloat?

    var selected: Bool { model.selectedTracks.contains(track.id) }
    var color: Color { Color(uiColor: RIO.trackColors[track.colorIndex % RIO.trackColors.count]) }

    var body: some View {
        Group {
            if sizeClass == .compact { compactContent } else { fullContent }
        }
        .background(selected ? RIO.laneSelected : RIO.panel)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(RIO.barGradient).frame(width: 3) } }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.black).frame(height: 1)
                .frame(maxWidth: .infinity, minHeight: 10, alignment: .bottom)
                .contentShape(Rectangle())
                .gesture(DragGesture().onChanged { v in
                    if resizeStart == nil { resizeStart = track.height }
                    model.updateTrackLive(track.id) { $0.height = max(56, min(600, (resizeStart ?? 160) + v.translation.height)) }
                }.onEnded { _ in resizeStart = nil; model.commitLive("Resize Track") })
        }
        .contentShape(Rectangle())
        .onTapGesture { model.toggleTrackSelection(track.id) }
        .alert("Rename Track", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { model.updateTrack(track.id, name: "Rename Track") { $0.name = newName } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showMixer) { mixerSheet }
    }

    /// iPhone: a slim strip — colour, menu, M and S. Volume and pan live in a sheet.
    private var compactContent: some View {
        VStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 26, height: 4)
            trackMenu
            if track.kind == .audio && track.height >= 100 {
                toggle("M", on: track.isMuted, tint: RIO.crimson) { model.updateTrack(track.id, name: "Mute") { $0.isMuted.toggle() } }
                toggle("S", on: track.isSolo, tint: RIO.violet) { model.updateTrack(track.id, name: "Solo") { $0.isSolo.toggle() } }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var mixerSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 22)
                Text(track.name).font(.headline).lineLimit(1)
                Spacer()
                Text(String(format: "%+.1f dB", track.gainDB)).font(.subheadline.monospacedDigit()).foregroundStyle(RIO.silver)
            }
            HStack(spacing: 10) {
                toggle("M", on: track.isMuted, tint: RIO.crimson) { model.updateTrack(track.id, name: "Mute") { $0.isMuted.toggle() } }
                toggle("S", on: track.isSolo, tint: RIO.violet) { model.updateTrack(track.id, name: "Solo") { $0.isSolo.toggle() } }
                Text(track.channelCount == 2 ? "Stereo" : "Mono").font(.caption.weight(.semibold)).foregroundStyle(RIO.blush.opacity(0.7))
            }
            LabeledSlider(symbol: "speaker.wave.2.fill", value: Binding(get: { Double(track.gainDB) }, set: { v in
                model.updateTrackLive(track.id) { $0.gainDB = Float(v) }
            }), range: -36...12, onCommit: { model.commitLive("Gain") })
            LabeledSlider(symbol: "l.joystick.tilt.left", value: Binding(get: { Double(track.pan) }, set: { v in
                model.updateTrackLive(track.id) { $0.pan = Float(abs(v) < 0.04 ? 0 : v) }
            }), range: -1...1, onCommit: { model.commitLive("Pan") })
        }
        .padding(22)
        .presentationDetents([.height(220)])
        .presentationBackground(RIO.panel)
        .preferredColorScheme(.dark)
        .tint(RIO.pink)
    }

    private var fullContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 18)
                Text(track.name).font(.system(size: 14, weight: .bold)).lineLimit(1).foregroundStyle(.white)
                Spacer(minLength: 0)
                trackMenu
            }
            if track.kind == .audio && track.height >= 110 {
                HStack(spacing: 6) {
                    toggle("M", on: track.isMuted, tint: RIO.crimson) { model.updateTrack(track.id, name: "Mute") { $0.isMuted.toggle() } }
                    toggle("S", on: track.isSolo, tint: RIO.violet) { model.updateTrack(track.id, name: "Solo") { $0.isSolo.toggle() } }
                    Text(track.channelCount == 2 ? "Stereo" : "Mono").font(.caption2.weight(.semibold)).foregroundStyle(RIO.blush.opacity(0.7))
                    Spacer()
                    Text(String(format: "%+.1f dB", track.gainDB)).font(.caption2.monospacedDigit()).foregroundStyle(RIO.silver.opacity(0.8))
                }
                LabeledSlider(symbol: "speaker.wave.2.fill", value: Binding(get: { Double(track.gainDB) }, set: { v in
                    model.updateTrackLive(track.id) { $0.gainDB = Float(v) }
                }), range: -36...12, onCommit: { model.commitLive("Gain") })
                LabeledSlider(symbol: "l.joystick.tilt.left", value: Binding(get: { Double(track.pan) }, set: { v in
                    model.updateTrackLive(track.id) { $0.pan = Float(abs(v) < 0.04 ? 0 : v) }
                }), range: -1...1, onCommit: { model.commitLive("Pan") })
            } else if track.kind == .label {
                Text("\(track.labels.count) labels").font(.caption).foregroundStyle(RIO.blush.opacity(0.7))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var trackMenu: some View {
        Menu {
            Button { newName = track.name; renaming = true } label: { Label("Rename…", systemImage: "pencil") }
            if track.kind == .audio && sizeClass == .compact {
                Button { showMixer = true } label: { Label("Volume & Pan…", systemImage: "slider.horizontal.3") }
            }
            Menu {
                ForEach(0..<RIO.trackColors.count, id: \.self) { i in
                    Button { model.updateTrack(track.id, name: "Track Color") { $0.colorIndex = i } } label: {
                        Text(["Pink", "Violet", "Cyan", "Gold", "Mint", "Red"][i])
                    }
                }
            } label: { Label("Color", systemImage: "paintpalette") }
            if track.kind == .audio {
                if track.channelCount == 2 {
                    Button { model.makeMono(track.id) } label: { Label("Mix Down to Mono", systemImage: "arrow.triangle.merge") }
                    Button { model.splitStereo(track.id) } label: { Label("Split Stereo Track", systemImage: "arrow.triangle.branch") }
                } else {
                    Button { model.makeStereo(track.id) } label: { Label("Make Stereo", systemImage: "rectangle.split.1x2") }
                }
            }
            Divider()
            Button { model.moveTrack(track.id, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
            Button { model.moveTrack(track.id, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
            Button { model.duplicateTrack(track.id) } label: { Label("Duplicate Track", systemImage: "plus.square.on.square") }
            Divider()
            Button(role: .destructive) { model.removeTrack(track.id) } label: { Label("Remove Track", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 18)).foregroundStyle(RIO.blush.opacity(0.8))
        }
    }

    private func toggle(_ s: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(s).font(.system(size: 12, weight: .black))
                .frame(width: 28, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? tint : Color.white.opacity(0.08)))
                .foregroundStyle(on ? .white : RIO.silver)
        }
        .buttonStyle(.plain)
    }
}

struct LabeledSlider: View {
    var symbol: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var onCommit: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(RIO.blush.opacity(0.7)).frame(width: 16)
            Slider(value: $value, in: range) { editing in if !editing { onCommit() } }
                .controlSize(.mini)
        }
    }
}

// MARK: Edit bar

struct EditBar: View {
    @ObservedObject var model: EditorModel
    @Binding var showImporter: Bool
    @Binding var showExport: Bool
    @Binding var effectToEdit: EffectSpec?
    @Binding var showSpectrum: Bool
    @Binding var showProject: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(spacing: 6) {
            OverviewBar(model: model, document: model.document).padding(.horizontal, 14).padding(.top, 6)
            if sizeClass == .compact {
                SelectionReadout(model: model).frame(maxWidth: .infinity).padding(.horizontal, 12)
            }
            HStack(spacing: 8) {
              ScrollView(.horizontal, showsIndicators: false) {
               HStack(spacing: 8) {
                Group {
                    Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(!model.canUndo)
                    Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                        .disabled(!model.canRedo)
                    divider
                    Button { model.cut() } label: { Image(systemName: "scissors") }.disabled(!model.hasRange)
                    Button { model.copy() } label: { Image(systemName: "doc.on.doc") }.disabled(!model.hasRange)
                    Button { model.paste() } label: { Image(systemName: "doc.on.clipboard") }.disabled(model.clipboard.isEmpty)
                    Button { model.deleteSelection() } label: { Image(systemName: "delete.left") }.disabled(!model.hasRange)
                    Button { model.trimToSelection() } label: { Image(systemName: "crop") }.disabled(!model.hasRange)
                    Button { model.silenceSelection() } label: { Image(systemName: "speaker.slash") }.disabled(!model.hasRange)
                    Button { model.addLabel() } label: { Image(systemName: "tag") }
                }
                divider
                menus
                divider
                Group {
                    Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                    Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                    Button { model.zoomToSelection() } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }.disabled(!model.hasRange)
                    Button { model.zoomToFit() } label: { Image(systemName: "arrow.left.and.right.square") }
                }
               }
               .padding(.vertical, 2)
              }
              if sizeClass != .compact { SelectionReadout(model: model).fixedSize() }
            }
            .buttonStyle(RIOButtonStyle())
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .background(RIO.panel)
        .overlay(alignment: .top) { Rectangle().fill(Color.black).frame(height: 1) }
    }

    private var divider: some View { Rectangle().fill(RIO.hairline).frame(width: 1, height: 26) }

    private var menus: some View {
        HStack(spacing: 8) {
            Menu {
                let groups = Dictionary(grouping: EffectCatalog.effects, by: \.group)
                ForEach(groups.keys.sorted(), id: \.self) { g in
                    Section(g) {
                        ForEach(groups[g]!) { e in
                            Button { open(e) } label: { Label(e.name, systemImage: e.symbol) }
                        }
                    }
                }
                Section("Noise profile") {
                    Button { model.captureNoiseProfile() } label: { Label("Get Noise Profile", systemImage: "waveform.badge.magnifyingglass") }
                }
            } label: { pill("Effect", "wand.and.stars") }
            Menu {
                ForEach(EffectCatalog.generators) { e in Button { open(e) } label: { Label(e.name, systemImage: e.symbol) } }
            } label: { pill("Generate", "waveform.path.badge.plus") }
            Menu {
                Button { showSpectrum = true } label: { Label("Plot Spectrum", systemImage: "chart.bar.xaxis") }
                Button { model.findBeats() } label: { Label("Find Tempo (BPM)", systemImage: "metronome") }
                Button { model.findClipping() } label: { Label("Find Clipping", systemImage: "exclamationmark.triangle") }
                Button { measure() } label: { Label("Measure Loudness", systemImage: "gauge.with.dots.needle.33percent") }
            } label: { pill("Analyze", "chart.xyaxis.line") }
            Menu {
                Toggle(isOn: $model.snapToBeats) { Label("Snap to Beat Grid", systemImage: "squareshape.split.3x3") }
                Toggle(isOn: $model.showBeatGrid) { Label("Show Beat Grid", systemImage: "grid") }
                Button { showProject = true } label: { Label("Project Settings…", systemImage: "gearshape") }
                Button { model.selectAll() } label: { Label("Select All", systemImage: "checkmark.circle") }
            } label: { pill("More", "ellipsis") }
        }
    }

    private func pill(_ t: String, _ s: String) -> some View {
        Label(t, systemImage: s)
            .font(.system(size: 14, weight: .bold))
            .padding(.horizontal, 12).frame(height: 36)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .overlay(Capsule().stroke(RIO.pink.opacity(0.35)))
            .foregroundStyle(RIO.pinkSoft)
    }

    private func open(_ e: EffectSpec) {
        if e.params.isEmpty { model.applyEffect(e, params: [:]) } else { effectToEdit = e }
    }

    private func measure() {
        let a = model.selectedAudio, rate = model.rate
        guard !a.isEmpty else { model.errorMessage = "Select a track first."; return }
        let lufs = DSP.integratedLUFS(a, rate: rate)
        let peak = DSP.dB(DSP.peak(a)), rms = DSP.dB(DSP.rms(a))
        model.infoMessage = String(format: "Peak %.2f dBFS · RMS %.2f dBFS · Loudness %@ LUFS", peak, rms,
                                   lufs.isFinite ? String(format: "%.1f", lufs) : "—")
    }
}

struct SelectionReadout: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        HStack(spacing: 10) {
            field("START", model.selStart)
            field("END", model.selEnd)
            field("LENGTH", model.selEnd - model.selStart)
        }
    }
    private func field(_ title: String, _ v: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 8, weight: .heavy)).tracking(1.2).lineLimit(1).fixedSize().foregroundStyle(RIO.blush.opacity(0.6))
            Text(TimeFormat.clock(v)).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(RIO.silver)
                .lineLimit(1).fixedSize()
        }
    }
}
