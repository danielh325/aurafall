import SwiftUI

/// Colors sampled from the logo (glossy coral cursor under a halo, deep orange edges, cream highlights).
enum Brand {
    static let coral = Color(hex: "#FF8A5C") ?? .orange
    static let peach = Color(hex: "#FFC2A1") ?? .orange
    static let ember = Color(hex: "#D9480F") ?? .orange
    static let cream = Color(hex: "#FFF1D6") ?? .white
}

/// Aurafall's mark: a glossy coral cursor falling from its halo. Pulses and glows while working.
struct LogoMark: View {
    var size: CGFloat = 28
    var animating = false
    @State private var pulse = false

    var body: some View {
        Group {
            if let image = AppIcon.logo {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "cursorarrow.rays").resizable().aspectRatio(contentMode: .fit).foregroundStyle(Brand.coral)
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(animating && pulse ? 1.08 : 1)
        .shadow(color: Brand.coral.opacity(animating ? 0.7 : 0), radius: animating ? 8 : 0)
        .onAppear { if animating { start() } }
        .onChange(of: animating) { _, on in on ? start() : (pulse = false) }
    }

    private func start() {
        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
    }
}

@MainActor
enum AppIcon {
    /// Bundled Contents/Resources/Logo.png; falls back to the repo copy for `swift run` / tests.
    static let logo: NSImage? = {
        if let url = Bundle.main.url(forResource: "Logo", withExtension: "png"), let img = NSImage(contentsOf: url) { return img }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Assets/Logo.png")
        return NSImage(contentsOf: repo.standardizedFileURL)
    }()

    static func image(size: CGFloat = 512) -> NSImage? { logo }

    static func writePNG(to url: URL) -> Bool {
        guard let tiff = logo?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}
