import AppKit
import SwiftUI
import CoreText

/// The mark itself opens around one line of type. All measurements are points.
enum MarkLayout {
    static let height: CGFloat = 30
    static let maximum: CGFloat = 268
    static let typeSize: CGFloat = 13
    static let leading: CGFloat = 25
    static let trailing: CGFloat = 21
    static let gap: CGFloat = 7
    static let margin: CGFloat = 6
    static let duration = 0.16

    static func frame(width: CGFloat, caret: NSRect?, visible: NSRect) -> NSRect {
        let w = min(width, max(height, visible.width - 2*margin))
        let a = visible.insetBy(dx: margin, dy: margin)
        if let c = caret, c.midX.isFinite, c.minY.isFinite, c.maxY.isFinite,
           a.minX <= c.midX, c.midX <= a.maxX, c.minY >= visible.minY, c.maxY <= visible.maxY {
            let below = c.minY - gap - height
            let top = c.maxY + gap
            if below >= a.minY || top + height <= a.maxY {
                return NSRect(x: min(a.maxX - w, max(a.minX, (c.midX - height/2).rounded())),
                              y: below >= a.minY ? floor(below) : ceil(top), width: w, height: height)
            }
        }
        return NSRect(x: (visible.midX - w/2).rounded(), y: visible.minY + 14, width: w, height: height)
    }
}

/// A count from the transport, never candidate text. Interpolate only between
/// samples already received. No display work is scheduled on the network path.
@MainActor final class ReplyMotion {
    private(set) var count = 0
    private var start = 0.0
    private var time = 0.0

    func reset() { count = 0; start = 0; time = 0 }

    func receive(_ total: Int, at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard total > count else { return }
        start = position(at: now)
        time = now
        count = total
    }

    func position(at now: Double) -> Double {
        let u = min(1, max(0, (now - time) / 0.13))
        return start + (Double(count) - start) * (1 - pow(1 - u, 3))
    }

    func energy(at now: Double) -> Double {
        count == 0 ? 0 : max(0, min(1, (time + 0.21 - now) / 0.14))
    }
}

/// Display only. The complete original, approved request and delivered text
/// keep their exact spacing, punctuation and line breaks.
struct MarkText {
    let text: String
    let width: CGFloat
    let units: Int
    let rtl: Bool

    init(_ source: String) {
        units = source.utf16.count
        let suffix = source.suffix(220)
        text = suffix.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !text.isEmpty else {
            width = MarkLayout.height
            rtl = false
            return
        }
        let font = NSFont.systemFont(ofSize: MarkLayout.typeSize, weight: .medium)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font:font]))
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        width = min(MarkLayout.maximum, ceil(advance) + MarkLayout.leading + MarkLayout.trailing + 1)
        let runs = CTLineGetGlyphRuns(line) as NSArray
        rtl = runs.count > 0 && CTRunGetStatus(runs[0] as! CTRun).contains(.rightToLeft)
    }
}

/// The two outside slashes are the ends of the text field. The middle one
/// becomes a nib while a checked edit is pending. It never draws over a glyph.
struct MarkDrawing {
    var level = [0.0, 0.0, 0.0]
    var writing = 0.0
    var travel = 0.0
    var activity = 0.0
    var textOpacity = 1.0

