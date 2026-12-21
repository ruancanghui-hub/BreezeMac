import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let colors = [NSColor(srgbRed: 0.21, green: 0.88, blue: 0.77, alpha: 1),
              NSColor(srgbRed: 0.0, green: 0.53, blue: 0.54, alpha: 1),
              NSColor(srgbRed: 0.02, green: 0.36, blue: 0.56, alpha: 1)]
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let side = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let graphics = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.scaleBy(x: CGFloat(side)/1024, y: CGFloat(side)/1024)
        let path = NSBezierPath(roundedRect: NSRect(x: 86, y: 86, width: 852, height: 852), xRadius: 202, yRadius: 202)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -18), blur: 35, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        colors[2].setFill()
        path.fill()
        context.restoreGState()
        NSGradient(colors: colors)!.draw(in: path, angle: -52)
        NSColor.white.withAlphaComponent(0.25).setStroke()
        path.lineWidth = 8
        path.stroke()
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -9), blur: 15, color: colors[2].withAlphaComponent(0.28).cgColor)
        let breeze = NSBezierPath()
        breeze.move(to: .init(x: 276, y: 610))
        breeze.line(to: .init(x: 522, y: 610))
        breeze.appendArc(withCenter: .init(x: 522, y: 692), radius: 82, startAngle: -90, endAngle: 167)
        breeze.move(to: .init(x: 210, y: 483))
        breeze.line(to: .init(x: 726, y: 483))
        breeze.appendArc(withCenter: .init(x: 726, y: 562), radius: 79, startAngle: -90, endAngle: 101)
        breeze.move(to: .init(x: 320, y: 356))
        breeze.line(to: .init(x: 589, y: 356))
        breeze.appendArc(withCenter: .init(x: 589, y: 295), radius: 61, startAngle: 90, endAngle: -120, clockwise: true)
        breeze.lineWidth = 68
        breeze.lineCapStyle = .round
        NSColor.white.setStroke()
        breeze.stroke()
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}

// PNG-backed ICNS chunks are supported by all deployment targets of BreezeMac.
var chunks = Data()
func int32(_ value: Int) -> Data {
    var number = UInt32(value).bigEndian
    return withUnsafeBytes(of: &number) { Data($0) }
}
for (code, pixels, scale) in [("icp4",16,1), ("ic11",16,2), ("icp5",32,1), ("ic12",32,2),
                              ("ic07",128,1), ("ic13",128,2), ("ic08",256,1), ("ic14",256,2),
                              ("ic09",512,1), ("ic10",512,2)] {
    let file = "icon_\(pixels)x\(pixels)" + (scale == 1 ? "" : "@2x") + ".png"
    let png = try Data(contentsOf: output.appendingPathComponent(file))
    chunks += Data(code.utf8) + int32(png.count + 8) + png
}
let icon = Data("icns".utf8) + int32(chunks.count + 8) + chunks
try icon.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
