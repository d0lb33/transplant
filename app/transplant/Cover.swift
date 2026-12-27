// A game's cover: the picture a person gave it, or one drawn from its title, and the colour its page takes from it.
import SwiftUI
import UniformTypeIdentifiers

/// The colour behind a game, and the ink that can be read on it. The same rules as fieldFor in ios/Launcher.m.
struct Field: Equatable {
    var h: Double, s: Double, v: Double
    var light: Bool         // yellow and the like take black text
    static let own = Field(h: 0.46, s: 0.8, v: 0.36)

    init(h: Double, s: Double, v: Double) {
        self.h = h; self.s = s; self.v = v
        light = Field.luminance(h, s, v) > 0.36
        while !light && Field.luminance(h, s, self.v) > 0.13 { self.v *= 0.95 }     // white text, small print included, stays readable
    }

    /// The hue most of the picture's vivid parts share, or Transplant's green for a grey picture.
    init(_ image: CGImage) {
        let n = 48, bins = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = px.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { self = .own; return }
        var weight = [Double](repeating: 0, count: bins), sum = [SIMD3<Double>](repeating: .zero, count: bins)
        for i in 0..<n * n {
            let rgb = SIMD3(Double(px[4 * i]), Double(px[4 * i + 1]), Double(px[4 * i + 2])) / 255
            let (h, s, v) = Field.hsv(rgb), w = s * s * v * Double(px[4 * i + 3]) / 255, b = min(Int(h * Double(bins)), bins - 1)
            weight[b] += w; sum[b] += w * rgb
        }
        let best = weight.indices.max { weight[$0] < weight[$1] }!
        guard weight[best] >= Double(n * n) * 0.02 else { self = .own; return }
        let (h, s, v) = Field.hsv(sum[best] / weight[best])
        self.init(h: h, s: min(max(s, 0.55), 0.92), v: min(max(v, 0.34), 0.97))
    }

    var color: Color { Color(hue: h, saturation: s, brightness: v) }
    func shade(_ by: Double) -> Color { Color(hue: h, saturation: s, brightness: min(1, v * by)) }
    var ink: Color { light ? .black : .white }
    var scheme: ColorScheme { light ? .light : .dark }

    private static func hsv(_ c: SIMD3<Double>) -> (Double, Double, Double) {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        NSColor(deviceRed: c.x, green: c.y, blue: c.z, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        return (h, s, v)
    }
    private static func luminance(_ h: Double, _ s: Double, _ v: Double) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        NSColor(deviceHue: h, saturation: s, brightness: v, alpha: 1).getRed(&r, green: &g, blue: &b, alpha: nil)
        let l = [r, g, b].map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
    }
}

struct Cover {
    var image: CGImage, field: Field
    init?(_ data: Data) {
        guard let image = Cover.read(data, 1000) else { return nil }
        self.image = image; field = Field(image)
    }

