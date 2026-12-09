import SwiftUI

/// Knows where a scrolling list is (offset, sizes) and can move it to an exact offset. The list reports into it; the loop selection
/// (autoscroll while dragging) and the scroll handle drive it.
final class ScrollDriver: ObservableObject {
    @Published var offsetY: CGFloat = 0
    var contentHeight: CGFloat = 0
    var containerHeight: CGFloat = 0
    var scrollTo: ((CGFloat) -> Void)?

    var maxOffset: CGFloat { max(0, contentHeight - containerHeight) }

    /// Scrolls to `y` (clamped to the content).
    func scroll(toY y: CGFloat) {
        let clamped = min(max(y, 0), maxOffset)
        offsetY = clamped
        scrollTo?(clamped)
    }
}

private struct ScrollMetrics: Equatable {
    var offset: CGFloat
    var content: CGFloat
    var container: CGFloat
}

/// A ScrollView that reports its geometry to a `ScrollDriver` and accepts exact scroll offsets from it.
struct TrackedScroll<Content: View>: View {
    @ObservedObject var driver: ScrollDriver
    @ViewBuilder var content: () -> Content

    @State private var position = ScrollPosition()

    var body: some View {
        ScrollView {
            content()
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
            ScrollMetrics(offset: geo.contentOffset.y + geo.contentInsets.top,
                          content: geo.contentSize.height,
                          container: geo.containerSize.height)
        } action: { _, new in
            driver.contentHeight = new.content
            driver.containerHeight = new.container
            if abs(driver.offsetY - new.offset) > 0.5 { driver.offsetY = new.offset }
        }
        .onAppear {
            driver.scrollTo = { y in position.scrollTo(y: y) }
        }
    }
}

/// A small handle on the right edge: drag it to run through the whole song quickly (like a scroll indicator you can grab).
struct ScrollHandle: View {
    @ObservedObject var driver: ScrollDriver
    private let handleHeight: CGFloat = 46

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.height - handleHeight, 1)
            let fraction = driver.maxOffset > 0 ? min(max(driver.offsetY / driver.maxOffset, 0), 1) : 0
            if driver.maxOffset > 40 {
                Capsule()
                    .fill(Theme.bronze.opacity(0.55))
                    .overlay(Capsule().stroke(Theme.cream.opacity(0.35), lineWidth: 0.5))
                    .frame(width: 18, height: handleHeight)
                    .position(x: geo.size.width - 11, y: handleHeight / 2 + travel * fraction)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("scrollHandleSpace"))
                            .onChanged { value in
                                let f = min(max((value.location.y - handleHeight / 2) / travel, 0), 1)
                                driver.scroll(toY: f * driver.maxOffset)
                            }
                    )
            }
        }
        .coordinateSpace(name: "scrollHandleSpace")
    }
}

/// Drives the autoscroll while a loop selection is being dragged near the top or bottom edge of the list.
final class LoopSelectionDriver {
    var timer: Timer?
    var anchorBar: Int?
    var lastX: CGFloat = 0
    var lastViewportY: CGFloat = 0
    var barAt: ((CGPoint) -> Int?)?
    var setDraft: ((ClosedRange<Int>?) -> Void)?
    weak var scroller: ScrollDriver?
    /// While the finger is still on the anchor bar the selection keeps this default length (the "8 bars" draft).
    var expandedEnd: Int?
    /// Latched: once the selection reached another bar, the finger is tracked exactly for the rest of the gesture.
    var moved = false

    private let edge: CGFloat = 90
    private let maxSpeed: CGFloat = 1_100        // points per second at the very edge

    func start() {
        guard timer == nil else { return }
        moved = false
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        anchorBar = nil
        expandedEnd = nil
        moved = false
    }

    private func tick() {
        guard let scroller = scroller, scroller.containerHeight > 0 else { return }
        var speed: CGFloat = 0
        if lastViewportY < edge {
            speed = -(edge - max(lastViewportY, 0)) / edge * maxSpeed
        } else if lastViewportY > scroller.containerHeight - edge {
            speed = (min(lastViewportY, scroller.containerHeight) - (scroller.containerHeight - edge)) / edge * maxSpeed
        }
        guard speed != 0 else { return }
        let before = scroller.offsetY
        scroller.scroll(toY: before + speed / 30.0)
        if scroller.offsetY != before { updateDraft() }
    }

    /// The finger has not moved but the content has: look at the bar under it again.
    func updateDraft() {
        guard let scroller = scroller, let a = anchorBar,
              let b = barAt?(CGPoint(x: lastX, y: lastViewportY + scroller.offsetY)) else { return }
        applyDraft(a: a, b: b)
    }

    /// The shared draft rule: while the finger is on the anchor bar the selection keeps the default length; once it
    /// reaches another bar it tracks the finger exactly (latched for the gesture).
    func applyDraft(a: Int, b: Int) {
        if !moved {
            if b == a {
                if let e = expandedEnd { setDraft?(a...e) }
                return
            }
            moved = true
        }
        setDraft?(min(a, b)...max(a, b))
    }
}
