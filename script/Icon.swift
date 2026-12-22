import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let colors = [NSColor(srgbRed: 0.20, green: 0.76, blue: 1, alpha: 1),
              NSColor(srgbRed: 0.12, green: 0.36, blue: 0.94, alpha: 1),
              NSColor(srgbRed: 0.28, green: 0.15, blue: 0.77, alpha: 1)]
guard let feather = NSImage(contentsOfFile: "Artwork/Feather.png") else {
    fatalError("Missing Feather.png")
}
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
        path.addClip()
        context.translateBy(x: 512, y: 522)
        context.rotate(by: CGFloat.pi / 15)
        context.setShadow(offset: CGSize(width: 0, height: -15), blur: 22, color: NSColor.systemIndigo.withAlphaComponent(0.38).cgColor)
        graphics.imageInterpolation = .high
        feather.draw(in: NSRect(x: -405, y: -270, width: 810, height: 540),
                     from: .zero, operation: .sourceOver, fraction: 1.0)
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
