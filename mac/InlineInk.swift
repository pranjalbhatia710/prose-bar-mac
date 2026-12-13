import AppKit
import CoreText
import SwiftUI

// Only the isolated recording fixture requests the full-motion variant. The
// normal app always follows the writer's Reduce Motion setting.
private struct FilmMotionKey: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var fullMotionFilm:Bool {
        get { self[FilmMotionKey.self] }
        set { self[FilmMotionKey.self] = newValue }
    }
}

// A keyboard accessory can remain in the background while its editor has
// focus. Advance visual state on a monotonic clock even without an active
// application display link. Skip missed ticks rather than lagging behind a take.
struct InkTimeline<Content:View>: View {
    let paused: Bool
    @ViewBuilder var content: (Double) -> Content
    @State private var instant = ProcessInfo.processInfo.systemUptime

    var body:some View {
        content(instant)
            .task(id:paused) {
                guard !paused else { return }
                let origin = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    let now = ProcessInfo.processInfo.systemUptime
                    instant = now
                    let next = origin + (floor((now-origin)*60)+1)/60
                    do { try await Task.sleep(for:.seconds(max(0.001,next-now)),tolerance:.milliseconds(1)) }
                    catch { return }
                }
            }
    }
}

// The preview has no text input client. One stable origin, no floating chrome.
// Retarget a cubic Hermite curve at its *current* position on a new partial.
struct InkGlide {
    let start: Double
    let end: Double
    let began: Double
    let duration: Double
    let tangent: Double

    init(to x: Double, at now: Double, from old: InkGlide? = nil) {
        if let old, old.end == x { self = old; return }
        let p = old?.sample(now) ?? (x,0)
        start = p.0
        end = x
        began = now
        duration = min(0.105, 0.052 + abs(x-p.0)*0.00075)
        let delta = x-p.0
        tangent = delta == 0 ? 0 : min(2.4,max(0,p.1*duration/delta))
    }
    func sample(_ now: Double) -> (Double, Double) {
        let t = min(1,max(0,(now-began)/duration))
        let f = t*t*(3-2*t) + tangent*t*(1-t)*(1-t)
        let v = 6*t*(1-t) + tangent*(1-t)*(1-3*t)
        return (start+(end-start)*f,(end-start)*v/duration)
    }
}

struct InkLine {
    let frame: NSRect
    let anchor: NSRect
    let text: String
    let pointSize: CGFloat
    let glide: InkGlide
    let emptyField: Bool
    init?(text: String, anchor c: NSRect, visible: NSRect, empty: Bool,
          previous: InkLine?, now: Double = ProcessInfo.processInfo.systemUptime,
          availableWidth:CGFloat = 336) {
        guard (12...29).contains(c.size.height), (0...4).contains(c.size.width),
              text.utf8.prefix(513).count <= 512,
              text.rangeOfCharacter(from:.controlCharacters) == nil,
              !text.contains(where: { $0.isNewline }) else { return nil }
        let size = min(20,max(11,(c.height * 0.81).rounded()))
        let font = NSFont.systemFont(ofSize:size)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:font]))
        for run in CTLineGetGlyphRuns(line) as NSArray {
            if CTRunGetStatus(run as! CTRun).contains(.rightToLeft) { return nil }
        }
        let advance = CGFloat(CTLineGetTypographicBounds(line,nil,nil,nil))
        let height = ceil(c.height + 8)
        // A clear fixed canvas prevents window resize animation on each word.
        let canvas = NSRect(x:c.minX,y:c.midY-height/2,
                            width:min(availableWidth,floor(visible.maxX - c.minX)),height:height)
        guard advance.isFinite, advance >= 0, advance+30 <= canvas.width,
              visible.contains(canvas) else { return nil }
        self.text = text
        frame = canvas
        anchor = c
        pointSize = size
        emptyField = empty
        glide = InkGlide(to:advance,at:now,from:previous?.glide)
    }
}

func easeInk(_ x: Double) -> Double {
    let t = max(0,min(1,x))
    return t*t*(3-2*t)
}

func inkStroke(_ g: inout GraphicsContext, _ x: Double, _ y: Double,
                       _ length: Double, _ tint: Color, _ nib: Double = 0) {
    let d = 0.1575*length, b = 1.18, foot = x-d, base = y+length/2
    var p = Path()
    p.move(to:CGPoint(x:x+d-b,y:y-length/2))
    p.addLine(to:CGPoint(x:x+d+b,y:y-length/2))
    p.addLine(to:CGPoint(x:foot+b+0.315*nib,y:base-nib))
    p.addLine(to:CGPoint(x:foot,y:base))
    p.addLine(to:CGPoint(x:foot-b+0.315*nib,y:base-nib))
    p.closeSubpath()
    g.fill(p,with:.color(tint))
}

