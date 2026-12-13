import AppKit
import SwiftUI

// One approved suggestion and one stable origin. The editor underneath still
// contains the exact original, including its Unicode and whitespace.
struct PadSweep: View {
    let item: InkPreview
    let finished: () -> Void
    private let result: AttributedString
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private func strokes(_ g:inout GraphicsContext, size:CGSize, time:Double, tint:Color) {
        let w = max(1,size.width-18)
        let height = max(22,min(size.height,CGFloat(item.lines)*26))
        for lane in 0..<3 {
            let side = Double(lane-1)
            let progress = InkPreview.progress(lane,time:time)
            let appear = easeInk(time/0.16)
            let home = easeInk((time-0.75)/0.22)
            let out = 1-easeInk((time-0.87)/0.13)
            let spread = sin(.pi*progress)
            let x = 9 + w*progress + side*(4.7-2.0*spread)
            let y = 11.5 + (height-23)*0.5*appear + side*min(24,(height-23)*0.48)*spread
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
            TimelineView(.animation(minimumInterval:1/120,paused:reduceMotion || complete)) { _ in
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let t = reduceMotion || complete ? 1 : min(1,elapsed/InkPreview.sweepSeconds)
                let color = inkTint(scheme)
                ZStack(alignment:.topLeading) {
                    if t < 1 {
                        render(Text(verbatim:item.before))
                            .mask(InkSweepMask(phase:t,incoming:false,lanes:1))
                            .accessibilityHidden(true)
                    }
                    render(Text(result))
                        .mask(InkSweepMask(phase:t,incoming:true,lanes:1))
                        .accessibilityLabel("Suggested edit").accessibilityValue(item.after)
                }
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
                do { try await Task.sleep(for:.seconds(InkPreview.sweepSeconds)) }
                catch { return }
            }
            if !Task.isCancelled { complete = true; finished() }
        }
    }
}
