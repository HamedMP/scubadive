import SwiftUI

struct OceanBackdrop: View {
    private static let surface = Bundle.main.url(forResource: "Ocean", withExtension: "jpg")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        GeometryReader { area in
            let depth = Color(red: 0.005, green: 0.055, blue: 0.12)
            ZStack {
                depth
                if let image = Self.surface {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: area.size.width, height: area.size.height, alignment: .top)
                        .clipped()
                }
                LinearGradient(stops: [
                    .init(color: depth.opacity(0.32), location: 0),
                    .init(color: depth.opacity(0.22), location: 0.24),
                    .init(color: depth.opacity(0.56), location: 0.54),
                    .init(color: depth.opacity(0.32), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct OceanGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let radius: CGFloat
    let sidebar: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if reduceTransparency {
            content.background(Color(red: 0.035, green: 0.16, blue: 0.22), in: shape)
        } else {
            content.background {
                let tint = shape.fill(Color(red: 0.01, green: 0.09, blue: 0.15)
                    .opacity(sidebar ? 0.29 : 0.54))
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    // Keep the glass on the backing layer so controls retain their contrast.
                    Color.clear.glassEffect(.clear, in: shape).overlay(tint)
                } else {
                    tint.background(.ultraThinMaterial, in: shape)
                }
                #else
                tint.background(.ultraThinMaterial, in: shape)
                #endif
            }
        }
    }
}

extension View {
    func oceanGlass(_ radius: CGFloat = 22, sidebar: Bool = false) -> some View {
        modifier(OceanGlass(radius: radius, sidebar: sidebar))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.8).allowsHitTesting(false))
    }
}
