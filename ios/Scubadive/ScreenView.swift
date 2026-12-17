import SwiftUI

// Store only relative coordinates. Switching layouts never retains a screenshot.
@MainActor final class ScreenPosition {
    var zoom: CGFloat = 1
    var focus = CGPoint(x: 0.5, y: 0.5)
    weak var owner: UIScrollView?
}

// Display-only surface. All gestures and accessibility actions stay on the phone.
struct ScreenView: UIViewRepresentable {
    let frame: UIImage
    let position: ScreenPosition

    func makeUIView(context: Context) -> ZoomView { ZoomView(position: position) }
    func updateUIView(_ view: ZoomView, context: Context) { view.display(frame) }

    static func dismantleUIView(_ view: ZoomView, coordinator: ()) {
        view.display(nil)
    }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        private let picture = UIImageView()
        private let position: ScreenPosition
        private var previousSize = CGSize.zero
        private var fittedSize = CGSize.zero
        private var resizing = false

        init(position: ScreenPosition) {
            self.position = position
            super.init(frame: .zero)
            position.owner = self
            backgroundColor = .black
            maximumZoomScale = 6
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            delegate = self
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
            addGestureRecognizer(UITapGestureRecognizer.doubleTap(target: self, action: #selector(doubleTap(_:))))
            isAccessibilityElement = true
            accessibilityLabel = "Laptop screen"
            accessibilityTraits = [.image, .adjustable]
            accessibilityHint = "Double-tap to zoom or fit. Swipe up or down to change magnification."
        }

        required init?(coder: NSCoder) { return nil }

        func display(_ image: UIImage?) {
            guard image !== picture.image else { return }
            picture.image = image
            if image == nil, position.owner === self { position.owner = nil }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !resizing, let size = picture.image?.size, size.width > 0, size.height > 0,
                  bounds.width > 0, bounds.height > 0 else { return }
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            let fit = CGSize(width: size.width * scale, height: size.height * scale)
            // A new JPEG at the same aspect ratio must leave the gesture intact.
            guard bounds.size != previousSize || fit != fittedSize else { return }

            resizing = true
            defer { resizing = false }
            previousSize = bounds.size
            fittedSize = fit
            let focus = position.focus
            let zoom = position.zoom
            zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: fit)
            contentSize = fit
            zoomScale = zoom
            centerPicture()
            let point = CGPoint(x: focus.x * fit.width, y: focus.y * fit.height)
            let target = picture.convert(point, to: self)
            contentOffset = CGPoint(
                x: max(0, min(contentSize.width - bounds.width, target.x - bounds.width / 2)),
                y: max(0, min(contentSize.height - bounds.height, target.y - bounds.height / 2))
            )
            accessibilityValue = "\(Int(zoom * 100)) percent"
        }

        private func centerPicture() {
            picture.center = CGPoint(x: max(bounds.width, contentSize.width) / 2,
                                     y: max(bounds.height, contentSize.height) / 2)
        }

        private func remember() {
            guard position.owner === self, !resizing, previousSize == bounds.size,
                  fittedSize.width > 0, fittedSize.height > 0 else { return }
            let center = picture.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
            position.focus = CGPoint(x: min(1, max(0, center.x / fittedSize.width)),
                                     y: min(1, max(0, center.y / fittedSize.height)))
            position.zoom = min(maximumZoomScale, max(1, zoomScale))
            accessibilityValue = "\(Int(position.zoom * 100)) percent"
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidScroll(_ scrollView: UIScrollView) { remember() }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerPicture()
            remember()
        }

        @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
            let point = tap.location(in: picture)
            guard picture.bounds.contains(point) else { return }
            zoom(toScale: zoomScale > 1.01 ? 1 : 2.5, around: point)
        }

        private func zoom(toScale scale: CGFloat, around point: CGPoint? = nil) {
            let animate = !UIAccessibility.isReduceMotionEnabled
            if scale <= 1 {
                setZoomScale(1, animated: animate)
                return
            }
            let center = point ?? picture.convert(CGPoint(x: bounds.midX, y: bounds.midY), from: self)
            let width = bounds.width / scale
            let height = bounds.height / scale
            // A wide landscape image can be shorter than the portrait viewport
            // at this zoom. Keep its non-scrollable axis centered.
            let origin = CGPoint(
                x: max(0, min(fittedSize.width - width, center.x - width / 2)),
                y: max(0, min(fittedSize.height - height, center.y - height / 2))
            )
            zoom(to: CGRect(origin: origin, size: CGSize(width: width, height: height)), animated: animate)
        }

        override func accessibilityActivate() -> Bool {
            zoom(toScale: zoomScale > 1.01 ? 1 : 2.5)
            return true
        }
        override func accessibilityIncrement() { zoom(toScale: min(maximumZoomScale, zoomScale + 0.5)) }
        override func accessibilityDecrement() { zoom(toScale: max(1, zoomScale - 0.5)) }
    }
}

private extension UITapGestureRecognizer {
    static func doubleTap(target: Any, action: Selector) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer(target: target, action: action)
        tap.numberOfTapsRequired = 2
        return tap
    }
}
