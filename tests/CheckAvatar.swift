import AppKit

// A valid PNG can still be invisible in SwiftUI. Check the mint strokes
// in the top half of the first screen, away from the pairing button.
let file = URL(fileURLWithPath: CommandLine.arguments[1])
guard let image = NSBitmapImageRep(data: try Data(contentsOf: file)) else {
    fatalError("Missing simulator image")
}
var mint = 0
for y in stride(from: image.pixelsHigh / 8, to: image.pixelsHigh * 2 / 5, by: 4) {
    for x in stride(from: image.pixelsWide / 3, to: image.pixelsWide * 2 / 3, by: 4) {
        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if (0.44...0.74).contains(color.redComponent), color.greenComponent > 0.87,
            color.blueComponent > 0.77 { mint += 1 }
    }
}
precondition(mint > 40, "The iPhone avatar is missing or obscured")
