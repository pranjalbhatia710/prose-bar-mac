import AppKit
import SwiftUI

// Signal the first draw of the actual text area, independently of ink motion.
// Each review owns one instance via .id(version). A stale callback still
// has to pass the owning editor's version and target checks.
struct FirstReviewPaint: NSViewRepresentable {
    let reveal: () -> Void

    final class Marker: NSView {
        var reveal: (() -> Void)?
        private var fired = false
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect:NSRect) {
            guard !fired, !dirtyRect.isEmpty, window != nil, let reveal else { return }
            fired = true
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, window.isVisible, !isHiddenOrHasHiddenAncestor else {
                    self?.fired = false
                    return
                }
                reveal()
            }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if !fired { needsDisplay = true }
        }
    }

    func makeNSView(context:Context) -> Marker {
        let view = Marker()
        view.reveal = reveal
        return view
    }
    func updateNSView(_ view:Marker, context:Context) { view.reveal = reveal }
}

// One approved suggestion and one stable origin. The editor underneath still
// contains the exact original, including its Unicode and whitespace.
struct PadSweep: View {
    let item: InkPreview
    let caption:String
    let reveal: () -> Void
    private let result: AttributedString
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.fullMotionFilm) private var fullMotionFilm
    private var reduceMotion:Bool { reduced && !fullMotionFilm }
    @State private var complete = false
    @State private var start: TimeInterval?

    init(item:InkPreview, caption:String = "Suggested edit", reveal:@escaping ()->Void) {
        self.item = item
        self.caption = caption
        self.reveal = reveal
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
                    .accessibilityLabel(caption).accessibilityValue(item.after)
                    .background(FirstReviewPaint {
                        // On a cold window layout can cost more than the sweep.
                        // Start both approval and motion at the first visible
                        // sentence. Approval never waits for the animation.
                        if start == nil { start = ProcessInfo.processInfo.systemUptime }
                        reveal()
                    }.allowsHitTesting(false).accessibilityHidden(true))
                InkTimeline(paused:start == nil || reduceMotion || complete) { instant in
                    let elapsed = max(0,instant - (start ?? instant))
                    let t = reduceMotion || complete ? 1 : min(1,elapsed/item.sweepSeconds)
                    InkSignature(phase:t)
                }
            }
            .padding(.top,7)
        }
        .transaction { $0.animation = nil }
        .task(id:start) {
            guard start != nil else { return }
            if !reduceMotion {
                do { try await Task.sleep(for:.seconds(item.sweepSeconds),tolerance:.milliseconds(1)) }
                catch { return }
            }
            if !Task.isCancelled { complete = true }
        }
    }
}
