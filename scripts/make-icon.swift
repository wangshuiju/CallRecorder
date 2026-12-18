// App 图标源文件。改完后运行：swift scripts/make-icon.swift
// 生成 assets/icon/AppIcon.icns 和 1024 预览图 assets/icon/AppIcon-1024.png。
// 图形：左边的声波逐步变成右边的文字行，表示「通话录音 → 文字」。与菜单栏图标同一个意思。
import AppKit

func rgb(_ h: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
}
func pill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: min(w, h) / 2, yRadius: min(w, h) / 2)
}

/// 文字行：左端像望水居 logo 的水纹一样起伏，向右拉平成一行字
func stream(_ y: CGFloat, _ end: CGFloat, _ width: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    p.move(to: NSPoint(x: 548, y: y - 34))
    p.curve(to: NSPoint(x: 676, y: y), controlPoint1: NSPoint(x: 596, y: y - 34), controlPoint2: NSPoint(x: 620, y: y))
    p.line(to: NSPoint(x: end, y: y))
    p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round
    return p
}

/// 在 1024×1024 坐标里画。配色取自望水居官网 globals.css：
/// 深渊蓝 #030b24、面板蓝 #0a1a45、群青 #1f4bff、浅群青 #7f9dff、冰白 #e8eeff
func draw() {
    // macOS 图标规范：1024 画布里放 824 的圆角底板，四周留给阴影
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.shadowBlurRadius = 28; sh.shadowOffset = NSSize(width: 0, height: -12)
    sh.set(); rgb(0x1F4BFF).setFill(); plate.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: rgb(0x3A62FF), ending: rgb(0x1230B8))!.draw(in: plate, angle: -90)

    rgb(0xB4C5FF).setFill()
    for (x, h) in [(196, 150), (274, 330), (352, 500), (430, 270)] as [(CGFloat, CGFloat)] { pill(x, 512 - h / 2, 50, h).fill() }
    rgb(0xE8EEFF).setStroke()
    for (y, end) in [(640, 742), (529, 818), (418, 700)] as [(CGFloat, CGFloat)] { stream(y, end, 50).stroke() }
}

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../assets/icon").standardizedFileURL
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
// 不放 16、32 像素的图：实测 macOS 26 会给它们套一圈灰边；没有时系统从大图缩小，显示正常
for (name, px) in [("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try png(px).write(to: set.appendingPathComponent("icon_\(name).png"))
}
try png(1024).write(to: out.appendingPathComponent("AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try p.run(); p.waitUntilExit()
try FileManager.default.removeItem(at: set)
print(p.terminationStatus == 0 ? "已生成 \(out.path)" : "iconutil 失败")
