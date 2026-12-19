import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let resourcesDir = root.appendingPathComponent("Resources")
let iconsetDir = resourcesDir.appendingPathComponent("AppIcon.iconset")
let fm = FileManager.default

try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIcon(size: Int, dpi: Int, filename: String) -> Bool {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo) else {
        return false
    }

    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.225
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colors = [
        CGColor(colorSpace: colorSpace, components: [0.09, 0.14, 0.21, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.05, 0.08, 0.13, 1.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s / 2, y: rect.maxY), end: CGPoint(x: s / 2, y: rect.minY), options: [])
    }

    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let ringRadius = rect.width * 0.34
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.38, 0.72, 0.96, 0.22])!)
    ctx.setLineWidth(max(1.2, s * 0.032))
    ctx.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.24, 0.76, 0.98, 0.88])!)
    ctx.setLineWidth(max(1.2, s * 0.036))
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: ringRadius, startAngle: .pi * 0.5, endAngle: -.pi * 0.55, clockwise: true)
    ctx.strokePath()

    let wave = CGMutablePath()
    let left = center.x - ringRadius * 0.68
    let right = center.x + ringRadius * 0.68
    let w = right - left
    wave.move(to: CGPoint(x: left, y: center.y))
    wave.addLine(to: CGPoint(x: left + w * 0.26, y: center.y))
    wave.addLine(to: CGPoint(x: left + w * 0.38, y: center.y - s * 0.08))
    wave.addLine(to: CGPoint(x: left + w * 0.50, y: center.y + s * 0.14))
    wave.addLine(to: CGPoint(x: left + w * 0.62, y: center.y - s * 0.10))
    wave.addLine(to: CGPoint(x: left + w * 0.74, y: center.y))
    wave.addLine(to: CGPoint(x: right, y: center.y))

    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.93, 0.97, 1.0, 0.98])!)
    ctx.setLineWidth(max(1.4, s * 0.044))
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.addPath(wave)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.14])!)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.addPath(path)
    ctx.strokePath()

    guard let image = ctx.makeImage() else { return false }
    let fileURL = iconsetDir.appendingPathComponent(filename)
    guard let dest = CGImageDestinationCreateWithURL(fileURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        return false
    }
    let props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: dpi,
        kCGImagePropertyDPIHeight: dpi
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    return CGImageDestinationFinalize(dest)
}

let specs: [(Int, Int, String)] = [
    (16, 72, "icon_16x16.png"),
    (32, 144, "icon_16x16@2x.png"),
    (32, 72, "icon_32x32.png"),
    (64, 144, "icon_32x32@2x.png"),
    (128, 72, "icon_128x128.png"),
    (256, 144, "icon_128x128@2x.png"),
    (256, 72, "icon_256x256.png"),
    (512, 144, "icon_256x256@2x.png"),
    (512, 72, "icon_512x512.png"),
    (1024, 144, "icon_512x512@2x.png")
]

for (sz, dpi, name) in specs {
    if !renderIcon(size: sz, dpi: dpi, filename: name) {
        fputs("Failed to write \(name)\n", stderr)
        exit(1)
    }
}

let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
guard let icnsDest = CGImageDestinationCreateWithURL(icnsURL as CFURL, UTType.icns.identifier as CFString, 6, nil) else {
    fputs("Failed to create ICNS destination\n", stderr)
    exit(1)
}
for name in ["icon_16x16.png", "icon_32x32.png", "icon_128x128.png", "icon_256x256.png", "icon_512x512.png", "icon_512x512@2x.png"] {
    let url = iconsetDir.appendingPathComponent(name)
    if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
       let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        CGImageDestinationAddImage(icnsDest, img, nil)
    }
}
if CGImageDestinationFinalize(icnsDest) {
    try? fm.removeItem(at: iconsetDir)
    print("Generated \(icnsURL.path)")
} else {
    fputs("CGImageDestinationFinalize failed\n", stderr)
    exit(1)
}