    func paint(in context: inout GraphicsContext, size: CGSize, line: MarkText) {
        let w = size.width, h = size.height
        guard w >= 28, h > 0 else { return }
        let open = min(1, max(0, (w - 30) / 19))
        let bounds = CGRect(origin: .zero, size: size)
        let radius = 8.4 + 5.0 * open
        let pill = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: bounds)
        context.fill(pill, with: .linearGradient(
            Gradient(colors: [Color(red: 0.305, green: 0.389, blue: 0.82),
                              Color(red: 0.227, green: 0.299, blue: 0.697)]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
        context.stroke(pill, with: .color(.white.opacity(0.22)), lineWidth: 1)
        let room = w - MarkLayout.leading - MarkLayout.trailing
        if room > 1, !line.text.isEmpty {
            var type = context
            let left = line.rtl ? MarkLayout.trailing : MarkLayout.leading
            let field = CGRect(x: left, y: 3, width: room, height: h - 6)
            type.clip(to: Path(field))
            type.opacity = textOpacity * min(1, room / 10)
            let face = type.resolve(Text(verbatim: line.text)
                .font(.system(size: MarkLayout.typeSize, weight: .medium)).foregroundColor(.white))
            let tail = line.width >= MarkLayout.maximum
            let right = tail != line.rtl
            type.draw(face, at: CGPoint(x: right ? field.maxX : field.minX, y: h/2 - 0.4),
                      anchor: right ? .trailing : .leading)
        }

        var strokes = context
        if line.rtl {
            strokes.translateBy(x: w, y: 0)
            strokes.scaleBy(x: -1, y: 1)
        }
        func stroke(_ cx: Double, _ cy: Double, _ length: Double, _ thickness: Double,
                    _ opacity: Double, _ nib: Double = 0) {
            let half = thickness / 2, dx = length * 0.1575
            let foot = cx - dx, bottom = cy + length / 2
            var p = Path()
            p.move(to: CGPoint(x: cx + dx - half, y: cy - length / 2))
            p.addLine(to: CGPoint(x: cx + dx + half, y: cy - length / 2))
            p.addLine(to: CGPoint(x: foot + half + nib*0.315, y: bottom - nib))
            p.addLine(to: CGPoint(x: foot, y: bottom))
            p.addLine(to: CGPoint(x: foot - half + nib*0.315, y: bottom - nib))
            p.closeSubpath()
            strokes.fill(p, with: .color(.white.opacity(opacity)))
        }
        let drawing = writing * open
        let phase = travel.truncatingRemainder(dividingBy: 2)
        let pass = 1 - abs(phase - 1)
        let paper = max(0, w - 48)
        let tip = 21 + paper * pass
        let step = activity * sin(tip * .pi / 15)
        let cy = 15.0
        stroke(10.4, cy - 1.3 * level[0] + step, 16 - 2*open + 5*level[0], 2.24, 0.88)
        let from = 15 + 0.5*open
        // Finish the descent next to the first slash before moving under the words.
        let walk = min(1, max(0, (drawing - 0.72) / 0.28))
        let center = from + walk*(tip - from)
        let baseline = cy + 10.25*drawing
        let penLength = (16 - 2*open + 7*level[1]) * (1-drawing) + (3.5 + 0.9*step) * drawing
        if walk > 0 {
            let end = CGPoint(x: center - penLength * 0.1575, y: baseline + penLength/2)
            let retreat = max(6, end.x - 7 - activity * 21)
            let start = CGPoint(x: retreat, y: end.y)
            var trail = Path()
            trail.move(to: start)
            trail.addLine(to: end)
            strokes.stroke(trail, with: .linearGradient(Gradient(colors: [.clear, .white.opacity(0.85*walk)]),
                            startPoint: start, endPoint: end), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        }
        stroke(center, baseline, penLength, 2.24, 1, 1.6*drawing)
        let last = 19.6 + open*(w - 30.2)
        stroke(last, cy + 1.3*level[2] - step, 16 - 2*open + 5*level[2], 2.24, 0.88)
    }
}

struct DictationBar: View {
    @ObservedObject var model: BarState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var instruction: String {
        switch model.stage {
        case .idle: return model.useAPIForSpeech
            ? "Start dictation. Stopping sends the transcript to Prose API." : "Start on-device dictation"
        case .requesting: return "Starting microphone. Click to cancel."
        case .listening: return model.useAPIForSpeech
            ? "Listening. Click to stop and send the transcript to Prose API." : "Listening. Click to finish."
        case .finishing: return "Finishing dictation. Click to cancel."
        case .sending: return "Writing with Prose. Click to stop and review your words."
        default: return "Prose"
        }
    }

    private func primary() {
        switch model.stage {
        case .idle: model.begin()
        case .listening: model.finish()
        case .requesting, .finishing: model.hide()
        case .sending: model.cancelAPI()
        default: break
        }
    }

    private func cancel() {
        if model.stage == .sending { model.cancelAPI() }
        else if model.recording || model.stage == .idle { model.hide() }
    }

    private func appearance(at now: Double, line: MarkText) -> MarkDrawing {
        var drawing = MarkDrawing()
        if model.stage == .listening {
            drawing.level = reduceMotion ? [0.16, 0.7, 0.16] : model.meter.levels(at: now)
        } else if model.stage == .sending, let start = model.writingStarted {
            let u = min(1, max(0, (now - start) / 0.2))
            drawing.writing = reduceMotion ? 1 : u*u*(3 - 2*u)
            drawing.travel = reduceMotion ? 0 : model.replyMotion.position(at: now) / Double(max(1, line.units))
            drawing.activity = reduceMotion ? 0 : model.replyMotion.energy(at: now)
        }
        return drawing
    }

    var body: some View {
        let line = model.markText
        let idle = model.stage == .idle
        let animated = model.stage == .listening || model.stage == .sending
        Button(action: primary) {
            TimelineView(.animation(minimumInterval: 1.0/60, paused: reduceMotion || !animated)) { _ in
                let ink = appearance(at: ProcessInfo.processInfo.systemUptime, line: line)
                Canvas { ctx, size in ink.paint(in: &ctx, size: size, line: line) }
            }
            .frame(minWidth: 0, idealWidth: line.width, maxWidth: .infinity)
            .frame(height: MarkLayout.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(instruction)
        .accessibilityValue(line.text)
        .help(instruction + (idle ? " Right-click for more options." : " Right-click to cancel."))
        .accessibilityAction(named: Text(idle ? "Hide Prose" : "Cancel")) { cancel() }
        .contextMenu {
            if idle {
                Button("Start dictation", action: primary)
                Button("Type a draft") { model.typeInMark?() }
                Button("Test on this Mac") { model.openLiveCheck() }
                Button("Hide Prose", action: cancel)
            } else {
                if model.stage == .listening { Button(instruction, action: primary) }
                Button(model.stage == .sending ? "Stop waiting and review" : "Cancel dictation", action: cancel)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Focus is requested only for explicit typing, never for dictation.
struct InlineDraft: View {
    @ObservedObject var model: BarState
    @FocusState private var focused: Bool
    var body: some View {
        ZStack {
            Canvas { ctx, size in
                MarkDrawing().paint(in: &ctx, size: size, line: MarkText(""))
            }.allowsHitTesting(false)
            TextField("Draft", text: Binding(get: { model.original }, set: model.update),
                      prompt: Text("Type a draft").foregroundColor(.white.opacity(0.75)))
                .textFieldStyle(.plain).font(.system(size: MarkLayout.typeSize, weight: .medium))
                .foregroundStyle(.white).tint(.white)
                .lineLimit(1).focused($focused)
                .onSubmit { model.reviewInline() }
                .help("Press Return to review. Nothing is sent.")
                .padding(.leading, MarkLayout.leading).padding(.trailing, MarkLayout.trailing)
        }
        .frame(minWidth: 0, idealWidth: model.markWidth, maxWidth: .infinity)
        .frame(height: MarkLayout.height).clipped()
        .onAppear { focused = true }
    }
}

/// Resize just the visible mark. In particular, no transparent 400-point
/// window remains over the app when only the 30-point logo is on screen.
@MainActor final class MarkWindowMotion: NSObject {
    private var timer: Timer?
    private weak var window: NSPanel?
    private var start = NSRect.zero, end = NSRect.zero, epoch = 0.0

    func stop() {
        timer?.invalidate()
        timer = nil
        window = nil
    }

    func place(_ panel: NSPanel, at target: NSRect, animated: Bool) {
        if timer != nil && end == target { return }
        stop()
        let frame = panel.frame
        guard animated, frame.height == target.height, frame.width != target.width,
              abs(frame.midY - target.midY) < 1,
              abs(frame.midX - target.midX) < MarkLayout.maximum else {
            if frame != target { panel.setFrame(target, display: true) }
            return
        }
        window = panel
        start = frame
        end = target
        epoch = ProcessInfo.processInfo.systemUptime
        let clock = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(step),
                          userInfo: nil, repeats: true)
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    @objc private func step() {
        guard let window, window.isVisible else { stop(); return }
        let u = min(1, max(0, (ProcessInfo.processInfo.systemUptime - epoch) / MarkLayout.duration))
        let v = 1 - pow(1 - u, 3)
        var frame = end
        frame.origin.x = (start.minX + v * (end.minX - start.minX)).rounded()
        frame.size.width = (start.width + v * (end.width - start.width)).rounded()
        if window.frame != frame {
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }
        if u >= 1 { stop() }
    }
}

/// Completion is visual only. Delivery or explicit copy has already succeeded.
/// No draft is retained in this transient noninteractive window.
struct MarkReceipt: View {
    var copied: Bool
    var leadingEdge: Bool
    @State private var start = ProcessInfo.processInfo.systemUptime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = MarkText(copied ? "Copied  ⌘V" : "")
        TimelineView(.animation(minimumInterval: 1.0/45, paused: reduceMotion)) { _ in
            let t = max(0, ProcessInfo.processInfo.systemUptime - start)
            Canvas { context, size in
                let u = reduceMotion ? 1 : min(1, t / 0.20)
                let width = label.width + (size.width - label.width) * pow(1-u, 3)
                if !leadingEdge { context.translateBy(x: (size.width - width)/2, y: 0) }
                context.opacity = reduceMotion ? 1 : min(1, max(0, ((copied ? 1.3 : 0.44) - t) / 0.14))
                MarkDrawing().paint(in: &context, size: CGSize(width: width, height: MarkLayout.height), line: label)
            }
        }
    }
}
