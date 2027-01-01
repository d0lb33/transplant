// The picture behind the icons of the installer's window: art <output.tiff> [notarized]. Its colours let both black and white names be read,
// because Finder picks one or the other. The words are at the top: Finder's own bars, if someone has them on, cover the lower part.
import AppKit
import SwiftUI

struct Art: View {
    static let size = CGSize(width: 640, height: 420)
    /// Without Apple's check, macOS stops the first start.
    static let more = CommandLine.arguments.contains("notarized") ? "Then open it from there. You can eject this window’s disk afterward."
        : "Then open it from there. The first time, macOS says it could not check it. Press Done,\nthen choose Open Anyway in System Settings > Privacy & Security."
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: Color(red: 0.72, green: 0.17, blue: 0.42), location: 0), .init(color: Color(red: 0.90, green: 0.33, blue: 0.42), location: 0.55), .init(color: Color(red: 0.95, green: 0.47, blue: 0.38), location: 1)], startPoint: .top, endPoint: .bottom)
            Circle().fill(LinearGradient(colors: [Color(red: 1, green: 0.91, blue: 0.62), Color(red: 1, green: 0.70, blue: 0.40)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.1)))
                .frame(width: 1500, height: 1500).position(x: 320, y: 322 + 750)
            Text("Drag Transplant to Applications").font(.system(size: 25, weight: .black).width(.expanded)).foregroundStyle(.white).frame(width: 640).position(x: 320, y: 40)
            Path { p in
                p.move(to: CGPoint(x: 262, y: 204)); p.addQuadCurve(to: CGPoint(x: 370, y: 204), control: CGPoint(x: 316, y: 176))
                p.move(to: CGPoint(x: 352, y: 180)); p.addLine(to: CGPoint(x: 373, y: 205)); p.addLine(to: CGPoint(x: 342, y: 213))
            }
            .stroke(.white, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            Text(Self.more).multilineTextAlignment(.center).lineSpacing(2).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.95)).frame(width: 640).position(x: 320, y: 78)
        }
        .frame(width: Self.size.width, height: Self.size.height).clipped()
    }
}

@main struct Make {
    @MainActor static func main() throws {
        let all = [1.0, 2.0].compactMap { scale -> NSBitmapImageRep? in
            let r = ImageRenderer(content: Art()); r.scale = scale
            guard let image = r.cgImage else { return nil }
            let map = NSBitmapImageRep(cgImage: image); map.size = Art.size
            return map
        }
        guard all.count == 2, let data = NSBitmapImageRep.representationOfImageReps(in: all, using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue]) else { exit(1) }
        try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
