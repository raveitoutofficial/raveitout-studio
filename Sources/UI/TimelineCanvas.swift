import Combine
import SwiftUI
import UIKit

/// Min/max/RMS summaries per channel so drawing stays fast at any zoom.
final class PeakCache {
    struct Level { var block: Int; var mins: [Float]; var maxs: [Float]; var rms: [Float] }
    private var store: [UUID: (rev: Int, levels: [[Level]])] = [:]

    func levels(for t: Track) -> [[Level]] {
        if let e = store[t.id], e.rev == t.revision { return e.levels }
        let lv = t.channels.map { ch -> [Level] in
            var out: [Level] = []
            var prev: Level?
            for block in [64, 1024, 16384] {
                if let p = prev {
                    // Build from the finer level.
                    let k = block / p.block
                    let n = (p.mins.count + k - 1) / k
                    var mi = [Float](repeating: 0, count: n), ma = mi, rm = mi
                    for i in 0..<n {
                        let a = i * k, b = min(p.mins.count, a + k)
                        var lo: Float = 1, hi: Float = -1, sq: Float = 0
                        for j in a..<b { lo = min(lo, p.mins[j]); hi = max(hi, p.maxs[j]); sq += p.rms[j] * p.rms[j] }
                        mi[i] = lo; ma[i] = hi; rm[i] = sqrt(sq / Float(max(1, b - a)))
                    }
                    prev = Level(block: block, mins: mi, maxs: ma, rms: rm)
                } else {
                    let n = (ch.count + block - 1) / block
                    var mi = [Float](repeating: 0, count: n), ma = mi, rm = mi
                    ch.withUnsafeBufferPointer { p in
                        for i in 0..<n {
                            let a = i * block, b = min(ch.count, a + block)
                            var lo: Float = 1, hi: Float = -1, sq: Float = 0
                            for j in a..<b { let v = p[j]; lo = min(lo, v); hi = max(hi, v); sq += v * v }
                            mi[i] = lo; ma[i] = hi; rm[i] = sqrt(sq / Float(max(1, b - a)))
                        }
                    }
                    prev = Level(block: block, mins: mi, maxs: ma, rms: rm)
                }
                out.append(prev!)
            }
            return out
        }
        store[t.id] = (t.revision, lv)
        return lv
    }

    func prune(keeping ids: Set<UUID>) { store = store.filter { ids.contains($0.key) } }
}

struct TimelineCanvas: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    @ObservedObject var document: StudioDocument

    func makeUIView(context: Context) -> TimelineCanvasView {
        let v = TimelineCanvasView(model: model)
        return v
    }

    func updateUIView(_ v: TimelineCanvasView, context: Context) {
        v.setNeedsDisplay()
    }
}

final class TimelineCanvasView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate, UIScrollViewDelegate, UIEditMenuInteractionDelegate {
    unowned let model: EditorModel
    private let cache = PeakCache()
    private let playhead = CAShapeLayer()
    private let hoverLine = CAShapeLayer()
    private let hoverLabel = CATextLayer()
    private let scrubGlow = CAShapeLayer()
    private var bag: Set<AnyCancellable> = []
    private var pencilForce: CGFloat = 1
    /// Transparent scroll view on top: gives native momentum, bounce, indicators, trackpad scrolling.
    let scroller = UIScrollView()
    private var syncingScroll = false
    private var editMenu: UIEditMenuInteraction!

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        backgroundColor = RIO.UI.ink
        isOpaque = true
        contentMode = .redraw
        isMultipleTouchEnabled = true

        for l in [playhead, hoverLine, scrubGlow] { layer.addSublayer(l) }
        playhead.strokeColor = UIColor.white.cgColor
        playhead.lineWidth = 1.5
        playhead.shadowColor = RIO.UI.pink.cgColor
        playhead.shadowRadius = 6; playhead.shadowOpacity = 1; playhead.shadowOffset = .zero
        hoverLine.strokeColor = RIO.UI.blush.withAlphaComponent(0.7).cgColor
        hoverLine.lineWidth = 1
        hoverLine.lineDashPattern = [4, 3]
        hoverLine.isHidden = true
        scrubGlow.fillColor = RIO.UI.pink.withAlphaComponent(0.9).cgColor
        scrubGlow.shadowColor = RIO.UI.pink.cgColor
        scrubGlow.shadowRadius = 12; scrubGlow.shadowOpacity = 1; scrubGlow.shadowOffset = .zero
        scrubGlow.isHidden = true
        hoverLabel.fontSize = 12
        hoverLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        hoverLabel.foregroundColor = UIColor.white.cgColor
        hoverLabel.backgroundColor = RIO.UI.crimson.withAlphaComponent(0.9).cgColor
        hoverLabel.cornerRadius = 5
        hoverLabel.alignmentMode = .center
        hoverLabel.contentsScale = UIScreen.main.scale
        hoverLabel.isHidden = true
        layer.addSublayer(hoverLabel)

