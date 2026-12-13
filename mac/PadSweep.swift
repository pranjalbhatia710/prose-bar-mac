import AppKit
import SwiftUI

// One approved suggestion and one stable origin. The editor underneath still
// contains the exact original, including its Unicode and whitespace.
struct PadSweep: View {
    let item: InkPreview
    let finished: () -> Void
    private let result: AttributedString
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.fullMotionFilm) private var fullMotionFilm
    private var reduceMotion:Bool { reduced && !fullMotionFilm }
    @Environment(\.colorScheme) private var scheme
    @State private var complete = false
    @State private var start = ProcessInfo.processInfo.systemUptime

    init(item:InkPreview, finished:@escaping ()->Void) {
        self.item = item
        self.finished = finished
        var result = AttributedString(item.after)
        for span in InkDelta.ranges(from:item.before,to:item.after) where span.length > 0 {
            guard let range = Range(span,in:item.after),
                  let a = AttributedString.Index(range.lowerBound,within:result),
                  let b = AttributedString.Index(range.upperBound,within:result) else { continue }
            result[a..<b].inlinePresentationIntent = .stronglyEmphasized
        }
        self.result = result
    }

    private func render(_ text:Text) -> some View {
        text.font(.system(size:20)).lineSpacing(3)
            .frame(maxWidth:.infinity,alignment:.topLeading)
            .fixedSize(horizontal:false,vertical:true)
    }

    // Give both masks the same measured bounds, even when an edit wraps to
    // fewer lines. The two layouts never replace or resize the editor.
    private func layer(_ incoming:Bool, phase:Double) -> some View {
        ZStack(alignment:.topLeading) {
            render(Text(verbatim:item.before)).opacity(incoming ? 0 : 1)
            render(Text(result)).opacity(incoming ? 1 : 0)
        }
        .mask(InkSweepMask(phase:phase,incoming:incoming,lanes:0))
    }

    private func strokes(_ g:inout GraphicsContext, size:CGSize, time:Double, tint:Color) {
        let w = max(1,size.width-18)
        let bands = InkSweepMask.bands(size.height)
        let height = max(23,min(size.height,156))
        for lane in 0..<3 {
            let side = Double(lane-1)
            let progress = InkPreview.progress(lane,time:time)
            let appear = easeInk(time/0.16)
            let home = easeInk((time-0.75)/0.22)
            let out = 1-easeInk((time-0.87)/0.13)
            let spread = easeInk(time/0.22) * (1-home)
            let x = 9 + w*progress + side*(4.7-2.0*spread)
            let origin = height/2
            let offset = bands == 1 ? 1.1 : height/(bands == 2 ? 4.0 : 3.0)
            let y = origin + side*offset*spread
            let ink = tint.opacity(out * (lane == 1 ? 1 : 0.83) * appear)
            if progress > 0.001 && progress < 0.999 {
                var path = Path()
                let end = CGPoint(x:x-2.2,y:y+10)
                let from = CGPoint(x:max(0,end.x-55*spread),y:end.y)
                path.move(to:from)
                path.addLine(to:end)
                g.stroke(path,with:.linearGradient(Gradient(colors:[.clear,ink.opacity(0.65)]),
                           startPoint:from,endPoint:end),style:StrokeStyle(lineWidth:1.5,lineCap:.round))
            }
            inkStroke(&g,x,y+side*(1-appear)-3*sin(home * .pi),
                      (16-4*abs(side)) + 4*spread,ink,1.3*spread)
        }
    }

    var body: some View {
        ScrollView {
            InkTimeline(paused:reduceMotion || complete) { instant in
                let elapsed = max(0,instant - start)
                let t = reduceMotion || complete ? 1 : min(1,elapsed/item.sweepSeconds)
                let color = inkTint(scheme)
                ZStack(alignment:.topLeading) {
                    if t < 1 {
                        layer(false,phase:t)
                        layer(true,phase:t)
                    } else { render(Text(result)) }
                }
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("Suggested edit").accessibilityValue(item.after)
                .overlay {
                    if t < 1 {
                        Canvas { g, size in strokes(&g,size:size,time:t,tint:color) }
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.top,7)
            }
        }
        .task {
            if !reduceMotion {
                do { try await Task.sleep(for:.seconds(item.sweepSeconds),tolerance:.milliseconds(1)) }
                catch { return }
            }
            if !Task.isCancelled {
                complete = true
                if !reduceMotion { await Task.yield() }
                if !Task.isCancelled { finished() }
            }
        }
    }
}
