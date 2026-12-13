import SwiftUI
import Foundation

/// A short history of smoothed, normalized levels, confined to the main actor.
/// The callback never stores PCM, schedules work or invalidates the whole panel.
@MainActor final class ProseMeter {
    private var history: [(time: TimeInterval, value: Double)] = []

    func clear() { history.removeAll(keepingCapacity: true) }

    func receive(_ raw: Double, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // The recognizers supply -60…0 dBFS. Ignore the bottom 9 dB, saturate at -12 dB.
        let input = raw.isFinite ? min(1, max(0, (raw - 0.15) / 0.65)) : 0
        let gap = now - (history.last?.time ?? (now - 0.04))
        if gap > 0.32 || gap < 0 { clear() }
        let previous = history.last?.value ?? 0
        let duration = input > previous ? 0.024 : 0.095
        let value = previous + (input - previous) * (1 - exp(-max(0.001, gap) / duration))
        history.append((now, value < 0.006 ? 0 : value))
        history.removeAll { now - $0.time > 0.40 }
        if history.count > 64 { history.removeFirst(history.count - 64) }
    }

    func levels(at now: TimeInterval) -> [Double] {
        // The same syllable reaches each stroke in turn, independent of tap cadence.
        [0.0, 0.055, 0.110].map { offset in
            let target = now - offset
            guard let i = history.lastIndex(where: { $0.time <= target }) else { return 0 }
            let sample = history[i]
            let age = target - sample.time
            if i + 1 < history.count {
                let next = history[i + 1]
                let interval = next.time - sample.time
                if interval > 0 && interval < 0.14 {
                    return sample.value + (next.value - sample.value) * age / interval
                }
            }
            // No stale loud pose after a stalled device.
            return sample.value * max(0, 1 - max(0, age - 0.10) / 0.20)
        }
    }
}

/// Everything is in 100-unit tile coordinates. The strokes share a fixed
/// inclination and travel along their axes. Only the center stroke writes.
struct ProseMark: View {
    enum Mode {
        case ready
        case listening(ProseMeter)
        case writing(since: TimeInterval)
    }
    var mode: Mode = .ready
    var size: CGFloat = 42
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let blue = Color(red: 68/255, green: 87/255, blue: 196/255)
    private static let pale = Color(red: 0.83, green: 0.88, blue: 1)

    private var isStill: Bool {
        if case .ready = mode { return true }
        return reduceMotion
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isStill)) { _ in
            let frame = snapshot(at: ProcessInfo.processInfo.systemUptime)
            Canvas { context, area in
                context.scaleBy(x: area.width / 100, y: area.height / 100)
                frame.draw(in: &context)
            }
        }
        .frame(width: size, height: size)
        .background(Self.blue, in: RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
        .accessibilityHidden(true)
    }

    @MainActor private func snapshot(at now: TimeInterval) -> Frame {
        switch mode {
        case .ready: return Frame()
        case .listening(let meter):
            return .listening(reduceMotion ? [0.22, 0.65, 0.22] : meter.levels(at: now))
        case .writing(let start):
            return .writing(reduceMotion ? 1.14 : max(0, now - start))
        }
    }

    struct Frame {
        struct Stroke {
            var axis: Double // x where the line crosses y = 50
            var top: Double
            var bottom: Double
            var nib: Double = 0
        }
        static let slope = 0.315
        var strokes = [35.0, 50, 65].map { Stroke(axis: $0, top: 23.3, bottom: 76.7) }
        var ink = Path()
        var opacity = 0.0

        static func listening(_ levels: [Double]) -> Self {
            var frame = Self()
            for i in 0..<3 {
                let level = levels[i]
                let offset = Double(i - 1) * 5 * level
                let reach = (i == 1 ? 14.0 : 8.0) * level
                frame.strokes[i].top += offset - reach
                frame.strokes[i].bottom += offset + reach
            }
            return frame
        }

        // An open, single-stroke signature that stays legible at 40 points.
        // The tip and ink use the same sampled cubic, even around the return loop.
        private static let signature: [SIMD2<Double>] = {
            let knots: [SIMD2<Double>] = [
                [25, 81], [34, 81], [46, 71], [44, 69],
                [41, 65], [31, 83], [44, 82],
                [50, 82], [56, 77], [60, 77]
            ]
            var points = [knots[0]]
            for n in [0, 3, 6] {
                for i in 1...24 {
                    let t = Double(i) / 24, u = 1 - t
                    let first = knots[n] * (u*u*u) + knots[n+1] * (3*u*u*t)
                    let last = knots[n+2] * (3*u*t*t) + knots[n+3] * (t*t*t)
                    points.append(first + last)
                }
            }
            return points
        }()

        static func writing(_ elapsed: TimeInterval) -> Self {
            let t = elapsed.truncatingRemainder(dividingBy: 2.2)
            func ease(_ start: Double, _ end: Double) -> Double {
                let v = min(1, max(0, (t - start) / (end - start)))
                return v*v*(3 - 2*v)
            }
            let enter = ease(0, 0.25), leave = ease(1.28, 1.93)
            let active = enter * (1 - leave)
            let lift = 6 * sin(.pi * enter) + 12 * sin(.pi * leave)
            let position = ease(0.25, 1.23) * Double(signature.count - 1)
            let i = Int(position)
            let delta = signature[min(i+1, signature.count-1)] - signature[i]
            let tip = signature[i] + delta * (position - Double(i))
            var frame = Self()
            if position > 0 {
                frame.ink.move(to: CGPoint(x: signature[0].x, y: signature[0].y))
                for point in signature.prefix(i+1).dropFirst() {
                    frame.ink.addLine(to: CGPoint(x: point.x, y: point.y))
                }
                frame.ink.addLine(to: CGPoint(x: tip.x, y: tip.y))
                frame.opacity = 1 - ease(1.45, 1.70)
            }
            let axis = 50 + (tip.x + slope * (tip.y - 50) - 50) * active
            for j in 0..<3 {
                let side = Double(j - 1)
                frame.strokes[j] = Stroke(
                    axis: axis + side * (15 - 3 * active),
                    top: 23.3 + (j == 1 ? -3 : 1) * active - lift,
                    bottom: 76.7 + (j == 1 ? tip.y - 76.7 : -17) * active - lift,
                    nib: j == 1 ? 7 * active : 0
                )
            }
            return frame
        }

        func draw(in context: inout GraphicsContext) {
            if opacity > 0 {
                context.stroke(ink, with: .color(.white.opacity(opacity)),
                               style: StrokeStyle(lineWidth: 2.45, lineCap: .round, lineJoin: .round))
            }
            for stroke in strokes {
                func point(_ dx: Double, _ y: Double) -> CGPoint {
                    CGPoint(x: stroke.axis + (50 - y) * Self.slope + dx, y: y)
                }
                let base = stroke.bottom - stroke.nib
                var path = Path()
                path.move(to: point(-3.65, stroke.top))
                path.addLine(to: point(3.65, stroke.top))
                path.addLine(to: point(3.65, base))
                path.addLine(to: point(0, stroke.bottom))
                path.addLine(to: point(-3.65, base))
                path.closeSubpath()
                context.fill(path, with: .linearGradient(Gradient(colors: [.white, ProseMark.pale]),
                                                         startPoint: point(0, stroke.top),
                                                         endPoint: point(0, stroke.bottom)))
            }
        }
    }
}