        scroller.backgroundColor = .clear
        scroller.delegate = self
        scroller.alwaysBounceVertical = true
        scroller.alwaysBounceHorizontal = true
        scroller.indicatorStyle = .white
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.decelerationRate = .normal
        scroller.delaysContentTouches = false
        // Fingers and trackpads scroll; the Pencil never does — it scrubs, selects or draws.
        scroller.panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber,
                                                          UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        addSubview(scroller)

        setupGestures()
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
        editMenu = UIEditMenuInteraction(delegate: self)
        scroller.addInteraction(editMenu)

        model.$flingY.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] v in
            guard let self else { return }
            let maxY = max(0, self.scroller.contentSize.height - self.scroller.bounds.height)
            let target = min(maxY, max(0, self.scroller.contentOffset.y - v))
            self.scroller.setContentOffset(CGPoint(x: self.scroller.contentOffset.x, y: target), animated: true)
            self.model.flingY = nil
        }.store(in: &bag)
        model.clock.$position.receive(on: RunLoop.main).sink { [weak self] _ in self?.updatePlayhead() }.store(in: &bag)
        model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.setNeedsDisplay(); self?.updatePlayhead(); self?.syncScrollView() }
        }.store(in: &bag)
        model.document.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.setNeedsDisplay(); self?.syncScrollView() }
        }.store(in: &bag)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroller.frame = bounds
        syncScrollView()
        if model.viewWidth != bounds.width { model.viewWidth = bounds.width }
        setNeedsDisplay()
        updatePlayhead()
    }

    // MARK: Layout

    struct Lane { var index: Int; var track: Track; var y: CGFloat; var h: CGFloat }

    var lanes: [Lane] {
        var y = -model.scrollY
        return model.document.tracks.enumerated().map { i, t in
            defer { y += t.height }
            return Lane(index: i, track: t, y: y, h: t.height)
        }
    }

    var contentHeight: CGFloat { model.document.tracks.reduce(0) { $0 + $1.height } }

    func lane(at y: CGFloat) -> Lane? {
        let ls = lanes
        if let l = ls.first(where: { y >= $0.y && y < $0.y + $0.h }) { return l }
        if let last = ls.last, y >= last.y + last.h { return last }
        return ls.first
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        cache.prune(keeping: Set(model.document.tracks.map(\.id)))
        let rate = model.rate
        drawBeatGrid(ctx, height: bounds.height)
        for lane in lanes where lane.y + lane.h > 0 && lane.y < bounds.height {
            let r = CGRect(x: 0, y: lane.y, width: bounds.width, height: lane.h)
            let selected = model.selectedTracks.contains(lane.track.id)
            ctx.setFillColor((selected ? RIO.UI.laneSelected : RIO.UI.lane).cgColor)
            ctx.fill(r.insetBy(dx: 0, dy: 1))
            if lane.track.kind == .label {
                drawLabels(ctx, lane: lane)
            } else {
                drawWave(ctx, lane: lane, rate: rate)
            }
            // Selection overlay (only on selected tracks, like Audacity).
            if selected && model.hasRange {
                let x0 = model.x(for: model.selStart), x1 = model.x(for: model.selEnd)
                let sr = CGRect(x: x0, y: lane.y + 1, width: x1 - x0, height: lane.h - 2)
                ctx.setFillColor(UIColor.white.withAlphaComponent(0.16).cgColor)
                ctx.fill(sr)
                ctx.setFillColor(RIO.UI.pink.withAlphaComponent(0.08).cgColor)
                ctx.fill(sr)
            }
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(CGRect(x: 0, y: lane.y + lane.h - 1, width: bounds.width, height: 1))
        }
        // Edit cursor.
        if !model.hasRange {
            let x = model.x(for: model.selStart)
            ctx.setStrokeColor(RIO.UI.pink.cgColor)
            ctx.setLineWidth(1.5)
            for lane in lanes where model.selectedTracks.contains(lane.track.id) {
                ctx.move(to: CGPoint(x: x, y: lane.y)); ctx.addLine(to: CGPoint(x: x, y: lane.y + lane.h))
            }
            ctx.strokePath()
        }
        drawSelectionHandles(ctx)
        if model.document.tracks.isEmpty { drawEmptyState(ctx) }
    }

    /// Text-selection-style grab handles on the selection edges.
    private func drawSelectionHandles(_ ctx: CGContext) {
        guard model.hasRange else { return }
        let sel = lanes.filter { model.selectedTracks.contains($0.track.id) }
        guard let top = sel.first, let bottom = sel.last else { return }
        let x0 = model.x(for: model.selStart), x1 = model.x(for: model.selEnd)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 6, color: RIO.UI.pink.withAlphaComponent(0.8).cgColor)
        ctx.setFillColor(RIO.UI.pink.cgColor)
        ctx.fill(CGRect(x: x0 - 1, y: top.y, width: 2, height: bottom.y + bottom.h - top.y))
        ctx.fill(CGRect(x: x1 - 1, y: top.y, width: 2, height: bottom.y + bottom.h - top.y))
        ctx.fillEllipse(in: CGRect(x: x0 - 7, y: top.y + 1, width: 14, height: 14))
        ctx.fillEllipse(in: CGRect(x: x1 - 7, y: bottom.y + bottom.h - 15, width: 14, height: 14))
        ctx.restoreGState()
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: x0 - 3, y: top.y + 5, width: 6, height: 6))
        ctx.fillEllipse(in: CGRect(x: x1 - 3, y: bottom.y + bottom.h - 11, width: 6, height: 6))
    }

    private func drawEmptyState(_ ctx: CGContext) {
        let p = NSMutableParagraphStyle(); p.alignment = .center
        let title = NSAttributedString(string: "Drop in a song to get started", attributes: [
            .font: UIFont.systemFont(ofSize: 26, weight: .heavy).italic(),
            .foregroundColor: RIO.UI.pink, .paragraphStyle: p])
        let sub = NSAttributedString(string: "Tap Import, drag audio from Files, or press record.\nPencil scrubs · fingers select · pinch to zoom",
                                     attributes: [.font: UIFont.systemFont(ofSize: 15, weight: .medium),
                                                  .foregroundColor: RIO.UI.blush.withAlphaComponent(0.8), .paragraphStyle: p])
        let mid = bounds.midY
        title.draw(in: CGRect(x: 0, y: mid - 50, width: bounds.width, height: 34))
        sub.draw(in: CGRect(x: 0, y: mid - 8, width: bounds.width, height: 60))
    }

    private func drawBeatGrid(_ ctx: CGContext, height: CGFloat) {
        guard model.showBeatGrid, model.document.bpm > 0 else { return }
        let spb = 60 / model.document.bpm
        let px = spb * model.pxPerSec
        guard px > 6 else { return }
        let first = Int(floor(model.scrollX / spb))
        let last = Int(ceil((model.scrollX + Double(bounds.width) / model.pxPerSec) / spb))
        for b in first...max(first, last) {
            let x = model.x(for: Double(b) * spb)
            let bar = b % 4 == 0
            ctx.setFillColor(UIColor.white.withAlphaComponent(bar ? 0.06 : 0.025).cgColor)
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
    }

    private func drawWave(_ ctx: CGContext, lane: Lane, rate: Double) {
        let t = lane.track
        guard t.channelCount > 0, t.frameCount > 0 else { return }
        let color = RIO.trackColors[t.colorIndex % RIO.trackColors.count]
        let nch = t.channelCount
        let chH = (lane.h - 4) / CGFloat(nch)
        let spp = rate / model.pxPerSec                 // samples per pixel
        let levels = cache.levels(for: t)
        let gain = powf(10, t.gainDB / 20)
        let x0 = max(0, model.x(for: t.offset)), x1 = min(bounds.width, model.x(for: t.end(rate: rate)))
        guard x1 > x0 else { return }

        // Clip region background tint so clip boundaries are visible.
        ctx.setFillColor(color.withAlphaComponent(0.07).cgColor)
        ctx.fill(CGRect(x: x0, y: lane.y + 2, width: x1 - x0, height: lane.h - 4))

        for c in 0..<nch {
            let top = lane.y + 2 + CGFloat(c) * chH
            let mid = top + chH / 2
            let half = chH / 2 - 2
            ctx.setFillColor(UIColor.white.withAlphaComponent(0.08).cgColor)
            ctx.fill(CGRect(x: x0, y: mid, width: x1 - x0, height: 0.5))

            if spp < 1.5 {
                // Zoomed in: draw the actual samples (and dots when very close — Draw tool territory).
                let ch = t.channels[c]
                let a = max(0, t.frame(at: model.time(for: x0), rate: rate) - 1)
                let b = min(ch.count - 1, t.frame(at: model.time(for: x1), rate: rate) + 1)
                guard b > a else { continue }
                let path = CGMutablePath()
                for f in a...b {
                    let x = model.x(for: t.offset + Double(f) / rate)
                    let y = mid - CGFloat(ch[f] * gain) * half
                    f == a ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
                }
                ctx.addPath(path); ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(1.5); ctx.strokePath()
                if spp < 0.2 {
                    ctx.setFillColor(UIColor.white.cgColor)
                    for f in a...b {
                        let x = model.x(for: t.offset + Double(f) / rate)
                        let y = mid - CGFloat(ch[f] * gain) * half
                        ctx.fillEllipse(in: CGRect(x: x - 2.5, y: y - 2.5, width: 5, height: 5))
                    }
                }
                continue
            }

            let lvls = levels[c]
            let level = lvls.last(where: { Double($0.block) <= spp }) ?? lvls[0]
            let useRaw = Double(level.block) > spp * 2 || spp < Double(lvls[0].block)
            let ch = t.channels[c]
            let outer = CGMutablePath(), inner = CGMutablePath()
            var tops: [CGPoint] = [], bots: [CGPoint] = [], rTop: [CGPoint] = [], rBot: [CGPoint] = []
            var clipped: [CGFloat] = []
            var x = floor(x0)
            while x < x1 {
                let fa = t.frame(at: model.time(for: x), rate: rate)
                let fb = max(fa + 1, t.frame(at: model.time(for: x + 1), rate: rate))
                var lo: Float = 0, hi: Float = 0, rms: Float = 0
                if useRaw {
                    let a = max(0, fa), b = min(ch.count, fb)
                    if b > a {
                        lo = 1; hi = -1; var sq: Float = 0
                        for j in a..<b { let v = ch[j]; lo = min(lo, v); hi = max(hi, v); sq += v * v }
                        rms = sqrt(sq / Float(b - a))
                    }
                } else {
                    let a = max(0, fa / level.block), b = min(level.mins.count, max(a + 1, fb / level.block))
                    if b > a {
                        lo = 1; hi = -1; var sq: Float = 0
                        for j in a..<b { lo = min(lo, level.mins[j]); hi = max(hi, level.maxs[j]); sq += level.rms[j] * level.rms[j] }
                        rms = sqrt(sq / Float(b - a))
                    }
                }
                if hi >= 0.9995 || lo <= -0.9995 { clipped.append(x) }
                lo *= gain; hi *= gain; rms *= gain
                tops.append(CGPoint(x: x, y: mid - CGFloat(min(1, hi)) * half))
                bots.append(CGPoint(x: x, y: mid - CGFloat(max(-1, lo)) * half))
                let rr = CGFloat(min(rms, min(abs(hi), abs(lo)) + rms * 0.0))
                rTop.append(CGPoint(x: x, y: mid - min(CGFloat(rms), CGFloat(max(0, hi))) * half))
                rBot.append(CGPoint(x: x, y: mid + min(CGFloat(rms), CGFloat(max(0, -lo))) * half))
                _ = rr
                x += 1
            }
            guard !tops.isEmpty else { continue }
            // One continuous outline: along the peaks left→right, back along the troughs right→left.
            // (addLines(between:) would start a new sub-path and break the fill.)
            func ring(_ path: CGMutablePath, _ upper: [CGPoint], _ lower: [CGPoint]) {
                path.move(to: upper[0])
                for p in upper.dropFirst() { path.addLine(to: p) }
                for p in lower.reversed() { path.addLine(to: p) }
                path.closeSubpath()
            }
            ring(outer, tops, bots)
            ring(inner, rTop, rBot)

            // Peak envelope: Season 2 gradient (track colour → violet).
            ctx.saveGState()
            ctx.addPath(outer); ctx.clip()
            let colors = [color.cgColor, RIO.UI.violet.cgColor, color.cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: top + chH), options: [])
            }
            ctx.restoreGState()
            // RMS core in a lighter tint, like Audacity's two-tone waveform.
            ctx.addPath(inner)
            ctx.setFillColor(UIColor.white.withAlphaComponent(0.35).cgColor)
            ctx.fillPath()
            // Clipping markers: short red ticks at the channel edges where samples hit full scale.
            ctx.setFillColor(UIColor.systemRed.withAlphaComponent(0.9).cgColor)
            for x in clipped {
                ctx.fill(CGRect(x: x, y: top + 1, width: 1, height: 4))
                ctx.fill(CGRect(x: x, y: top + chH - 5, width: 1, height: 4))
            }
        }
        // Track name chip.
        let name = NSAttributedString(string: " \(t.name) ", attributes: [
            .font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.white.withAlphaComponent(0.85)])
        name.draw(at: CGPoint(x: x0 + 6, y: lane.y + 5))
        if t.isMuted || (model.document.tracks.contains { $0.isSolo } && !t.isSolo) {
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.5).cgColor)
            ctx.fill(CGRect(x: 0, y: lane.y, width: bounds.width, height: lane.h))
        }
    }

    private func drawLabels(_ ctx: CGContext, lane: Lane) {
        let font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        for l in lane.track.labels {
            let x0 = model.x(for: l.start), x1 = model.x(for: l.end)
            guard x1 >= -200, x0 <= bounds.width + 10 else { continue }
            if x1 - x0 > 1 {
                ctx.setFillColor(RIO.UI.violet.withAlphaComponent(0.25).cgColor)
                ctx.fill(CGRect(x: x0, y: lane.y + 4, width: x1 - x0, height: lane.h - 8))
            }
            ctx.setFillColor(RIO.UI.pink.cgColor)
            ctx.fill(CGRect(x: x0, y: lane.y + 2, width: 2, height: lane.h - 4))
            let text = NSAttributedString(string: l.text, attributes: [.font: font, .foregroundColor: UIColor.white])
            let size = text.size()
            let chip = CGRect(x: x0 + 4, y: lane.y + lane.h / 2 - size.height / 2 - 3, width: size.width + 12, height: size.height + 6)
            ctx.setFillColor(RIO.UI.crimson.cgColor)
            ctx.addPath(UIBezierPath(roundedRect: chip, cornerRadius: 6).cgPath); ctx.fillPath()
            text.draw(at: CGPoint(x: chip.minX + 6, y: chip.minY + 3))
        }
    }

    func updatePlayhead() {
        let show = model.isPlaying || model.engine.mode == .scrubbing
        playhead.isHidden = !show
        guard show else { return }
        let x = model.x(for: model.clock.position)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let p = UIBezierPath(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: min(bounds.height, contentHeight - model.scrollY)))
        playhead.path = p.cgPath
        CATransaction.commit()
    }

    private func showHover(at x: CGFloat, y: CGFloat? = nil) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let p = UIBezierPath(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: bounds.height))
        hoverLine.path = p.cgPath
        hoverLine.isHidden = false
        hoverLabel.string = TimeFormat.clock(model.time(for: x))
        let w: CGFloat = 86
        hoverLabel.frame = CGRect(x: min(bounds.width - w - 4, x + 8), y: max(4, (y ?? 20) - 28), width: w, height: 18)
        hoverLabel.isHidden = false
        CATransaction.commit()
    }

    private func hideHover() { hoverLine.isHidden = true; hoverLabel.isHidden = true }

    private func showScrubGlow(at p: CGPoint, pressure: CGFloat) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let r = 5 + 7 * pressure
        scrubGlow.path = UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).cgPath
        scrubGlow.isHidden = false
        CATransaction.commit()
    }

    // MARK: Scrolling (native UIScrollView physics)

    private var contentWidth: CGFloat {
        let visible = Double(bounds.width) / model.pxPerSec
        return CGFloat((max(model.projectDuration, visible) + visible * 0.5) * model.pxPerSec)
    }

    /// Pushes the model's viewport (zoom buttons, auto-scroll, overview bar…) into the scroll view.
    func syncScrollView() {
        guard bounds.width > 0 else { return }
        syncingScroll = true
        defer { syncingScroll = false }
        let size = CGSize(width: max(bounds.width, contentWidth), height: max(bounds.height, contentHeight + 60))
        if scroller.contentSize != size { scroller.contentSize = size }
        let target = CGPoint(x: CGFloat(model.scrollX * model.pxPerSec), y: model.scrollY)
        if !scroller.isDragging && !scroller.isDecelerating && !isPinching,
           abs(scroller.contentOffset.x - target.x) > 0.5 || abs(scroller.contentOffset.y - target.y) > 0.5 {
            scroller.contentOffset = target
        }
    }

    func scrollViewDidScroll(_ sv: UIScrollView) {
        guard !syncingScroll else { return }
        // Allow the rubber-band overscroll to show, but keep the model's viewport non-negative.
        model.scrollX = max(0, Double(sv.contentOffset.x) / model.pxPerSec)
        model.scrollY = max(0, sv.contentOffset.y)
        setNeedsDisplay()
        updatePlayhead()
    }

    func scrollViewWillBeginDragging(_ sv: UIScrollView) { hideEditMenu() }

    // MARK: Gestures

    private enum DragKind { case select(anchor: Double, lane: Int), adjust(fixed: Double, lane: Int), shift(id: UUID, start: Double, original: Double), scrub, draw(UUID, Int) }
    private var drag: DragKind?
    private var lastDraw: (Double, Float)?
    private var isPinching = false
    private var pinchAxisVertical = false
    private var pinchStartHeights: [UUID: CGFloat] = [:]
    private var handlePan: UIPanGestureRecognizer!
    private var longPress: UILongPressGestureRecognizer!
    private let haptic = UISelectionFeedbackGenerator()

    private func setupGestures() {
        let direct: [NSNumber] = [UITouch.TouchType.direct.rawValue as NSNumber, UITouch.TouchType.indirectPointer.rawValue as NSNumber]

        // Drag a selection handle (or a track, in Time Shift mode). Only begins on a handle/track,
        // otherwise the scroll view takes the touch.
        handlePan = UIPanGestureRecognizer(target: self, action: #selector(fingerPan(_:)))
        handlePan.maximumNumberOfTouches = 1
        handlePan.allowedTouchTypes = direct
        handlePan.delegate = self
        scroller.addGestureRecognizer(handlePan)
        scroller.panGestureRecognizer.require(toFail: handlePan)

        // Touch and hold, then drag, to select — like selecting text.
        longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressSelect(_:)))
        longPress.minimumPressDuration = 0.28
        longPress.allowableMovement = 12
        longPress.allowedTouchTypes = direct
        longPress.delegate = self
        scroller.addGestureRecognizer(longPress)

        // Mouse/trackpad click-drag selects directly (desktop-style).
        let pointerDrag = UIPanGestureRecognizer(target: self, action: #selector(pointerSelect(_:)))
        pointerDrag.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
        pointerDrag.allowedScrollTypesMask = []
        pointerDrag.delegate = self
        scroller.addGestureRecognizer(pointerDrag)
        scroller.panGestureRecognizer.require(toFail: pointerDrag)

        let pencil = UIPanGestureRecognizer(target: self, action: #selector(pencilPan(_:)))
        pencil.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
        pencil.cancelsTouchesInView = false
        pencil.delegate = self
        scroller.addGestureRecognizer(pencil)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        pinch.delegate = self
        scroller.addGestureRecognizer(pinch)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        tap.allowedTouchTypes = direct + [UITouch.TouchType.pencil.rawValue as NSNumber]
        scroller.addGestureRecognizer(tap)

        let dbl = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        dbl.numberOfTapsRequired = 2
        dbl.allowedTouchTypes = direct
        scroller.addGestureRecognizer(dbl)
        tap.require(toFail: dbl)

        // Creative-app conventions: two-finger tap undoes, three-finger tap redoes.
        let undoTap = UITapGestureRecognizer(target: self, action: #selector(undoTap))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
        scroller.addGestureRecognizer(undoTap)
        let redoTap = UITapGestureRecognizer(target: self, action: #selector(redoTap))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
        scroller.addGestureRecognizer(redoTap)

        scroller.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if g is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer {
            // Pinch and scroll pan together feel natural (zoom while drifting), but never with selection.
            return other === scroller.panGestureRecognizer || g === scroller.panGestureRecognizer
        }
        return false
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === handlePan else { return super.gestureRecognizerShouldBegin(g) }
        let p = g.location(in: self)
        guard let lane = lane(at: p.y) else { return false }
        if model.fingerMode == .shift { return lane.track.kind == .audio }
        return handleHit(at: p, lane: lane) != nil
    }

    /// Which selection edge (if any) a touch at `p` grabs. Generous hit area, like text handles.
    private func handleHit(at p: CGPoint, lane: Lane) -> Double? {
        guard model.hasRange, model.selectedTracks.contains(lane.track.id) else { return nil }
        let x0 = model.x(for: model.selStart), x1 = model.x(for: model.selEnd)
        if abs(p.x - x0) < 24 && abs(p.x - x0) <= abs(p.x - x1) { return model.selEnd }
        if abs(p.x - x1) < 24 { return model.selStart }
        return nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { trackForce(touches); super.touchesBegan(touches, with: event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { trackForce(touches); super.touchesMoved(touches, with: event) }
    private func trackForce(_ touches: Set<UITouch>) {
        if let t = touches.first(where: { $0.type == .pencil }), t.maximumPossibleForce > 0 {
            pencilForce = t.force / t.maximumPossibleForce
        }
    }

    @objc private func undoTap() { model.undo(); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    @objc private func redoTap() { model.redo(); UIImpactFeedbackGenerator(style: .light).impactOccurred() }

    @objc private func tap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        guard let lane = lane(at: p.y) else { return }
        if lane.track.kind == .label, let l = label(at: p, in: lane) {
            model.selStart = l.start; model.selEnd = l.end
            model.selectedTracks = Set(model.document.tracks.map(\.id))
            haptic.selectionChanged()
            showEditMenu(at: p)
            return
        }
        // Tapping inside the current selection brings up the edit menu, like text on iOS.
        let t = model.time(for: p.x)
        if model.hasRange, model.selectedTracks.contains(lane.track.id), t >= model.selStart, t <= model.selEnd {
            showEditMenu(at: p)
            return
        }
        hideEditMenu()
        model.setCursor(t)
        model.selectTrackOnly(lane.track.id)
        if model.isPlaying { model.play(from: model.selStart) }
        haptic.selectionChanged()
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        guard let lane = lane(at: p.y) else { return }
        if lane.track.kind == .label, let l = label(at: p, in: lane) {
            model.labelToEdit = LabelRef(trackID: lane.track.id, labelID: l.id); return
        }
        model.selectTrackOnly(lane.track.id)
        model.selStart = lane.track.offset
        model.selEnd = lane.track.end(rate: model.rate)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showEditMenu(at: p)
    }

    private func label(at p: CGPoint, in lane: Lane) -> StudioLabel? {
        lane.track.labels.last { l in
            let x0 = model.x(for: l.start)
            let w = (l.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 12, weight: .semibold)]).width + 20
            return p.x >= x0 - 6 && p.x <= max(model.x(for: l.end), x0 + w)
        }
    }

    @objc private func longPressSelect(_ g: UILongPressGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            guard let lane = lane(at: p.y) else { return }
            hideEditMenu()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let raw = model.time(for: p.x)
            // Pressing inside the current selection keeps it, so the menu acts on it.
            if model.hasRange, raw >= model.selStart, raw <= model.selEnd, model.selectedTracks.contains(lane.track.id) {
                drag = nil; return
            }
            let t = model.snapped(raw)
            drag = .select(anchor: t, lane: lane.index)
            model.selStart = t; model.selEnd = t
            model.selectedTracks = [lane.track.id]
        case .changed:
            if drag != nil { updateSelectionDrag(to: p) }
        case .ended:
            drag = nil
            hideEditMenu()
            model.commandPanelAnchor = p
            model.showCommandPanel = true
        default:
            drag = nil
        }
    }

    @objc private func pointerSelect(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let start = CGPoint(x: p.x - g.translation(in: self).x, y: p.y - g.translation(in: self).y)
            guard let lane = lane(at: start.y) else { return }
            if let fixed = handleHit(at: start, lane: lane) { drag = .adjust(fixed: fixed, lane: lane.index); return }
            let t = model.snapped(model.time(for: start.x))
            drag = .select(anchor: t, lane: lane.index)
            model.selStart = t; model.selEnd = t
            model.selectedTracks = [lane.track.id]
        case .changed: updateSelectionDrag(to: p)
        default: drag = nil
        }
    }

    @objc private func fingerPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let start = CGPoint(x: p.x - g.translation(in: self).x, y: p.y - g.translation(in: self).y)
            guard let lane = lane(at: start.y) else { return }
            hideEditMenu()
            if model.fingerMode == .shift && lane.track.kind == .audio {
                drag = .shift(id: lane.track.id, start: model.time(for: start.x), original: lane.track.offset)
                model.selectTrackOnly(lane.track.id)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else if let fixed = handleHit(at: start, lane: lane) {
                drag = .adjust(fixed: fixed, lane: lane.index)
                haptic.selectionChanged()
            }
        case .changed:
            if case .shift(let id, let start, let original) = drag {
                model.shiftTrack(id, to: original + (model.time(for: p.x) - start), commit: false, original: original)
                autoScrollIfNeeded(p.x)
            } else {
                updateSelectionDrag(to: p)
            }
        case .ended, .cancelled:
            if case .shift(let id, let start, let original) = drag {
                model.shiftTrack(id, to: original + (model.time(for: p.x) - start), commit: true, original: original)
            } else if model.hasRange {
                showEditMenu(at: p)
            }
            drag = nil
        default: break
        }
    }

    private func updateSelectionDrag(to p: CGPoint) {
        let t = model.snapped(model.time(for: p.x))
        switch drag {
        case .select(let anchor, let li), .adjust(let anchor, let li):
            let oldEnd = model.selEnd, oldStart = model.selStart
            model.selStart = min(anchor, t); model.selEnd = max(anchor, t)
            if model.snapToBeats && (oldEnd != model.selEnd || oldStart != model.selStart) { haptic.selectionChanged() }
            if let cur = lane(at: p.y) {
                let lo = min(li, cur.index), hi = max(li, cur.index)
                model.selectedTracks = Set(model.document.tracks[lo...hi].map(\.id))
            }
            autoScrollIfNeeded(p.x)
        default: break
        }
    }

    private func autoScrollIfNeeded(_ x: CGFloat) {
        let step = 8 / model.pxPerSec * 4
        if x > bounds.width - 30 { model.scrollX += step }
        if x < 30 { model.scrollX = max(0, model.scrollX - step) }
    }

    // MARK: Apple Pencil

    @objc private func pencilPan(_ g: UIPanGestureRecognizer) {
        switch model.pencilMode {
        case .select: pencilSelect(g); return
        case .draw: handleDraw(g); return
        case .scrub: break
        }
        let p = g.location(in: self)
        let t = model.time(for: p.x)
        switch g.state {
        case .began:
            hideEditMenu()
            if model.isPlaying { model.engine.stop(); model.isPlaying = false }
            model.syncEngine()
            model.engine.beginScrub(at: t)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            drag = .scrub
            fallthrough
        case .changed:
            model.engine.scrub(to: t, pressure: Double(pencilForce))
            showScrubGlow(at: p, pressure: pencilForce)
            showHover(at: p.x, y: p.y)
            updatePlayhead()
            autoScrollIfNeeded(p.x)
        case .ended, .cancelled, .failed:
            model.engine.endScrub()
            scrubGlow.isHidden = true
            hideHover()
            model.setCursor(t)
            drag = nil
            updatePlayhead()
        default: break
        }
    }

    private func pencilSelect(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let start = CGPoint(x: p.x - g.translation(in: self).x, y: p.y - g.translation(in: self).y)
            guard let lane = lane(at: start.y) else { return }
            hideEditMenu()
            if let fixed = handleHit(at: start, lane: lane) { drag = .adjust(fixed: fixed, lane: lane.index); return }
            let t = model.snapped(model.time(for: start.x))
            drag = .select(anchor: t, lane: lane.index)
            model.selStart = t; model.selEnd = t
            model.selectedTracks = [lane.track.id]
        case .changed: updateSelectionDrag(to: p)
        case .ended: drag = nil; if model.hasRange { showEditMenu(at: p) }
        default: drag = nil
        }
    }

    private func handleDraw(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            guard let lane = lane(at: p.y), lane.track.kind == .audio, lane.track.channelCount > 0 else { return }
            guard model.rate / model.pxPerSec < 1.5 else {
                model.infoMessage = "Zoom in until you can see the individual samples to draw."
                return
            }
            let chH = (lane.h - 4) / CGFloat(lane.track.channelCount)
            let c = min(lane.track.channelCount - 1, max(0, Int((p.y - lane.y - 2) / chH)))
            drag = .draw(lane.track.id, c)
            model.beginDraw()
            lastDraw = nil
            fallthrough
        case .changed:
            guard case .draw(let id, let c) = drag, let lane = lanes.first(where: { $0.track.id == id }) else { return }
            let chH = (lane.h - 4) / CGFloat(lane.track.channelCount)
            let mid = lane.y + 2 + CGFloat(c) * chH + chH / 2
            let gain = powf(10, lane.track.gainDB / 20)
            let v = Float((mid - p.y) / (chH / 2 - 2)) / max(gain, 0.0001)
            let t = model.time(for: p.x)
            let (t0, v0) = lastDraw ?? (t, v)
            model.drawSample(trackID: id, channel: c, from: t0, v0: v0, to: t, v1: v)
            lastDraw = (t, v)
        case .ended, .cancelled:
            if case .draw = drag { model.endDraw() }
            drag = nil
        default: break
        }
    }

    // MARK: Pinch: sideways zooms time, up-down resizes tracks (like Logic Pro for iPad)

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            isPinching = true
            hideEditMenu()
            if g.numberOfTouches >= 2 {
                let a = g.location(ofTouch: 0, in: self), b = g.location(ofTouch: 1, in: self)
                pinchAxisVertical = abs(a.y - b.y) > abs(a.x - b.x) * 1.4
            } else {
                pinchAxisVertical = false
            }
            pinchStartHeights = Dictionary(uniqueKeysWithValues: model.document.tracks.map { ($0.id, $0.height) })
            g.scale = 1
        case .changed:
            if pinchAxisVertical {
                let s = g.scale
                for (id, h0) in pinchStartHeights {
                    model.updateTrackLive(id) { $0.height = max(56, min(640, h0 * s)) }
                }
            } else {
                model.zoom(by: Double(g.scale), around: g.location(in: self).x)
                g.scale = 1
                syncingScroll = true
                scroller.contentSize = CGSize(width: max(bounds.width, contentWidth), height: scroller.contentSize.height)
                scroller.contentOffset.x = CGFloat(model.scrollX * model.pxPerSec)
                syncingScroll = false
            }
            setNeedsDisplay()
        default:
            if pinchAxisVertical { model.commitLive("Resize Tracks") }
            isPinching = false
            syncScrollView()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: let p = g.location(in: self); showHover(at: p.x, y: p.y)
        default: hideHover()
        }
    }

    // MARK: Pencil double-tap / squeeze

    private var previousPencilMode: PencilMode = .select

    /// Honours the user's system setting: "Ignore" does nothing, "Switch to previous tool" toggles
    /// Pencil modes, anything else plays/pauses (the most useful single action in an audio editor).
    private func handlePencilTap(at location: CGPoint?) {
        switch UIPencilInteraction.preferredTapAction {
        case .ignore: return
        case .switchPrevious:
            let cur = model.pencilMode
            model.pencilMode = previousPencilMode
            previousPencilMode = cur
            model.infoMessage = "Apple Pencil: \(model.pencilMode.rawValue)"
        case .showColorPalette, .showInkAttributes:
            showToolPalette(at: location ?? CGPoint(x: bounds.midX, y: bounds.midY))
        default:
            model.togglePlay()
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) { handlePencilTap(at: nil) }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        handlePencilTap(at: tap.hoverPose?.location)
    }

    /// Pencil Pro squeeze shows the tool palette where the Pencil is hovering, like Apple's apps.
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended, UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        showToolPalette(at: squeeze.hoverPose?.location ?? CGPoint(x: bounds.midX, y: bounds.midY))
    }

    private var paletteMode = false

    private func showToolPalette(at p: CGPoint) {
        paletteMode = true
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: "palette", sourcePoint: p))
    }

    // MARK: Edit menu (appears when you lift your finger, like text selection)

    private func showEditMenu(at p: CGPoint) {
        paletteMode = false
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: "edit", sourcePoint: p))
    }

    private func hideEditMenu() { editMenu?.dismissMenu() }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let m = model
        if paletteMode {
            return UIMenu(children: [
                UIAction(title: m.isPlaying ? "Pause" : "Play", image: UIImage(systemName: m.isPlaying ? "pause.fill" : "play.fill")) { _ in m.togglePlay() },
            ] + PencilMode.allCases.map { mode in
                UIAction(title: mode.rawValue, image: UIImage(systemName: mode.symbol), state: m.pencilMode == mode ? .on : .off) { [weak self] _ in
                    self?.previousPencilMode = m.pencilMode
                    m.pencilMode = mode
                }
            })
        }
        var items: [UIMenuElement] = []
        if m.hasRange {
            items += [
                UIAction(title: "Cut", image: UIImage(systemName: "scissors")) { _ in m.cut() },
                UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in m.copy() },
            ]
        }
        if !m.clipboard.isEmpty {
            items.append(UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard")) { _ in m.paste() })
        }
        if m.hasRange {
            items += [
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in m.deleteSelection() },
                UIAction(title: "Play", image: UIImage(systemName: "play.fill")) { _ in m.play() },
                UIAction(title: "Trim", image: UIImage(systemName: "crop")) { _ in m.trimToSelection() },
                UIAction(title: "Silence", image: UIImage(systemName: "speaker.slash")) { _ in m.silenceSelection() },
                UIAction(title: "Split New", image: UIImage(systemName: "square.split.1x2")) { _ in m.splitNew() },
                UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { _ in m.duplicate() },
                UIAction(title: "Label", image: UIImage(systemName: "tag")) { _ in m.addLabel() },
                UIAction(title: "Zoom to Selection", image: UIImage(systemName: "arrow.up.left.and.down.right.magnifyingglass")) { _ in m.zoomToSelection() },
            ]
        }
        return items.isEmpty ? nil : UIMenu(children: items)
    }
}

extension UIFont {
    func italic() -> UIFont {
        guard let d = fontDescriptor.withSymbolicTraits([.traitItalic, .traitBold]) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }
}
