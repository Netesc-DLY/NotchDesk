// 仅在更改图标设计时运行。Xcode 直接使用 Resources/NotchDesk.icns。
import AppKit
import Foundation

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ rgb: Int, _ opacity: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: opacity)
}
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}
func drawIcon(_ side: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let scale = CGFloat(side) / 1024
    gc.cgContext.scaleBy(x: scale, y: scale)
    let tile = rounded(100, 100, 824, 824, 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 25
    shadow.shadowColor = color(0x0c1535, 0.36)
    shadow.set()
    color(0x102563).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0x091533), color(0x163478), color(0x1864c6)])!.draw(in: tile, angle: 65)
    color(0xbceaff, 0.35).setStroke()
    tile.lineWidth = 4
    tile.stroke()
    let body = rounded(201, 285, 622, 468, 65)
    color(0x06132f, 0.70).setFill()
    body.fill()
    let panel = rounded(232, 317, 560, 405, 36)
    NSGradient(colors: [color(0x6d71f3), color(0x3aabff), color(0x5df1d4)])!.draw(in: panel, angle: 55)
    NSGraphicsContext.saveGraphicsState()
    panel.addClip()
    let wave = NSBezierPath()
    wave.move(to: CGPoint(x: 200, y: 576))
    wave.curve(to: CGPoint(x: 813, y: 405), controlPoint1: CGPoint(x: 395, y: 603),
               controlPoint2: CGPoint(x: 620, y: 325))
    wave.line(to: CGPoint(x: 813, y: 277))
    wave.line(to: CGPoint(x: 180, y: 277))
    wave.close()
    color(0x222baf, 0.29).setFill()
    wave.fill()
    NSGraphicsContext.restoreGraphicsState()
    color(0x091d47).setFill()
    rounded(432, 663, 160, 82, 25).fill()
    let white = color(0xf6feff)
    white.setStroke()
    body.lineWidth = 23
    body.stroke()
    let stem = NSBezierPath()
    stem.move(to: CGPoint(x: 393, y: 224))
    stem.line(to: CGPoint(x: 631, y: 224))
    stem.lineWidth = 30
    stem.lineCapStyle = .round
    stem.stroke()
    for x: CGFloat in [333, 691] {
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: x, y: 463))
        arrow.line(to: CGPoint(x: x, y: 638))
        arrow.move(to: CGPoint(x: x - 59, y: 581))
        arrow.line(to: CGPoint(x: x, y: 641))
        arrow.line(to: CGPoint(x: x + 59, y: 581))
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 34
        arrow.stroke()
    }
    gc.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}
for side in [16, 32, 128, 256, 512] {
    for multiple in [1, 2] {
        let suffix = multiple == 1 ? "" : "@2x"
        let url = folder.appendingPathComponent("icon_\(side)x\(side)\(suffix).png")
        try drawIcon(side * multiple).write(to: url)
    }
}
