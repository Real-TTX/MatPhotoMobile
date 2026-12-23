import SwiftUI
import UIKit

/// A finger drawn sideways over the tiles while photos are chosen (`DrawnSelection`): a recognizer of UIKit on the scroll view of the grid – SwiftUI's own drag
/// would take every scroll with it. It begins only sideways, and the scroll view waits for that; near the upper and the lower edge the grid runs on. Laid behind the
/// grid at its top left corner: the places it reports are those of the grid (`TileFrames`).
struct GridPan: UIViewRepresentable {
    let enabled: Bool
    /// The tile the finger is on, at the beginning and whenever it moves.
    let began: (CGPoint) -> Bool
    let moved: (CGPoint) -> Void

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.began = began
        view.moved = moved
        view.pan.isEnabled = enabled
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.leave()
    }

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        var began: (CGPoint) -> Bool = { _ in false }
        var moved: (CGPoint) -> Void = { _ in }
        lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(drawn))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.isEnabled = false
            return pan
        }()

        private weak var scroll: UIScrollView?
        private var link: CADisplayLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return stop() }
            var above = superview
            while let view = above, !(view is UIScrollView) { above = view.superview }
            guard let found = above as? UIScrollView, found !== scroll else { return }
            leave()
            scroll = found
            found.addGestureRecognizer(pan)
        }

        func leave() {
            stop()
            scroll?.removeGestureRecognizer(pan)
            scroll = nil
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan else { return true }
            let speed = pan.velocity(in: self), way = pan.translation(in: self)
            guard abs(speed.x) > abs(speed.y) else { return false }
            // (where the finger came down, not where it was noticed)
            let place = pan.location(in: self)
            return began(CGPoint(x: place.x - way.x, y: place.y - way.y))
        }

        /// The scrolling of the grid and the swipe back of the page wait until it is clear that nothing is drawn.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }

        @objc private func drawn() {
            switch pan.state {
            case .began, .changed:
                moved(pan.location(in: self))
                if link == nil {
                    let link = CADisplayLink(target: self, selector: #selector(runOn))
                    link.add(to: .main, forMode: .common)
                    self.link = link
                }
            default:
                stop()
            }
        }

        private func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func runOn(_ link: CADisplayLink) {
            guard let scroll, let window else { return stop() }
            let insets = scroll.adjustedContentInset
            let shown = scroll.convert(scroll.bounds, to: window)
            let speed = EdgeScroll.speed(at: pan.location(in: window).y, in: (shown.minY + insets.top)...max(shown.minY + insets.top, shown.maxY - insets.bottom))
            guard speed != 0 else { return }
            let top = -insets.top, bottom = max(top, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
            let next = min(max(scroll.contentOffset.y + speed * link.targetTimestamp.distance(from: link.timestamp), top), bottom)
            guard next != scroll.contentOffset.y else { return }
            scroll.contentOffset.y = next
            moved(pan.location(in: self))
        }
    }
}

private extension CFTimeInterval {
    func distance(from start: CFTimeInterval) -> CGFloat { CGFloat(self - start) }
}
