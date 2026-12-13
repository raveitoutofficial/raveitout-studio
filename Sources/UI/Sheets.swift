import SwiftUI
import UniformTypeIdentifiers

struct SheetHeader: View {
    var title: String
    var subtitle: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 26, weight: .black).italic())
                .foregroundStyle(RIO.logoGradient)
            if !subtitle.isEmpty { Text(subtitle).font(.callout).foregroundStyle(RIO.blush.opacity(0.8)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Effect

struct EffectSheet: View {
    @ObservedObject var model: EditorModel
    var spec: EffectSpec
    @State private var values: [String: Double] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SheetHeader(title: spec.name, subtitle: spec.summary)
                    ForEach(spec.params) { p in ParamRow(param: p, value: binding(p)) }
                    if spec.id == "noisereduce" {
                        Label(model.noiseProfile == nil ? "No noise profile yet — select noise and use Effect › Get Noise Profile."
                              : "Noise profile ready.", systemImage: model.noiseProfile == nil ? "exclamationmark.circle" : "checkmark.circle.fill")
                            .font(.callout).foregroundStyle(model.noiseProfile == nil ? .orange : .green)
                    }
                }
                .padding(24)
            }
            .background(RIO.ink)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.engine.stop(); dismiss() } }
                ToolbarItem(placement: .secondaryAction) {
                    Button { model.previewEffect(spec, params: values) } label: { Label("Preview", systemImage: "play.circle") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { model.engine.stop(); model.applyEffect(spec, params: values); dismiss() }.bold()
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(RIO.pink)
        .presentationDetents([.medium, .large])
        .onAppear { values = UserDefaults.standard.dictionary(forKey: "fx.\(spec.id)") as? [String: Double] ?? spec.defaults() }
        .onChange(of: values) { _, v in UserDefaults.standard.set(v, forKey: "fx.\(spec.id)") }
    }

    private func binding(_ p: EffectParam) -> Binding<Double> {
        Binding(get: { values[p.id] ?? p.defaultValue }, set: { values[p.id] = $0 })
    }
}

struct ParamRow: View {
    var param: EffectParam
    @Binding var value: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let choices = param.choices {
                Picker(param.name, selection: Binding(get: { Int(value) }, set: { value = Double($0) })) {
                    ForEach(choices.indices, id: \.self) { Text(choices[$0]).tag($0) }
                }
                .pickerStyle(.menu)
            } else if param.isToggle {
                Toggle(param.name, isOn: Binding(get: { value > 0.5 }, set: { value = $0 ? 1 : 0 }))
            } else {
                HStack {
                    Text(param.name).font(.headline)
                    Spacer()
                    TextField("", value: $value, format: .number.precision(.fractionLength(0...3)))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                        .frame(width: 100)
                        .font(.body.monospacedDigit())
                    Text(param.unit).foregroundStyle(RIO.blush.opacity(0.7)).frame(width: 40, alignment: .leading)
                }
                Slider(value: Binding(get: { min(max(value, param.range.lowerBound), param.range.upperBound) }, set: { value = $0 }),
                       in: param.range)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(RIO.panel))
    }
}

// MARK: Export

struct ExportedAudio: FileDocument {
    static var readableContentTypes: [UTType] { [.audio] }
    var url: URL
    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try FileWrapper(url: url) }
}

