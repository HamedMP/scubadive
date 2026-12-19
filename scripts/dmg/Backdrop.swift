// Render a Finder background at both backing scales. Only the separate
// placement proof includes icons and text. Finder supplies those at runtime.
import AppKit

let resources = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let ocean = NSImage(contentsOf: resources.appendingPathComponent("Ocean.jpg"))!
let size = NSSize(width: 610, height: 344)
let canvas = NSRect(origin: .zero, size: size)
func tint(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func drawBackdrop() {
    tint(0xebfcfc).setFill()
    canvas.fill()
    ocean.draw(in: CGRect(x: 0, y: -82, width: 610, height: 426), from: .zero, operation: .sourceOver, fraction: 0.62)
    let water = NSGradient(colors: [tint(0xf7fbff), tint(0xe4f8fa, 0.98), tint(0xc9f9f9, 0.88), tint(0xb9ffff, 0.37)])!
    water.draw(in: canvas, angle: 90)

    // Specular highlights on a few small air bubbles.
    for (x,y,r) in [(86,246,7), (101,262,3), (462,252,4), (488,270,9), (499,289,3)] {
        let bounds = NSRect(x:x-r, y:y-r, width:2*r, height:2*r)
        let circle = NSBezierPath(ovalIn: bounds)
        NSGradient(starting: tint(0xffffff,0.65), ending: tint(0x1c98ac,0.12))!.draw(in: circle, angle: 80)
        tint(0xffffff,0.8).setStroke()
        circle.lineWidth = 0.8
        circle.stroke()
        tint(0xffffff).setFill()
        NSBezierPath(ovalIn: CGRect(x:bounds.minX + bounds.width*0.22, y:bounds.midY + bounds.height*0.17,
                                     width:bounds.width*0.25, height:bounds.height*0.13)).fill()
    }

    // One ascending wake, growing from small dots into a solid arrow.
    let teal = 0x008a96
    for (index, point) in [NSPoint(x:196,y:140), NSPoint(x:211,y:141), NSPoint(x:226,y:143),
                           NSPoint(x:241,y:146), NSPoint(x:256,y:150), NSPoint(x:271,y:155), NSPoint(x:283,y:161)].enumerated() {
        tint(teal, 0.24 + CGFloat(index)*0.13).setFill()
        NSBezierPath(ovalIn: CGRect(x:point.x-3.5, y:point.y-3.5, width:7, height:7)).fill()
    }
    let path = NSBezierPath()
    path.lineCapStyle = .round
    path.lineWidth = 6.5
    path.move(to: NSPoint(x:307,y:174))
    path.curve(to: NSPoint(x:336,y:231), controlPoint1: NSPoint(x:326,y:188), controlPoint2: NSPoint(x:346,y:205))
    path.move(to: NSPoint(x:291,y:261))
    path.curve(to: NSPoint(x:257,y:226), controlPoint1: NSPoint(x:270,y:259), controlPoint2: NSPoint(x:257,y:244))
    path.setLineDash([6,10], count: 2, phase: 0)
    tint(teal).setStroke()
    path.stroke()

    let arrow = NSBezierPath()
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 6.5
    arrow.move(to: NSPoint(x:256,y:212))
    arrow.curve(to: NSPoint(x:408,y:142), controlPoint1: NSPoint(x:257,y:166), controlPoint2: NSPoint(x:348,y:139))
    arrow.move(to: NSPoint(x:394,y:155))
    arrow.line(to: NSPoint(x:410,y:142))
    arrow.line(to: NSPoint(x:395,y:128))
    arrow.stroke()

    // A diver at the crest, drawn with the Scubadive mask silhouette.
    NSGraphicsContext.saveGraphicsState()
    let turn = NSAffineTransform()
    turn.translateX(by: 319, yBy: 255)
    turn.rotate(byDegrees: -19)
    turn.concat()
    let mask = NSBezierPath()
    mask.move(to: NSPoint(x:0,y:11))
    mask.curve(to:NSPoint(x:-17,y:-2), controlPoint1:NSPoint(x:-13,y:11), controlPoint2:NSPoint(x:-17,y:8))
    mask.curve(to:NSPoint(x:-9,y:-11), controlPoint1:NSPoint(x:-17,y:-8), controlPoint2:NSPoint(x:-14,y:-11))
    mask.curve(to:NSPoint(x:0,y:-5), controlPoint1:NSPoint(x:-3,y:-11), controlPoint2:NSPoint(x:-4,y:-5))
    mask.curve(to:NSPoint(x:9,y:-11), controlPoint1:NSPoint(x:4,y:-5), controlPoint2:NSPoint(x:3,y:-11))
    mask.curve(to:NSPoint(x:17,y:-2), controlPoint1:NSPoint(x:14,y:-11), controlPoint2:NSPoint(x:17,y:-8))
    mask.curve(to:NSPoint(x:0,y:11), controlPoint1:NSPoint(x:17,y:8), controlPoint2:NSPoint(x:13,y:11))
    mask.close()
    NSGradient(starting: tint(0x003948), ending: tint(0x0097ad))!.draw(in: mask, angle: 90)
    tint(0x98fff0).setStroke()
    mask.lineWidth = 2.8
    mask.stroke()
    let shine = NSBezierPath()
    shine.move(to:NSPoint(x:-11,y:1))
    shine.curve(to:NSPoint(x:-6,y:6), controlPoint1:NSPoint(x:-11,y:4), controlPoint2:NSPoint(x:-10,y:6))
    shine.lineWidth = 2.5
    shine.lineCapStyle = .round
    shine.stroke()
    NSGraphicsContext.restoreGraphicsState()
}

func render(_ name: String, scale: Int, proof: Bool = false) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width)*scale,
        pixelsHigh: Int(size.height)*scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawBackdrop()
    if proof {
        let icon = NSWorkspace.shared.icon(forFile: resources.deletingLastPathComponent().deletingLastPathComponent().path)
        let folder = NSWorkspace.shared.icon(forFile: "/Applications")
        for (center, picture, label) in [(124, icon, "Scubadive.app"), (486, folder, "Applications")] {
            picture.draw(in: NSRect(x:center-60, y:86, width:120, height:120))
            let title = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 15),
                                                                         .foregroundColor: tint(0x142b31)])
            title.draw(at:NSPoint(x:CGFloat(center) - title.size().width/2, y:60))
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
try render("water.png", scale: 1)
try render("water@2x.png", scale: 2)
try render("layout.png", scale: 2, proof: true)
