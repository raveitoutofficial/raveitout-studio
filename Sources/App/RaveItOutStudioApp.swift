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

        // No system title or buttons: our own hero (logo + New Project) is drawn over the title area,
        // which on iPad also covers the system's plain title card.
        DocumentGroupLaunchScene(Text("")) {
            // The real, tappable button. Our hero draws the styled version exactly on top of it
            // (the overlay doesn't take touches, so taps fall through to this one).
            NewDocumentButton("New Project")
        } background: {
            LaunchBackdrop()
        } overlayAccessoryView: { geo in
            ZStack {
                // iPhone: repaint the backdrop over the title area so only our styled button shows.
                if UIDevice.current.userInterfaceIdiom != .pad {
                    let patch = geo.titleViewFrame
                    LaunchBackdrop(fillsSafeArea: false)
                        .frame(width: geo.frame.width, height: geo.frame.height)
                        .mask(alignment: .topLeading) {
                            Rectangle().frame(width: patch.width, height: patch.height * 0.8)
                                .offset(x: patch.minX - geo.frame.minX, y: patch.minY - geo.frame.minY)
                        }
                        .position(x: geo.frame.midX, y: geo.frame.midY)
                        .allowsHitTesting(false)
                }
                #if DEBUG
                if ProcessInfo.processInfo.environment["RIO_GEO"] == nil { LaunchHero(frame: geo.titleViewFrame) }
                else {
                    Rectangle().stroke(.yellow, lineWidth: 2)
                        .frame(width: geo.titleViewFrame.width, height: geo.titleViewFrame.height)
                        .position(x: geo.titleViewFrame.midX, y: geo.titleViewFrame.midY)
                        .allowsHitTesting(false)
                }
                #else
                LaunchHero(frame: geo.titleViewFrame)
                #endif
            }
        }
    }
}

/// Logo + styled New Project button drawn over the system's title area. It takes no touches:
/// the styled button sits exactly over the system's own New Project button, which receives the tap.
struct LaunchHero: View {
    var frame: CGRect
    @State private var appeared = false

    var body: some View {
        let isCard = UIDevice.current.userInterfaceIdiom == .pad
        // Measured on iOS 27: the system places its button 47% down the title area on iPad, 36% on iPhone.
        let buttonY = frame.minY + frame.height * (isCard ? 0.47 : 0.364)
        let buttonW: CGFloat = isCard ? 280 : frame.width - 40
        let logoW = min(frame.width * (isCard ? 0.74 : 0.78), 520)
        let logoH = logoW * 538 / 1213
        let logoY = buttonY - 25 - (isCard ? 34 : 20) - logoH / 2
        ZStack {
            if isCard {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x241332), RIO.panel], startPoint: .top, endPoint: .bottom))
                    .overlay(
                        RadialGradient(colors: [RIO.violet.opacity(0.45), .clear], center: .top, startRadius: 0, endRadius: frame.width * 0.7)
                            .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                    )
                    .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [RIO.pink.opacity(0.75), RIO.violet.opacity(0.15)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
                    .shadow(color: RIO.pink.opacity(0.3), radius: 40)
                    // Slightly larger than the title frame so the system card never peeks out.
                    .frame(width: frame.width + 8, height: frame.height + 40)
                    .position(x: frame.midX, y: frame.midY - 16)
            }
            Image("RIOStudioLogo")
                .resizable()
                .scaledToFit()
                .frame(width: logoW, height: logoH)
                .shadow(color: RIO.pink.opacity(0.5), radius: 26)
                .scaleEffect(appeared ? 1 : 0.94)
                .opacity(appeared ? 1 : 0)
                .position(x: frame.midX, y: logoY)
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 17, weight: .heavy))
                Text("New Project")
            }
            .font(.system(size: 19, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: buttonW, height: 52)
            .background(Capsule().fill(LinearGradient(colors: [RIO.pink, RIO.violet], startPoint: .leading, endPoint: .trailing)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .shadow(color: RIO.pink.opacity(0.6), radius: 16, y: 4)
            .opacity(appeared ? 1 : 0)
            .position(x: frame.midX, y: buttonY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { withAnimation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.05)) { appeared = true } }
    }
}

struct HeroButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").font(.system(size: 17, weight: .heavy))
            configuration.label
        }
        .font(.system(size: 19, weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, 34).frame(height: 54)
        .background(Capsule().fill(LinearGradient(colors: [RIO.pink, RIO.violet], startPoint: .leading, endPoint: .trailing)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
        .shadow(color: RIO.pink.opacity(configuration.isPressed ? 0.3 : 0.6), radius: 16, y: 4)
        .scaleEffect(configuration.isPressed ? 0.96 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Dark Season 2 backdrop: ink, violet and pink glows, and a neon floor grid.
struct LaunchBackdrop: View {
    var fillsSafeArea = true
    var body: some View {
        ZStack {
            RIO.ink
            RadialGradient(colors: [RIO.violet.opacity(0.55), .clear], center: .init(x: 0.5, y: 0.12), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [RIO.pink.opacity(0.45), .clear], center: .init(x: 0.5, y: 1.05), startRadius: 0, endRadius: 620)
            Canvas { ctx, size in
                let horizon = size.height * 0.62
                var lines = Path()
                for i in -14...14 {
                    let x = size.width / 2 + CGFloat(i) * size.width * 0.035
                    lines.move(to: CGPoint(x: x, y: horizon))
                    lines.addLine(to: CGPoint(x: size.width / 2 + CGFloat(i) * size.width * 0.32, y: size.height))
                }
                var y = horizon, step: CGFloat = 6
                while y < size.height {
                    lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: size.width, y: y))
                    step *= 1.32; y += step
                }
                ctx.stroke(lines, with: .linearGradient(Gradient(colors: [RIO.violet.opacity(0), RIO.pink.opacity(0.45)]),
                                                         startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: size.height)),
                           lineWidth: 1)
            }
        }
        .ignoresSafeArea(edges: fillsSafeArea ? .all : [])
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