func inkTint(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(red:0.61,green:0.68,blue:1) : Color(red:0.267,green:0.341,blue:0.769)
}

struct InkAtCaret: View {
    @ObservedObject var model: BarState
    let line: InkLine
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.fullMotionFilm) private var fullMotionFilm
    private var still:Bool { reduced && !fullMotionFilm }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        InkTimeline(paused:still) { now in
            let reading = line.glide.sample(now)
            let edge = still ? line.glide.end : reading.0
            let lift = still ? 0 : min(1,abs(reading.1)/530)
            let voice = !still && model.stage == .listening ? model.meter.levels(at:now) : [0,0,0]
            let energy = still ? 0 : model.replyMotion.energy(at:now)
            let pulse = energy*sin(model.replyMotion.position(at:now)*0.35)
            let tint = inkTint(scheme)
            let face = Text(verbatim:line.text).font(.system(size:line.pointSize)).foregroundColor(.primary)
            Canvas { g, size in
                let y = size.height/2, x = edge+14
                // Cover only the placeholder on the insertion line in an empty field.
                if line.emptyField {
                    let w = min(size.width,max(82,x+12))
                    let strip = CGRect(x:0,y:y-line.anchor.height/2,width:w,height:line.anchor.height)
                    g.fill(Path(strip),with:.color(Color(nsColor:.textBackgroundColor)))
                }
                var letters = g
                letters.clip(to:Path(CGRect(x:0,y:0,width:edge+1,height:size.height)))
                letters.draw(face, at:CGPoint(x:0,y:y-0.35), anchor:.leading)
                inkStroke(&g,x-5-0.8*lift,y-1.5*voice[0]-lift+pulse,11.5+4.5*voice[0],tint.opacity(0.85))
                inkStroke(&g,x+5+0.8*lift,y+1.5*voice[2]+lift-pulse,11.5+4.5*voice[2],tint.opacity(0.85))
                inkStroke(&g,x,y-1.7*lift-pulse,15+5.5*voice[1]-energy*2,tint)
            }
        }
        .frame(width:line.frame.width,height:line.frame.height)
        .accessibilityElement()
        .accessibilityLabel(model.stage == .sending ? "Writing with Prose" : "Dictation preview")
        .accessibilityValue(line.text)
        .accessibilityAction(named:Text("Cancel")) {
            if model.stage == .sending { model.cancelAPI() } else { model.hide() }
        }
    }
}

// There is no draft on this second window. All visible letters are the host's.
// Require a single, contiguous line and exact, monotonically ordered ranges.
struct InkTrace {
    let frame: NSRect
    let stops: [ClosedRange<CGFloat>]
    let pen: Double
    let duration: Double
    init?(rects: [NSRect], anchor: NSRect, visible: NSRect) {
        guard let line = rects.first, (1...335).contains(line.size.width),
              (12...29).contains(line.size.height), abs(line.midY-anchor.midY) <= 3,
              abs(line.minX-anchor.minX) <= 4, rects.count <= 4 else { return nil }
        let box = line.insetBy(dx:0,dy:-5)
        frame = NSRect(x:box.minX,y:box.minY,width:ceil(line.width)+28,height:box.height)
        guard visible.contains(frame) else { return nil }
        var result = [ClosedRange<CGFloat>]()
        for span in rects.dropFirst() {
            guard abs(span.midY-line.midY) <= 2, abs(span.height-line.height) <= 3,
                  span.size.width >= 0, span.size.height > 0,
                  span.minX >= line.minX-0.5, span.maxX <= line.maxX+0.5,
                  span.minX-line.minX >= (result.last?.upperBound ?? -1) else { return nil }
            result.append(max(0,span.minX-line.minX)...max(1,span.maxX-line.minX))
        }
        pen = line.width+14
        stops = result
        duration = result.isEmpty ? 0.115 : 0.20 + 0.087 * Double(result.count)
    }

