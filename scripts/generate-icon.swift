import AppKit
import CoreGraphics
import Foundation

// Pure-vector Swiss / Apple hardware AppIcon generator for Pulse.
// Supersampled at 2048x2048 -> downsampled to exact macOS .icns sizes (16..1024).
// Zero glowing AI bubbles, zero plastic 3D gradients — matte Space Black anodized graphite + precision 3-bar quota instrument.

let args = CommandLine.arguments
let projectRoot = args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath
let previewPath = args.count > 2 ? args[2] : nil

let resourcesDir = URL(fileURLWithPath: projectRoot).appendingPathComponent("Resources")
try? FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

func makeContinuousSquircle(rect: CGRect, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let minX = rect.minX, maxX = rect.maxX
    let minY = rect.minY, maxY = rect.maxY
    let r = min(radius, min(rect.width, rect.height) * 0.45)
    // Smooth superellipse-inspired cubic bezier corners (Apple continuous curvature)
    let k: CGFloat = r * 0.22
    path.move(to: CGPoint(x: minX + r, y: minY))
    path.addLine(to: CGPoint(x: maxX - r, y: minY))
    path.addCurve(to: CGPoint(x: maxX, y: minY + r), control1: CGPoint(x: maxX - k, y: minY), control2: CGPoint(x: maxX, y: minY + k))
    path.addLine(to: CGPoint(x: maxX, y: maxY - r))
    path.addCurve(to: CGPoint(x: maxX - r, y: maxY), control1: CGPoint(x: maxX, y: maxY - k), control2: CGPoint(x: maxX - k, y: maxY))
    path.addLine(to: CGPoint(x: minX + r, y: maxY))
    path.addCurve(to: CGPoint(x: minX, y: maxY - r), control1: CGPoint(x: minX + k, y: maxY), control2: CGPoint(x: minX, y: maxY - k))
    path.addLine(to: CGPoint(x: minX, y: minY + r))
    path.addCurve(to: CGPoint(x: minX + r, y: minY), control1: CGPoint(x: minX, y: minY + k), control2: CGPoint(x: minX + k, y: minY))
    path.closeSubpath()
    return path
}

func makeCapsule(rect: CGRect) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
}

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r/255, g/255, b/255, a])!
}

func renderMasterIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS icon grid: 824/1024 inner tile centered
    let tileSize = s * (824.0 / 1024.0)
    let inset = (s - tileSize) / 2.0
    let tileRect = CGRect(x: inset, y: inset, width: tileSize, height: tileSize)
    let squircle = makeContinuousSquircle(rect: tileRect, radius: tileSize * 0.2237)

    // Subtle authentic ambient drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.028, color: rgb(0, 0, 0, 0.34))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(17, 18, 22))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle & paint matte anodized Space Black / Graphite surface
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [rgb(34, 36, 42), rgb(22, 23, 28), rgb(15, 16, 20)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY),
        options: []
    )

    // Very subtle radial lift behind instrument center (purely matte hardware lighting, zero neon)
    let radGrad = CGGradient(
        colorsSpace: cs,
        colors: [rgb(255, 255, 255, 0.045), rgb(255, 255, 255, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        radGrad,
        startCenter: CGPoint(x: tileRect.midX, y: tileRect.midY + tileSize * 0.14),
        startRadius: 0,
        endCenter: CGPoint(x: tileRect.midX, y: tileRect.midY + tileSize * 0.14),
        endRadius: tileSize * 0.62,
        options: []
    )

    // Precision inner machined edge highlight (1pt at 1024)
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgb(255, 255, 255, 0.10))
    ctx.setLineWidth(s * (2.0 / 1024.0))
    ctx.strokePath()

    // Precision Three-Bar Quota Instrument (centered in generous negative space)
    let trackWidth = tileSize * 0.54
    let barHeight = tileSize * 0.088
    let gap = tileSize * 0.068
    let totalInstrumentH = barHeight * 3 + gap * 2
    let startX = tileRect.midX - trackWidth / 2
    let topBarY = tileRect.midY + totalInstrumentH / 2 - barHeight

    struct BarSpec {
        let ratio: CGFloat
        let fill: CGColor
        let tickRatio: CGFloat?
    }

    let bars: [BarSpec] = [
        BarSpec(ratio: 0.74, fill: rgb(245, 245, 247), tickRatio: nil),       // Porcelain White
        BarSpec(ratio: 0.50, fill: rgb(50, 173, 230), tickRatio: nil),        // Apple System Teal
        BarSpec(ratio: 0.26, fill: rgb(255, 159, 10), tickRatio: 0.62)        // Apple System Amber + pace tick
    ]

    for (idx, bar) in bars.enumerated() {
        let y = topBarY - CGFloat(idx) * (barHeight + gap)
        let trackRect = CGRect(x: startX, y: y, width: trackWidth, height: barHeight)
        let trackPath = makeCapsule(rect: trackRect)

        // Recessed channel
        ctx.saveGState()
        ctx.addPath(trackPath)
        ctx.setFillColor(rgb(42, 44, 52))
        ctx.fillPath()
        ctx.addPath(trackPath)
        ctx.setStrokeColor(rgb(255, 255, 255, 0.05))
        ctx.setLineWidth(s * (1.2 / 1024.0))
        ctx.strokePath()
        ctx.restoreGState()

        // Active precision fill
        let fillW = max(barHeight, trackWidth * bar.ratio)
        let fillRect = CGRect(x: startX, y: y, width: fillW, height: barHeight)
        let fillPath = makeCapsule(rect: fillRect)
        ctx.saveGState()
        ctx.addPath(fillPath)
        ctx.setFillColor(bar.fill)
        ctx.fillPath()
        ctx.restoreGState()

        // Crisp subtle even-pace tick on bottom bar
        if let tickRatio = bar.tickRatio {
            let tickW = max(2.0, tileSize * 0.014)
            let tickH = barHeight * 1.48
            let tickX = startX + trackWidth * tickRatio - tickW / 2
            let tickY = y - (tickH - barHeight) / 2
            let tickRect = CGRect(x: tickX, y: tickY, width: tickW, height: tickH)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: tickRect, cornerWidth: tickW / 2, cornerHeight: tickW / 2, transform: nil))
            ctx.setFillColor(rgb(245, 245, 247, 0.72))
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    ctx.restoreGState()
    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL, pixelSize: Int) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: url)
    }
}

let master = renderMasterIcon(size: 2048)

let iconsetURL = resourcesDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconsetURL)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, px) in specs {
    savePNG(master, to: iconsetURL.appendingPathComponent(name), pixelSize: px)
}

let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: iconsetURL)
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed\n", stderr)
    exit(1)
}
print("Generated pure-vector AppIcon.icns at \(icnsURL.path)")

// Optional light + dark multi-size preview sheet
if let previewPath {
    let pw = 1000, ph = 520
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    // Light half (left)
    ctx.setFillColor(rgb(242, 242, 247))
    ctx.fill(CGRect(x: 0, y: 0, width: pw / 2, height: ph))
    // Dark half (right)
    ctx.setFillColor(rgb(28, 28, 30))
    ctx.fill(CGRect(x: pw / 2, y: 0, width: pw / 2, height: ph))

    // Draw large 256 + 128 + 64 + 32 + 16 on both light and dark halves
    for half in 0..<2 {
        let ox = CGFloat(half * (pw / 2))
        ctx.draw(master, in: CGRect(x: ox + 122, y: 200, width: 256, height: 256))
        ctx.draw(master, in: CGRect(x: ox + 64, y: 60, width: 128, height: 128))
        ctx.draw(master, in: CGRect(x: ox + 224, y: 92, width: 64, height: 64))
        ctx.draw(master, in: CGRect(x: ox + 320, y: 108, width: 32, height: 32))
        ctx.draw(master, in: CGRect(x: ox + 382, y: 116, width: 16, height: 16))
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: previewPath))
    }
    print("Generated preview sheet at \(previewPath)")
}
