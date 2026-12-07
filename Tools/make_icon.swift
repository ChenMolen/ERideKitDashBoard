import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: size * 4,
    space: cs,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

// 深黑碳纤质感渐变底
let bgGrad = CGGradient(colorsSpace: cs, colors: [rgba(0.05, 0.09, 0.16), rgba(0.02, 0.03, 0.06)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bgGrad, start: .zero, end: CGPoint(x: size, y: size), options: [])

let center = CGPoint(x: 512, y: 520)

// 霓虹青红光晕
let glow = CGGradient(colorsSpace: cs, colors: [rgba(0.05, 0.72, 0.96, 0.30), rgba(0, 0, 0, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 440, options: [])

// 外金属圆环
ctx.setStrokeColor(rgba(0.55, 0.65, 0.78, 0.45))
ctx.setLineWidth(18)
ctx.strokeEllipse(in: CGRect(x: 112, y: 120, width: 800, height: 800))

// 36 段发光速度弧
let segs = 36
let lit = 27
for i in 0..<segs {
    let f = CGFloat(i) / CGFloat(segs - 1)
    let deg = 135 + f * 270
    let rad = deg * .pi / 180
    let p1 = CGPoint(x: center.x + cos(rad) * 305, y: center.y + sin(rad) * 305)
    let p2 = CGPoint(x: center.x + cos(rad) * 368, y: center.y + sin(rad) * 368)
    ctx.saveGState()
    if i < lit {
        let col = f > 0.72 ? rgba(0.98, 0.22, 0.30) : rgba(0.06 + f * 0.2, 0.85 - f * 0.25, 0.98)
        ctx.setShadow(offset: .zero, blur: 18, color: col)
        ctx.setStrokeColor(col)
    } else {
        ctx.setStrokeColor(rgba(1, 1, 1, 0.10))
    }
    ctx.setLineWidth(24)
    ctx.move(to: p1); ctx.addLine(to: p2); ctx.strokePath()
    ctx.restoreGState()
}

// 发光竞速红针
let needleRad: CGFloat = (135 + 0.74 * 270) * .pi / 180
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 28, color: rgba(1, 0.15, 0.25))
ctx.setStrokeColor(rgba(1, 0.22, 0.28))
ctx.setLineWidth(20)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: center.x + cos(needleRad) * 218, y: center.y + sin(needleRad) * 218))
ctx.addLine(to: CGPoint(x: center.x + cos(needleRad) * 372, y: center.y + sin(needleRad) * 372))
ctx.strokePath()
ctx.restoreGState()

// 中央 "LB" 速度文字
func drawCentered(_ text: String, y: CGFloat, fontName: String, fontSize: CGFloat, color: CGColor) {
    let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
    let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color]
    let str = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
    let line = CTLineCreateWithAttributedString(str)
    let w = CTLineGetBoundsWithOptions(line, .useOpticalBounds).width
    let ascent = CTFontGetAscent(font)
    ctx.saveGState()
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.textPosition = CGPoint(x: CGFloat(size) / 2 - w / 2, y: y + ascent)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

drawCentered("LB", y: 392, fontName: "HelveticaNeue-BoldItalic", fontSize: 220, color: rgba(1, 1, 1))
drawCentered("REAL SPEED", y: 654, fontName: "HelveticaNeue-Bold", fontSize: 48, color: rgba(0.22, 0.82, 0.98))

let img = ctx.makeImage()!
let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let outURL = repoRoot.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("Generated AppIcon.png -> \(outURL.path)")
