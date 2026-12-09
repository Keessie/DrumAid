import SwiftUI

/// The frames of the bar rows in the grid list, in the list's own coordinate space (so they stay valid while it scrolls).
struct BarFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Section repeat selection: press and hold ANYWHERE on a bar - the default range of `LoopSelection.defaultBars` bars is
/// highlighted right away - then drag over the bars to adjust it; it snaps to whole bars and the list scrolls by itself when
/// the finger nears the top or bottom edge. Releasing sets the loop (and switches it on); a press released without dragging
/// keeps the default range. While you drag, `draft` shows the selection.
/// `barAt` converts a point in `space` (the coordinate space of the scrolling content) to a bar index; `barCount` clamps the
/// default range near the end of the song.
struct LoopSelectionModifier: ViewModifier {
    let space: String
    let barAt: (CGPoint) -> Int?
    let barCount: Int
    let scroller: ScrollDriver
    @Binding var draft: ClosedRange<Int>?
    let onCommit: (ClosedRange<Int>) -> Void

    @State private var driver = LoopSelectionDriver()
    @State private var began = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(space)))
                .onChanged { value in
                    guard case .second(true, let drag?) = value,
                          let a = barAt(drag.startLocation), let b = barAt(drag.location) else { return }
                    if !began {
                        began = true
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        driver.barAt = barAt
                        driver.setDraft = { draft = $0 }
                        driver.scroller = scroller
                        driver.anchorBar = a
                        driver.expandedEnd = LoopSelectionModifier.defaultEnd(anchor: a, barCount: barCount)
                        driver.start()
                    }
                    driver.lastX = drag.location.x
                    driver.lastViewportY = drag.location.y - scroller.offsetY
                    driver.applyDraft(a: a, b: b)
                }
                .onEnded { value in
                    let wasBegan = began
                    began = false
                    let anchor = driver.anchorBar
                    let expandedEnd = driver.expandedEnd
                    let moved = driver.moved
                    let lastPoint = CGPoint(x: driver.lastX, y: driver.lastViewportY + scroller.offsetY)
                    driver.stop()
                    draft = nil
                    guard case .second(true, let drag?) = value else { return }
                    // the end bar is where the finger is now in the (possibly autoscrolled) content
                    let end = wasBegan ? (barAt(lastPoint) ?? anchor) : barAt(drag.location)
                    guard let a = anchor ?? barAt(drag.startLocation) else { return }
                    // never left the anchor bar? then commit the default length, not a single bar
                    let b = moved ? (end ?? a) : (expandedEnd ?? end ?? a)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onCommit(min(a, b)...max(a, b))
                }
        )
    }

    /// The end of the default selection: `LoopSelection.defaultBars` bars starting at the pressed bar, clamped to the song.
    static func defaultEnd(anchor: Int, barCount: Int) -> Int {
        max(min(anchor + LoopSelection.defaultBars - 1, max(barCount - 1, anchor)), anchor)
    }
}

/// A section repeat starts at this many bars from the pressed bar; dragging adjusts from there.
enum LoopSelection {
    static let defaultBars = 8
}

extension View {
    func loopSelection(space: String, barAt: @escaping (CGPoint) -> Int?, barCount: Int, scroller: ScrollDriver,
                       draft: Binding<ClosedRange<Int>?>, onCommit: @escaping (ClosedRange<Int>) -> Void) -> some View {
        modifier(LoopSelectionModifier(space: space, barAt: barAt, barCount: barCount, scroller: scroller,
                                       draft: draft, onCommit: onCommit))
    }
}

/// How a bar is shaded for the loop: nothing, the saved loop (on or off), or the selection being dragged.
enum LoopShade: Equatable {
    case none, saved(enabled: Bool), draft
}

/// "Loop bars 5-8" chip with an on/off tap and a clear button while a loop region exists; before that a one-line hint.
struct LoopChip: View {
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        if let loop = engine.loop {
            let first = engine.barNumber(forIndex: loop.startBar)
            let last = engine.barNumber(forIndex: loop.endBar)
            HStack(spacing: 8) {
                Button {
                    engine.toggleLoop()
                } label: {
                    Label(first == last ? "Loop bar \(first)" : "Loop bars \(first)-\(last)", systemImage: "repeat")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(engine.loopEnabled ? Color.green : Theme.chrome)
                }
                .buttonStyle(.plain)
                Button {
                    engine.clearLoop()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.chrome)
                }
                .buttonStyle(.plain)
                Spacer()
                Text(engine.loopEnabled ? "on" : "off")
                    .font(.caption2)
                    .foregroundStyle(Theme.chrome)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
        } else {
            HStack(spacing: 6) {
                Image(systemName: "repeat")
                    .font(.system(size: 12, weight: .semibold))
                Text("Loop: press and hold a bar (\(LoopSelection.defaultBars) bars), drag to adjust")
                    .font(.caption2)
                Spacer()
            }
            .foregroundStyle(Color.green.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.08)))
        }
    }
}
