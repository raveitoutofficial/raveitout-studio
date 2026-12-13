import SwiftUI
import UIKit

/// Time ruler. Tap to start playback there (Audacity's Quick-Play); drag with a finger or Pencil to scrub.
struct RulerView: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    func makeUIView(context: Context) -> RulerUIView { RulerUIView(model: model) }
    func updateUIView(_ v: RulerUIView, context: Context) { v.setNeedsDisplay() }
}

final class RulerUIView: UIView {
    unowned let model: EditorModel
    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = RIO.UI.panel
        contentMode = .redraw
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        let t = model.time(for: g.location(in: self).x)
        model.setCursor(t)
        model.play(from: t)
    }

    @objc private func pan(_ g: UIPanGestureRecognizer) {
        let t = model.time(for: g.location(in: self).x)
        switch g.state {
        case .began: model.stop(); model.syncEngine(); model.engine.beginScrub(at: t)
        case .changed: model.engine.scrub(to: t)
        default: model.engine.endScrub(); model.setCursor(t)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let pps = model.pxPerSec
        // Pick a tick step that leaves ~90 px between labels.
        let steps: [Double] = [0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let step = steps.first { $0 * pps >= 90 } ?? 3600
        let minor = step / 5
        let t0 = floor(model.scrollX / minor) * minor
        let t1 = model.scrollX + Double(bounds.width) / pps
        let font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        var t = t0
        while t <= t1 {
            let x = model.x(for: t)
            let major = abs((t / step).rounded() * step - t) < minor * 0.01
            ctx.setFillColor(UIColor.white.withAlphaComponent(major ? 0.5 : 0.18).cgColor)
            ctx.fill(CGRect(x: x, y: bounds.height - (major ? 12 : 6), width: 1, height: major ? 12 : 6))
            if major {
                let t = (t / step).rounded() * step
                let s = step < 1 ? String(format: step < 0.01 ? "%.3f" : (step < 0.1 ? "%.2f" : "%.1f"), t) : TimeFormat.clock(t, showMillis: false)
                NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: RIO.UI.blush]).draw(at: CGPoint(x: x + 3, y: 3))
            }
            t += minor
        }
        // Selection band.
        if model.hasRange {
            let x0 = model.x(for: model.selStart), x1 = model.x(for: model.selEnd)
            ctx.setFillColor(RIO.UI.pink.withAlphaComponent(0.35).cgColor)
            ctx.fill(CGRect(x: x0, y: bounds.height - 4, width: x1 - x0, height: 4))
        }
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }
}

/// Bottom overview: the whole project in miniature; drag to jump the viewport.
struct OverviewBar: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var document: StudioDocument
    var body: some View {
        GeometryReader { geo in
            let dur = max(model.projectDuration, 1)
            let w = geo.size.width
            let visible = Double(model.viewWidth) / model.pxPerSec
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.05))
                RoundedRectangle(cornerRadius: 4)
                    .fill(RIO.barGradient.opacity(0.55))
                    .frame(width: max(14, min(w, CGFloat(visible / dur) * w)))
                    .offset(x: CGFloat(model.scrollX / dur) * w)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                model.scrollX = max(0, Double(v.location.x / w) * dur - visible / 2)
            })
        }
        .frame(height: 8)
    }
}