    func draw(_ g: inout GraphicsContext, elapsed: Double, tint: Color) {
        let t = min(1,max(0,elapsed/duration))
        let y = frame.height / 2
        let color = tint.opacity(1-easeInk((t-0.8)/0.2))
        inkStroke(&g,pen-5,y,11.5,color.opacity(0.85))
        inkStroke(&g,pen+5,y,11.5,color.opacity(0.85))
        var x = pen
        let n = Double(max(1,stops.count))
        let nib = stops.isEmpty ? 0 : easeInk(t/0.09)*(1-easeInk((t-0.78)/0.10))
        let base = frame.height - 3
        for (i,span) in stops.enumerated() {
            let a = span.lowerBound, b = max(a+1.5,span.upperBound)
            let start = 0.09+0.62*Double(i)/n, end = 0.09+0.62*Double(i+1)/n
            let land = start+(end-start)*0.34
            let reach = easeInk((t-land)/(end-land))
            x += (a-x)*easeInk((t-start)/(land-start))
            x += (b-x)*reach
            if reach > 0 {
                var trail = Path()
                trail.move(to:CGPoint(x:a,y:base))
                trail.addLine(to:CGPoint(x:a+reach*(b-a),y:base))
                let alpha = 0.73*(1-easeInk((t-end)/0.18))
                g.stroke(trail,with:.color(tint.opacity(alpha)),style:StrokeStyle(lineWidth:1.15,lineCap:.round))
            }
        }
        x += (pen-x)*easeInk((t-0.71)/0.07)
        inkStroke(&g,x+0.71*nib,y+(base-2.25-y)*nib,15-10.5*nib,color,1.4*nib)
    }
}

struct InkFinished: View {
    let trace: InkTrace
    let target: Insertion
    let started: Double
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        TimelineView(.animation(minimumInterval:1.0/120)) { _ in
            let elapsed = ProcessInfo.processInfo.systemUptime-started
            let tint = inkTint(scheme)
            let valid = target.receiptCurrent
            Canvas { g, _ in
                if valid { trace.draw(&g,elapsed:elapsed,tint:tint) }
            }
        }
        .frame(width:trace.frame.width,height:trace.frame.height)
    }
}

// During this phase the destination still contains no dictated text.
// Only the review controls can use the captured version.
struct InkPreview {
    let version: UInt64
    let before: String
    let after: String
    let anchor: NSRect?
    let lines: Int
    static let width: CGFloat = 424
    // One short edit should settle quickly. Longer drafts take at most
    // 620 ms, independent of scroll length or the number of changed words.
    var sweepSeconds:Double { min(0.62,0.36 + 0.058*Double(lines)) }
    var textHeight: CGFloat { CGFloat(lines)*23 + 4 }
    var height: CGFloat { textHeight + 66 }

    init(version:UInt64, before:String, after:String, anchor:NSRect?) {
        self.version = version
        self.before = before
        self.after = after
        self.anchor = anchor
        // Bound measurement work independently of the ScrollView contents.
        func count(_ value:String) -> Int {
            if value.utf8.prefix(701).count > 700 { return 7 }
            let attrs = [NSAttributedString.Key.font:NSFont.systemFont(ofSize:16)]
            let box = (value as NSString).boundingRect(
                with:NSSize(width:Self.width-44,height:168), options:[.usesLineFragmentOrigin,.usesFontLeading],
                attributes:attrs)
            return min(7,max(1,Int(ceil(box.height/19.5))))
        }
        lines = max(count(before),count(after))
    }
    func frame(in screen:NSRect) -> NSRect {
        let w = Self.width, h = height
        let x = anchor.map { $0.minX-14 } ?? screen.midX-w/2
        let y = anchor.map { $0.midY+22-h } ?? screen.minY+16
        return NSRect(x:max(screen.minX+5,min(screen.maxX-w-5,x.rounded())),
                      y:max(screen.minY+5,min(screen.maxY-h-5,y.rounded())),width:w,height:h)
    }
    static func progress(_ lane:Int, time:Double) -> Double {
        easeInk((time - (0.21+Double(lane)*0.055))/0.425)
    }
}

// Simultaneous passes reveal only a complete, checked suggestion. On a short
// line the slashes run as a group. A long page gets three parallel bands.
struct InkSweepMask: Shape {
    let phase: Double
    let incoming: Bool
    let lanes: Int
    static func bands(_ height:CGFloat) -> Int {
        min(3,max(1,Int((height/26).rounded())))
    }
    func path(in bounds:CGRect) -> Path {
        var path = Path()
        let lanes = self.lanes > 0 ? self.lanes : Self.bands(bounds.height)
        let h = bounds.height/CGFloat(lanes)
        for i in 0..<lanes {
            let lane = lanes == 1 ? 1 : (lanes == 2 ? i*2 : i)
            let end = bounds.width*InkPreview.progress(lane,time:phase)
            path.addRect(CGRect(x:incoming ? 0 : end,y:h*CGFloat(i),
                                width:incoming ? end : bounds.width-end,height:h))
        }
        return path
    }
}