struct ExportSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("export.format") private var formatRaw = ExportFormat.ogg.rawValue
    @AppStorage("export.rate") private var rateChoice = 0.0
    @AppStorage("export.mono") private var mono = false
    @AppStorage("export.oggq") private var oggQuality = 0.6
    @AppStorage("export.mp3") private var mp3Bitrate = 320
    @State private var range = 0          // 0 whole project, 1 selection
    @State private var selectedOnly = false
    @State private var fileName = ""
    @State private var artist = ""
    @State private var exported: ExportedAudio?
    @State private var showSaver = false
    @State private var shareURL: URL?
    @State private var working = false
    @State private var exportLabels = false

    var format: ExportFormat { ExportFormat(rawValue: formatRaw) ?? .ogg }

    var body: some View {
        NavigationStack {
            Form {
                Section { SheetHeader(title: "Export Audio", subtitle: "Save to iCloud Drive, Dropbox, Google Drive or anywhere in Files.") }
                    .listRowBackground(Color.clear)
                Section("File") {
                    TextField("File name", text: $fileName)
                    TextField("Artist (tag)", text: $artist)
                    Picker("Format", selection: $formatRaw) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    if format == .ogg {
                        VStack(alignment: .leading) {
                            Text("Quality \(Int((oggQuality * 10).rounded()))  (~\(oggKbps) kbps)")
                            Slider(value: $oggQuality, in: 0...1, step: 0.1)
                        }
                    }
                    if format == .mp3 {
                        Picker("Bitrate", selection: $mp3Bitrate) {
                            Text("VBR (high quality)").tag(0)
                            ForEach([128, 160, 192, 256, 320], id: \.self) { Text("\($0) kbps CBR").tag($0) }
                        }
                    }
                    Picker("Sample rate", selection: $rateChoice) {
                        Text("Project (\(Int(model.rate)) Hz)").tag(0.0)
                        ForEach([22050.0, 32000, 44100, 48000, 88200, 96000], id: \.self) { Text("\(Int($0)) Hz").tag($0) }
                    }
                    Toggle("Mix down to mono", isOn: $mono)
                }
                Section("What to export") {
                    Picker("Range", selection: $range) {
                        Text("Entire project").tag(0)
                        Text("Selection").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!model.hasRange)
                    Toggle("Selected tracks only", isOn: $selectedOnly)
                    Toggle("Also export labels (.txt)", isOn: $exportLabels)
                }
                Section {
                    Button {
                        Task { await run(share: false) }
                    } label: { Label("Save to Files…", systemImage: "folder") }
                    Button {
                        Task { await run(share: true) }
                    } label: { Label("Share…", systemImage: "square.and.arrow.up") }
                }
                .disabled(working)
            }
            .scrollContentBackground(.hidden)
            .background(RIO.ink)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .overlay { if working { BusyOverlay(text: "Encoding \(format.title)…") } }
        }
        .preferredColorScheme(.dark)
        .tint(RIO.pink)
        .onAppear {
            fileName = model.document.title.isEmpty ? "Untitled" : model.document.title
            if model.hasRange { range = 1 }
        }
        .fileExporter(isPresented: $showSaver, document: exported, contentType: .audio,
                      defaultFilename: "\(fileName).\(format.fileExtension)") { r in
            if case .failure(let e) = r { model.errorMessage = e.localizedDescription } else { dismiss() }
        }
        .sheet(item: Binding(get: { shareURL.map { ShareItem(url: $0) } }, set: { shareURL = $0?.url })) { item in
            ShareSheet(items: [item.url] + labelURL)
        }
    }

    private var oggKbps: Int { [64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 500][Int((oggQuality * 10).rounded())] }

    private var labelURL: [URL] {
        guard exportLabels else { return [] }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(fileName) labels.txt")
        try? model.labelsText().write(to: u, atomically: true, encoding: .utf8)
        return [u]
    }

    private func run(share: Bool) async {
        working = true
        let r: ClosedRange<Double>? = range == 1 && model.hasRange ? model.selStart...model.selEnd : nil
        let audio = model.mixdown(range: r, selectedOnly: selectedOnly)
        var opts = ExportOptions(format: format)
        opts.sampleRate = rateChoice > 0 ? rateChoice : nil
        opts.mono = mono
        opts.oggQuality = Float(oggQuality)
        opts.mp3Bitrate = mp3Bitrate
        opts.title = fileName
        opts.artist = artist
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(fileName).\(format.fileExtension)")
        let rate = model.rate
        do {
            try await Task.detached(priority: .userInitiated) {
                try AudioIO.encode(audio, rate: rate, to: url, options: opts)
            }.value
            working = false
            if share { shareURL = url } else { exported = ExportedAudio(url: url); showSaver = true }
        } catch {
            working = false
            model.errorMessage = error.localizedDescription
        }
    }
}

struct ShareItem: Identifiable { var url: URL; var id: URL { url } }

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: Spectrum