    private static func read(_ data: Data, _ side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
    /// Any picture as a JPEG that the build takes, without the location and other notes a photo can carry.
    static func jpeg(_ data: Data) -> Data? {
        guard let image = read(data, 1800),
              let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        c.setFillColor(.white); c.fill(all); c.draw(image, in: all)
        let out = NSMutableData()
        guard let flat = c.makeImage(), let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, flat, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }

    /// The picture on the clipboard, or that of a file copied in Finder.
    static func pasted() -> Data? {
        let board = NSPasteboard.general
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first { return try? Data(contentsOf: url) }
        return board.data(forType: .png) ?? board.data(forType: .tiff) ?? NSImage(pasteboard: board)?.tiffRepresentation
    }
}

/// A cover drawn from the title, always the same for the same title.
struct DrawnCover: View {
    var title: String
    private var seed: UInt64 { title.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } }
    private static let hues: [(Double, Double, Double)] = [(0.46, 0.80, 0.42), (0.60, 0.72, 0.62), (0.03, 0.74, 0.70), (0.76, 0.52, 0.56), (0.93, 0.66, 0.60),
                                                          (0.53, 0.78, 0.50), (0.09, 0.78, 0.66), (0.67, 0.58, 0.60), (0.36, 0.60, 0.44)]
    static func field(_ title: String) -> Field {
        let (h, s, v) = hues[Int(DrawnCover(title: title).seed >> 7 % UInt64(hues.count))]
        return Field(h: h, s: s, v: v)
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, field = DrawnCover.field(title)
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [field.shade(0.62), field.shade(1.15)], startPoint: .top, endPoint: .bottom)
                Canvas { c, size in draw(c, size, field) }
                Text(title).font(.system(size: fit(w), weight: .black).width(.expanded)).lineSpacing(-w * 0.01)
                    .foregroundStyle(.white).lineLimit(4).minimumScaleFactor(0.7).padding(w * 0.08)
            }
        }
        .aspectRatio(2 / 3, contentMode: .fit)
    }

    /// As large as the longest word allows, so no word is broken.
    private func fit(_ w: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 100, weight: .black, width: .expanded)
        let longest = title.split(separator: " ").map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 1
        return max(1, min(w * 0.15, w * 0.77 / longest * 100))
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize, _ field: Field) {
        let w = size.width, h = size.height
        let bright = Color(hue: (field.h + 0.06).truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 0.98), deep = field.shade(0.42)
        let turn = Double(seed >> 20 % 100) / 100
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
        func ridge(_ base: CGFloat, _ height: CGFloat, _ steps: Int, _ k: UInt64) -> Path {
            Path { p in
                p.move(to: CGPoint(x: 0, y: h))
                for i in 0...steps { p.addLine(to: CGPoint(x: w * CGFloat(i) / CGFloat(steps), y: base - height * CGFloat((seed >> (UInt64(i) * 5 + k)) % 32) / 32)) }
                p.addLine(to: CGPoint(x: w, y: h)); p.closeSubpath()
            }
        }
        switch seed >> 40 % 5 {
        case 0:     // a low sun behind ridges
            c.fill(circle(w * (0.35 + 0.35 * turn), h * 0.62, w * 0.27), with: .color(bright))
            c.fill(ridge(h * 0.76, h * 0.14, 6, 0), with: .color(field.shade(0.8)))
            c.fill(ridge(h * 0.90, h * 0.14, 4, 11), with: .color(deep))
        case 1:     // rings on water
            for i in stride(from: 7, through: 1, by: -1) {
                c.fill(circle(w * (0.2 + 0.6 * turn), h, w * 0.15 * CGFloat(i)), with: .color(i % 2 == 0 ? deep.opacity(0.75) : bright.opacity(0.18 + 0.09 * Double(8 - i))))
            }
        case 2:     // a road
            c.fill(circle(w * 0.5, h * 0.60, w * 0.2), with: .color(bright.opacity(0.9)))
            c.fill(Path(CGRect(x: 0, y: h * 0.60, width: w, height: h * 0.4)), with: .color(deep))
            for i in -4...4 {
                c.fill(Path { p in
                    let x = w * (0.5 + CGFloat(i) * 0.36)
                    p.move(to: CGPoint(x: w * 0.5, y: h * 0.60)); p.addLine(to: CGPoint(x: x - w * 0.035, y: h)); p.addLine(to: CGPoint(x: x + w * 0.035, y: h)); p.closeSubpath()
                }, with: .color(bright.opacity(0.55)))
            }
        case 3:     // a town at night
            for i in 0..<7 {
                let top = h * (0.52 + 0.3 * CGFloat((seed >> UInt64(i * 6)) % 16) / 16), x = w * CGFloat(i) / 7
                c.fill(Path(CGRect(x: x, y: top, width: w / 7 + 1, height: h)), with: .color(i % 2 == 0 ? deep : field.shade(0.55)))
                for row in 0..<9 where (seed >> UInt64(i * 5 + row * 3)) & 3 == 1 {
                    c.fill(Path(CGRect(x: x + w * 0.045, y: top + h * 0.03 + CGFloat(row) * h * 0.045, width: w * 0.05, height: h * 0.022)), with: .color(bright))
                }
            }
        default:    // waves
            c.fill(circle(w * (0.25 + 0.5 * turn), h * 0.52, w * 0.13), with: .color(bright))
            for i in 0..<5 {
                let base = h * (0.60 + 0.09 * CGFloat(i))
                c.fill(Path { p in
                    p.move(to: CGPoint(x: 0, y: h))
                    for k in 0...40 { p.addLine(to: CGPoint(x: w * CGFloat(k) / 40, y: base + h * 0.022 * sin(Double(k) / 40 * 9 + Double(i) * 1.7 + turn * 6))) }
                    p.addLine(to: CGPoint(x: w, y: h)); p.closeSubpath()
                }, with: .color(field.shade(1.1 - 0.17 * Double(i))))
            }
        }
    }
}

/// The picture alone, or the one drawn from the title.
struct CoverArt: View {
    var port: Port
    var body: some View {
        if let cover = port.cover { Image(decorative: cover.image, scale: 1).resizable().interpolation(.high).scaledToFill() }
        else { DrawnCover(title: port.title) }
    }
}

/// The game's cover at 2:3, whichever it has. A picture of another shape is cut at its longer sides.
struct CoverView: View {
    var port: Port, radius: CGFloat = 10
    var body: some View {
        Color.clear.aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                CoverArt(port: port)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
            .accessibilityElement()
            .accessibilityLabel("Cover of \(port.title)")
            .accessibilityAddTraits(.isImage)
    }
}

extension Port { var field: Field { cover?.field ?? DrawnCover.field(title) } }

/// Takes a picture dropped on a game's cover. A folder dropped there is a game to add, as anywhere in the window.
struct CoverDrop: ViewModifier {
    var port: Port, radius: CGFloat = 10
    @State private var over = false
    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL, .image], isTargeted: $over) { items in
                guard let item = items.first else { return false }
                if item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    _ = item.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        Task { @MainActor in
                            if url.hasDirectoryPath || ["zip", "dmg", "app"].contains(url.pathExtension.lowercased()) { await Delegate.library.add(url) } else { port.setCover(try? Data(contentsOf: url)) }
                        }
                    }
                } else {
                    item.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in Task { @MainActor in port.setCover(data) } }
                }
                return true
            }
            .overlay { if over { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.tint, lineWidth: 4) } }
    }
}

/// What can be done with a cover, for its button, the game's context menu and the menu bar.
struct CoverCommands: View {
    var port: Port
    var body: some View {
        Button("Choose Cover…") { port.chooseCover() }
        Button("Paste Cover") { port.pasteCover() }
        Button("Remove Cover") { port.removeCover() }.disabled(port.cover == nil)
        Divider()
        Button("Find a Cover Online (Not Ready Yet)") {}.disabled(true)
    }
}
