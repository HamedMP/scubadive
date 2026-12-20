import AppKit

// A valid PNG can still be invisible in SwiftUI. Check the gold bubble
// in the top half of the first screen, away from the pairing button.
let file = URL(fileURLWithPath: CommandLine.arguments[1])
guard let image = NSBitmapImageRep(data: try Data(contentsOf: file)) else {
    fatalError("Missing simulator image")
}
var gold = 0
for y in stride(from: image.pixelsHigh / 8, to: image.pixelsHigh * 2 / 5, by: 4) {
    for x in stride(from: image.pixelsWide / 3, to: image.pixelsWide * 2 / 3, by: 4) {
        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if color.redComponent > 0.9, color.greenComponent > 0.56,
            color.blueComponent < 0.52 { gold += 1 }
    }
}
precondition(gold > 12, "The iPhone avatar is missing or obscured")