struct SpectrumSheet: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var spectrum: [Float] = []
    @State private var size = 4096
    @State private var logScale = true
    @State private var touch: CGPoint?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Frequency Analysis", subtitle: model.hasRange ? "Selection" : "Whole selected track")
                HStack {
                    Picker("Size", selection: $size) { ForEach([1024, 2048, 4096, 8192, 16384], id: \.self) { Text("\($0)").tag($0) } }
                        .pickerStyle(.segmented).frame(maxWidth: 400)
                    Toggle("Log frequency", isOn: $logScale).fixedSize()
                }
                GeometryReader { g in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 14).fill(RIO.panel)
                        Path { p in
                            guard spectrum.count > 2 else { return }
                            let w = g.size.width, h = g.size.height
                            let nyq = model.rate / 2
                            p.move(to: CGPoint(x: 0, y: h))
                            for (i, db) in spectrum.enumerated() where i > 0 {
                                let f = Double(i) / Double(spectrum.count) * nyq
                                let x = xFor(f, w: w, nyq: nyq)
                                let y = h * CGFloat(min(1, max(0, -Double(db) / 120)))
                                p.addLine(to: CGPoint(x: x, y: y))
                            }
                            p.addLine(to: CGPoint(x: w, y: h))
                        }
                        .fill(LinearGradient(colors: [RIO.pink.opacity(0.85), RIO.violet.opacity(0.4)], startPoint: .top, endPoint: .bottom))
                        if let t = touch {
                            let nyq = model.rate / 2
                            let f = freqFor(t.x, w: g.size.width, nyq: nyq)
                            let idx = min(spectrum.count - 1, max(0, Int(f / nyq * Double(spectrum.count))))
                            Rectangle().fill(Color.white).frame(width: 1).offset(x: t.x)
                            Text(String(format: "%.0f Hz · %.1f dB · %@", f, spectrum.isEmpty ? 0 : spectrum[idx], noteName(f)))
                                .font(.caption.monospacedDigit().bold()).padding(6)
                                .background(Capsule().fill(RIO.crimson)).offset(x: min(t.x + 6, g.size.width - 220), y: 8)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { touch = $0.location })
                }
            }
            .padding(24)
            .background(RIO.ink)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .tint(RIO.pink)
        .task(id: size) { compute() }
    }

    private func xFor(_ f: Double, w: CGFloat, nyq: Double) -> CGFloat {
        logScale ? w * CGFloat(log10(max(f, 20) / 20) / log10(nyq / 20)) : w * CGFloat(f / nyq)
    }
    private func freqFor(_ x: CGFloat, w: CGFloat, nyq: Double) -> Double {
        logScale ? 20 * pow(nyq / 20, Double(x / w)) : Double(x / w) * nyq
    }
    private func noteName(_ f: Double) -> String {
        guard f > 16 else { return "" }
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let n = Int((12 * log2(f / 440)).rounded()) + 57
        return "\(names[(n % 12 + 12) % 12])\(n / 12)"
    }
    private func compute() {
        let a = model.selectedAudio
        guard let first = a.first else { return }
        var mono = first
        if a.count > 1 { for i in mono.indices { mono[i] = (a[0][i] + a[1][i]) / 2 } }
        spectrum = DSP.spectrum(mono, fftSize: size)
    }
}

// MARK: Project

struct ProjectSheet: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var document: StudioDocument
    @Environment(\.dismiss) private var dismiss
    @State private var newRate: Double = 44100

    var body: some View {
        NavigationStack {
            Form {
                Section { SheetHeader(title: "Project") }.listRowBackground(Color.clear)
                Section("Song") {
                    TextField("Title", text: $document.title)
                    HStack {
                        Text("Tempo")
                        Spacer()
                        TextField("BPM", value: $document.bpm, format: .number.precision(.fractionLength(0...3)))
                            .multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(width: 120)
                        Text("BPM").foregroundStyle(.secondary)
                    }
                }
                Section("Sample rate") {
                    Picker("Project rate", selection: $newRate) {
                        ForEach([22050.0, 32000, 44100, 48000, 88200, 96000], id: \.self) { Text("\(Int($0)) Hz").tag($0) }
                    }
                    Button("Resample all tracks to \(Int(newRate)) Hz") { model.resampleProject(to: newRate) }
                        .disabled(newRate == document.sampleRate)
                }
                Section("Silence") {
                    Button("Insert 1 s of silence at cursor") { model.insertSilenceAtCursor(seconds: 1) }
                }
                Section("Syncing") {
                    Text("Projects are saved as .riostudio packages wherever you keep them in Files — iCloud Drive, Dropbox, Google Drive, OneDrive or On My iPad — and sync through those apps. No account needed.")
                        .font(.callout).foregroundStyle(RIO.blush.opacity(0.85))
                }
            }
            .scrollContentBackground(.hidden)
            .background(RIO.ink)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .tint(RIO.pink)
        .onAppear { newRate = document.sampleRate }
    }
}
