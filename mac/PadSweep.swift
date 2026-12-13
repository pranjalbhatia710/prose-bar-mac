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

    var body: some View {
        // One stable Text node for the entire review. A different word count,
        // line wrap, or script direction can never mix the two drafts.
        ScrollView {
            VStack(alignment:.leading,spacing:4) {
                Text(result)
                    .font(.system(size:20)).lineSpacing(3)
                    .frame(maxWidth:.infinity,alignment:.topLeading)
                    .fixedSize(horizontal:false,vertical:true)
                    .accessibilityLabel("Suggested edit").accessibilityValue(item.after)
                InkTimeline(paused:reduceMotion || complete) { instant in
                    let elapsed = max(0,instant - start)
                    let t = reduceMotion || complete ? 1 : min(1,elapsed/item.sweepSeconds)
                    InkSignature(phase:t)
                }
            }
            .padding(.top,7)
        }
        .transaction { $0.animation = nil }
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
