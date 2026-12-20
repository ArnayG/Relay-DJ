// Package the iPad's full-bleed master for the legacy macOS .icns container.
// Apple masks the iPad icon. An icns must carry its own transparent margin.
import Foundation
import ImageIO
import QuartzCore

guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: swift Tools/iconset.swift master.png Relay.iconset")
}
let master = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let source = CGImageSourceCreateWithURL(master as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == 1024, image.height == 1024,
      let rgb = CGColorSpace(name: CGColorSpace.sRGB) else {
    fatalError("Provide the 1024 × 1024 app icon master")
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let tile = CALayer()
tile.bounds = CGRect(x: 0, y: 0, width: 824, height: 824)
tile.contents = image
tile.cornerCurve = .continuous
tile.cornerRadius = 185
tile.masksToBounds = true
tile.minificationFilter = .trilinear
// Rasterize once at 2× the largest representation so tiny corner masks stay smooth.
let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue
let work = CGContext(data: nil, width: 2048, height: 2048, bitsPerComponent: 8,
                     bytesPerRow: 0, space: rgb, bitmapInfo: bitmap)!
work.scaleBy(x: 2, y: 2)
work.translateBy(x: 100, y: 100)
tile.render(in: work)
let masked = work.makeImage()!
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let size = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "")
        let url = output.appendingPathComponent(size + ".png")
        let context = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                bytesPerRow: 0, space: rgb, bitmapInfo: bitmap)!
        context.interpolationQuality = .high
        context.draw(masked, in: CGRect(x: 0, y: 0, width: px, height: px))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination), "Could not write \(size)")
    }
}
