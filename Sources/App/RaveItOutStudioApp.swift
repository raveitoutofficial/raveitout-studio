import SwiftUI

@main
struct RaveItOutStudioApp: App {
    init() {
        UINavigationBar.appearance().tintColor = RIO.UI.pink
    }

    var body: some Scene {
        DocumentGroup(newDocument: { StudioDocument() }) { file in
            EditorView(document: file.document)
        }
        .commands { StudioCommands() }

        DocumentGroupLaunchScene("Studio") {
            NewDocumentButton("New Project")
        } background: {
            ZStack {
                LinearGradient(colors: [Color.white, Color(hex: 0xFBE3EF), Color(hex: 0xF3C9DE)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [RIO.pink.opacity(0.35), .clear], center: .bottom, startRadius: 10, endRadius: 700)
            }
            .ignoresSafeArea()
        } overlayAccessoryView: { geo in
            GeometryReader { screen in
                // Never wider than the screen: 620 pt on iPad, ~92% of the width on iPhone.
                let compact = screen.size.width < 600
                let w = compact ? screen.size.width * 0.78 : 620
                // The banner image is 4:3 with the logo in its middle band (~12% above centre to ~25% below).
                Image("Season2Banner")
                    .resizable()
                    .scaledToFit()
                    .frame(width: w)
                    .position(x: screen.size.width / 2,
                              y: compact ? geo.titleViewFrame.minY - 4 : geo.titleViewFrame.minY + 10)
            }
                .allowsHitTesting(false)
        }
    }
}

struct EditorKey: FocusedValueKey { typealias Value = EditorModel }
extension FocusedValues {
    var editor: EditorModel? {
        get { self[EditorKey.self] }
        set { self[EditorKey.self] = newValue }
    }
}

/// Keyboard shortcuts (Magic Keyboard / any hardware keyboard), close to Audacity's defaults.
struct StudioCommands: Commands {
    @FocusedValue(\.editor) var editor

    var body: some Commands {
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { editor?.cut() }.keyboardShortcut("x")
            Button("Copy") { editor?.copy() }.keyboardShortcut("c")
            Button("Paste") { editor?.paste() }.keyboardShortcut("v")
            Button("Delete") { editor?.deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
            Button("Select All") { editor?.selectAll() }.keyboardShortcut("a")
            Button("Select None") { editor?.selectNone() }.keyboardShortcut("a", modifiers: [.command, .shift])
        }
        CommandMenu("Transport") {
            Button("Play / Stop") { editor?.togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("Record") { editor?.record() }.keyboardShortcut("r", modifiers: [])
            Button("Skip to Start") { editor?.skipToStart() }.keyboardShortcut("j", modifiers: [])
            Button("Skip to End") { editor?.skipToEnd() }.keyboardShortcut("k", modifiers: [])
        }
        CommandMenu("Edit Audio") {
            Button("Trim Audio") { editor?.trimToSelection() }.keyboardShortcut("t")
            Button("Silence Audio") { editor?.silenceSelection() }.keyboardShortcut("l")
            Button("Duplicate") { editor?.duplicate() }.keyboardShortcut("d")
            Button("Split New") { editor?.splitNew() }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("Add Label") { editor?.addLabel() }.keyboardShortcut("b")
        }
        CommandMenu("View") {
            Button("Zoom In") { editor?.zoomIn() }.keyboardShortcut("1")
            Button("Zoom Out") { editor?.zoomOut() }.keyboardShortcut("3")
            Button("Zoom to Selection") { editor?.zoomToSelection() }.keyboardShortcut("e")
            Button("Fit to Width") { editor?.zoomToFit() }.keyboardShortcut("f")
        }
    }
}
