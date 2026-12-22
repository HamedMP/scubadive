
// Appended only to the offscreen Mac preview build.
extension LiveDesktop {
    static func renderPointerSamples() throws {
        let pointer = Pointer.make()
        defer { pointer.close() }
        precondition(pointer.ignoresMouseEvents && !pointer.canBecomeKey && !pointer.canBecomeMain)
        pointer.setFrameOrigin(NSPoint(x: -100000, y: -100000))
        pointer.orderFrontRegardless()
        precondition(pointer.isVisible)
        do {
            try pointer.withoutOverlay {
                precondition(!pointer.isVisible)
                throw TargetChanged(reason: "test")
            }
        } catch is TargetChanged {}
        precondition(pointer.isVisible)
        pointer.orderOut(nil)
        pointer.withoutOverlay { precondition(!pointer.isVisible) }
        precondition(!pointer.isVisible)
        print("PASS cursor panel excluded during target validation and restored after rejection")
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 120)
        let start = CGPoint(x: 10, y: 25), end = CGPoint(x: 200, y: 95)
        var previous = start
        for frame in 0...120 {
            let pt = Pointer.glide(from: start, to: end, fraction: CGFloat(frame) / 120)
            precondition(pt.x >= previous.x && pt.y >= previous.y && pt.x <= end.x && pt.y <= end.y)
            previous = pt
        }
        precondition(previous == end)
        for (name, action, white) in [("light", "Moving window", 0.96), ("dark", "Right click", 0.13)] {
            pointer.setAction(action)
            pointer.layoutPointer(CGPoint(x: 150, y: 60), in: bounds)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 240,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
            context.scaleBy(x: 2, y: 2)
            context.setFillColor(NSColor(white: white, alpha: 1).cgColor)
            context.fill(bounds)
            pointer.contentView!.layer!.render(in: context)
            try rep.representation(using: .png, properties: [:])!.write(to:
                URL(fileURLWithPath: "target/previews/pointer-\(name).png"))
        }
        print("PASS cursor motion, endpoints and non-interactive preview")
    }
}
