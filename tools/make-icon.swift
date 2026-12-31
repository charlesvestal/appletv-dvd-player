// Draws the app icon and the top shelf pictures into the asset catalog.
//   swift tools/make-icon.swift Apps/AppleTVDVDPlayer/Resources/Assets.xcassets
import AppKit

let catalog = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

func save(_ json: Any, _ folder: URL) {
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let data = try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: folder.appendingPathComponent("Contents.json"))
}
let info: [String: Any] = ["author": "xcode", "version": 1]

enum Layer: String, CaseIterable { case front = "Front", middle = "Middle", back = "Back" }

func draw(_ layers: [Layer], width: Int, height: Int, to file: URL) {
    let isOpaque = layers.contains(.back)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: (isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    let size = CGSize(width: width, height: height), center = CGPoint(x: size.width / 2, y: size.height / 2)
    let radius = size.height * 0.37
    func circle(_ r: CGFloat) -> CGRect { CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r) }

    if layers.contains(.back) {
        let gradient = CGGradient(colorsSpace: space, colors: [color(0.16, 0.10, 0.36), color(0.02, 0.03, 0.10)] as CFArray, locations: [0, 1])!
        context.drawRadialGradient(gradient, startCenter: CGPoint(x: center.x, y: size.height), startRadius: 0,
                                   endCenter: center, endRadius: size.width * 0.75, options: .drawsAfterEndLocation)
    }
    if layers.contains(.middle) {
        // A disc: a ring with a sheen that turns around the center.
        context.saveGState()
        context.addEllipse(in: circle(radius))
        context.addEllipse(in: circle(radius * 0.14))
        context.clip(using: .evenOdd)
        let sheen: [(CGFloat, CGFloat, CGFloat)] = [
            (0.80, 0.84, 0.92), (0.45, 0.75, 0.95), (0.62, 0.52, 0.95), (0.95, 0.60, 0.75), (0.80, 0.84, 0.92),
            (0.58, 0.62, 0.72), (0.80, 0.84, 0.92), (0.98, 0.82, 0.58), (0.55, 0.88, 0.80), (0.80, 0.84, 0.92),
        ]
        let places: [CGFloat] = [0, 0.10, 0.18, 0.26, 0.38, 0.5, 0.62, 0.72, 0.82, 1]
        // Narrow wedges that overlap a little, so no gaps show.
        for step in 0..<1440 {
            let place = CGFloat(step) / 1440, next = places.firstIndex { $0 > place }!
            let t = (place - places[next - 1]) / (places[next] - places[next - 1]), a = sheen[next - 1], b = sheen[next]
            context.setFillColor(color(a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t))
            context.move(to: center)
            let angle = 0.6 + place * 2 * .pi
            context.addArc(center: center, radius: radius * 1.1, startAngle: angle, endAngle: angle + 0.012, clockwise: false)
            context.fillPath()
        }
        context.setStrokeColor(color(1, 1, 1, 0.10))
        context.setLineWidth(radius * 0.006)
        for r in stride(from: 0.45, through: 0.95, by: 0.05) { context.strokeEllipse(in: circle(radius * r)) }
        context.restoreGState()
        context.setFillColor(color(1, 1, 1, 0.35))
        context.addEllipse(in: circle(radius * 0.38))
        context.addEllipse(in: circle(radius * 0.14))
        context.fillPath(using: .evenOdd)
    }
    if layers.contains(.front) {
        let r = radius * 0.46, corner = r * 0.16
        let points = [CGPoint(x: center.x - r * 0.62, y: center.y + r), CGPoint(x: center.x + r * 1.1, y: center.y),
                      CGPoint(x: center.x - r * 0.62, y: center.y - r)]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: points[0].x, y: center.y))
        for (index, point) in points.enumerated() { path.addArc(tangent1End: point, tangent2End: index < 2 ? points[index + 1] : CGPoint(x: points[0].x, y: center.y), radius: corner) }
        path.closeSubpath()
        context.setShadow(offset: CGSize(width: 0, height: -radius * 0.03), blur: radius * 0.12, color: color(0, 0, 0, 0.55))
        context.setFillColor(color(1, 1, 1))
        context.addPath(path)
        context.fillPath()
    }
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: file)
}

func imageSet(_ folder: URL, _ layers: [Layer], width: Int, height: Int, scales: [Int]) {
    save(["info": info, "images": scales.map { ["idiom": "tv", "scale": "\($0)x", "filename": "\($0)x.png"] }], folder)
    for scale in scales { draw(layers, width: width * scale, height: height * scale, to: folder.appendingPathComponent("\(scale)x.png")) }
}

func stack(_ folder: URL, width: Int, height: Int, scales: [Int]) {
    save(["info": info, "layers": Layer.allCases.map { ["filename": "\($0.rawValue).imagestacklayer"] }], folder)
    for layer in Layer.allCases {
        let inner = folder.appendingPathComponent("\(layer.rawValue).imagestacklayer")
        save(["info": info], inner)
        imageSet(inner.appendingPathComponent("Content.imageset"), [layer], width: width, height: height, scales: scales)
    }
}

let brand = catalog.appendingPathComponent("App Icon & Top Shelf Image.brandassets")
save(["info": info], catalog)
save(["info": info, "assets": [
    ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
    ["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
    ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"],
    ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"],
]], brand)
stack(brand.appendingPathComponent("App Icon.imagestack"), width: 400, height: 240, scales: [1, 2])
stack(brand.appendingPathComponent("App Icon - App Store.imagestack"), width: 1280, height: 768, scales: [1])
imageSet(brand.appendingPathComponent("Top Shelf Image.imageset"), Layer.allCases, width: 1920, height: 720, scales: [1, 2])
imageSet(brand.appendingPathComponent("Top Shelf Image Wide.imageset"), Layer.allCases, width: 2320, height: 720, scales: [1, 2])