struct InkReview: View {
    @ObservedObject var model: BarState
    let item: InkPreview
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @State private var start = ProcessInfo.processInfo.systemUptime
    @State private var finished = false

    private func draft(_ value:String) -> some View {
        ScrollView {
            Text(verbatim:value)
                .font(.system(size:16)).lineSpacing(3)
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.topLeading)
        }
        .frame(height:item.textHeight)
    }
    private func paint(_ g: inout GraphicsContext, _ size: CGSize, _ phase: Double, _ tint: Color) {
        let w = size.width-28
        let h = item.textHeight
        for i in 0..<3 {
            let k = Double(i-1)
            let entry = 0.21 + Double(i)*0.055
            let departure = entry + 0.425
            let spread = easeInk(phase/entry)
            let returnHome = easeInk((phase-departure)/(1-departure))
            let fly = InkPreview.progress(i,time:phase)
            let origin = min(w-12, CGFloat(item.before.utf8.prefix(48).count)*7.4+13)
            let dockX = 24 + k*4.8
            let dockY = size.height-26
            let tip = 14+w*fly
            let y = 10+h/2 + k*(item.lines==1 ? 1.2 : h/3)
            let travel = origin+(tip-origin)*spread
            let baseline = 10+h-12+(y-(10+h-12))*spread
            let x = travel + (dockX-travel)*returnHome
            let cy = baseline+(dockY-baseline)*returnHome
            let lift = sin(.pi*returnHome)*(4+3*Double(i))
            if fly>0 && fly<1 {
                var trail = Path()
                trail.move(to:CGPoint(x:max(14,x-36),y:cy+10))
                trail.addLine(to:CGPoint(x:x,y:cy+10))
                g.stroke(trail,with:.color(tint.opacity(0.33)),lineWidth:1.2)
            }
            let span = i == 1 ? 16.0 : 12.0
            inkStroke(&g,x+4.8*k*(1-spread),cy+lift,span+(21-span)*spread*(1-returnHome),
                      tint.opacity(i == 1 ? 1 : 0.85))
        }
    }

    var body: some View {
        InkTimeline(paused:still || finished) { instant in
            let elapsed = instant-start
            let t = still || finished ? 1 : min(1,max(0,elapsed/item.sweepSeconds))
            let lanes = min(item.lines,3)
            let tint = inkTint(scheme)
            VStack(spacing:0) {
                ZStack(alignment:.topLeading) {
                    if t < 1 {
                        draft(item.before)
                            .mask(InkSweepMask(phase:t,incoming:false,lanes:lanes))
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    draft(item.after)
                        .mask(InkSweepMask(phase:t,incoming:true,lanes:lanes))
                        .accessibilityLabel("Suggested edit")
                }
                .padding(.top,10)
                Spacer(minLength:0)
                Divider()
                HStack(spacing:11) {
                    Button("Compare") { model.openReview(item) }
                        .padding(.leading,25).help("See both versions and edit your draft")
                    Spacer(minLength:3)
                    Button("Keep original") { model.openReview(item, keepWords:true) }
                        .help("Return to review with your original words")
                    Button { model.acceptPreview(item) } label: {
                        Label(model.destination == nil ? "Copy edit" : "Apply edit",systemImage:"checkmark")
                            .font(.system(size:13,weight:.medium))
                            .padding(.horizontal,12).frame(height:30)
                            .background(Color(red:0.267,green:0.341,blue:0.769),in:Capsule())
                            .foregroundStyle(.white)
                    }
                    .help("Insert at the original caret if safe. Otherwise copy and hide.")
                    .disabled(!model.canUse)
                    Button { model.hide() } label: {
                        Image(systemName:"xmark").frame(width:21,height:24)
                    }.accessibilityLabel("Discard and hide")
                }
                .buttonStyle(.plain).font(.system(size:12.5,weight:.medium)).frame(height:51)
            }
            .padding(.horizontal,14)
            .frame(width:InkPreview.width,height:item.height)
            .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(.primary.opacity(0.11)))
            .overlay {
                Canvas { g, size in paint(&g,size,t,tint) }
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .background {
                if t >= 1 {
                    Color.clear.onAppear { model.previewRevealed(item) }
                }
            }
        }
        .task {
            guard !still else { return }
            try? await Task.sleep(for:.seconds(item.sweepSeconds))
            if !Task.isCancelled { finished = true }
        }
    }
}
