import CoreGraphics
import CoreText
import ERideDomain
import Foundation

/// Pure CoreGraphics + CoreText drawing utilities for 848x480 top-left-origin contexts.
enum DashCanvas {
    static let colorSpace = CGColorSpaceCreateDeviceRGB()
    static let mutedSlateHex: UInt32 = 0x64748B

    static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> CGColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return rgba(r, g, b, alpha)
    }

    static func withAlpha(_ color: CGColor, _ alpha: CGFloat) -> CGColor {
        color.copy(alpha: alpha) ?? color
    }

    static func powerColor(fraction: Double, alpha: CGFloat = 1.0) -> CGColor {
        let c = RenderPowerFX.powerRampRGBA(fraction: fraction)
        return rgba(c.r, c.g, c.b, alpha)
    }

    static func domainColor(for domain: TelemetryDomain?) -> CGColor {
        switch domain {
        case .controller:  return hex(0x22C55E)
        case .vehicleHead: return hex(0x10B981)
        case .batteryBMS:  return hex(0x14B8A6)
        case .phoneSensor: return hex(0x38BDF8)
        case .simulator:   return hex(0xF59E0B)
        case .unknown, .none: return hex(mutedSlateHex)
        }
    }

    enum TextAlign { case left, center, right }
    enum FontWeight: Hashable { case regular, medium, bold, heavy, italicBold, monoBold, monoMedium }

    private struct FontCacheKey: Hashable {
        let weight: FontWeight
        let sizeTenths: Int
    }

    private final class FontCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [FontCacheKey: CTFont] = [:]

        func font(for key: FontCacheKey, make: () -> CTFont) -> CTFont {
            if let cached = lock.withLock({ cache[key] }) {
                return cached
            }
            let created = make()
            lock.withLock {
                if cache.count > 256 {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[key] = created
            }
            return created
        }
    }

    private static let fontCache = FontCacheBox()

    private static func makeFont(size: CGFloat, weight: FontWeight) -> CTFont {
        let safeSize = size.isFinite ? max(1.0, min(500.0, size)) : 14.0
        let key = FontCacheKey(weight: weight, sizeTenths: safeRoundedInt(safeSize * 10.0, min: 10, max: 5000))
        return fontCache.font(for: key) {
            let name: String
            switch weight {
            case .regular:    name = "PingFangSC-Regular"
            case .medium:     name = "PingFangSC-Medium"
            case .bold:       name = "HelveticaNeue-Bold"
            case .heavy:      name = "HelveticaNeue-CondensedBlack"
            case .italicBold: name = "HelveticaNeue-BoldItalic"
            case .monoBold:   name = "Menlo-Bold"
            case .monoMedium: name = "Menlo-Regular"
            }
            return CTFontCreateWithName(name as CFString, CGFloat(key.sizeTenths) / 10.0, nil)
        }
    }

    /// Draws upright text in a top-left flipped coordinate context where `y` is the top edge.
    static func drawText(
        _ ctx: CGContext,
        _ text: String,
        x: CGFloat,
        y: CGFloat,
        size: CGFloat,
        color: CGColor,
        align: TextAlign = .left,
        weight: FontWeight = .bold,
        glowColor: CGColor? = nil,
        glowRadius: CGFloat = 0,
        tracking: CGFloat = 0
    ) {
        guard !text.isEmpty else { return }
        let font = makeFont(size: size, weight: weight)
        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        if tracking != 0 {
            attrs[kCTKernAttributeName] = tracking as CFNumber
        }
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let width = bounds.width
        let drawX: CGFloat
        switch align {
        case .left:   drawX = x
        case .center: drawX = x - width / 2.0
        case .right:  drawX = x - width
        }

        let ascent = CTFontGetAscent(font)
        let baselineY = y + ascent

        ctx.saveGState()
        if let glowColor, glowRadius > 0 {
            ctx.setShadow(offset: .zero, blur: glowRadius, color: glowColor)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    static func measureTextWidth(_ text: String, size: CGFloat, weight: FontWeight = .bold) -> CGFloat {
        let font = makeFont(size: size, weight: weight)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return 0 }
        let line = CTLineCreateWithAttributedString(attrStr)
        return CTLineGetBoundsWithOptions(line, .useOpticalBounds).width
    }

    // MARK: - Basic Shapes & Gradients

    static func fillLinearGradient(
        _ ctx: CGContext,
        rect: CGRect,
        colors: [CGColor],
        locations: [CGFloat]? = nil,
        start: CGPoint,
        end: CGPoint
    ) {
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) else { return }
        ctx.saveGState()
        ctx.addRect(rect)
        ctx.clip()
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    static func fillRadialGlow(
        _ ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        innerColor: CGColor,
        outerColor: CGColor
    ) {
        guard let grad = CGGradient(colorsSpace: colorSpace, colors: [innerColor, outerColor] as CFArray, locations: [0, 1]) else { return }
        ctx.saveGState()
        ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        ctx.restoreGState()
    }

    static func fillRoundedRect(
        _ ctx: CGContext,
        rect: CGRect,
        radius: CGFloat,
        fill: CGColor?,
        stroke: CGColor? = nil,
        lineWidth: CGFloat = 1
    ) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        if let fill {
            ctx.addPath(path)
            ctx.setFillColor(fill)
            ctx.fillPath()
        }
        if let stroke, lineWidth > 0 {
            ctx.addPath(path)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(lineWidth)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    static func drawLine(
        _ ctx: CGContext,
        from: CGPoint,
        to: CGPoint,
        color: CGColor,
        width: CGFloat = 1,
        cap: CGLineCap = .butt,
        glowColor: CGColor? = nil,
        glowRadius: CGFloat = 0
    ) {
        ctx.saveGState()
        if let glowColor, glowRadius > 0 {
            ctx.setShadow(offset: .zero, blur: glowRadius, color: glowColor)
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(cap)
        ctx.move(to: from)
        ctx.addLine(to: to)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Draws a circular arc in degrees where 0° is 3 o'clock and angles increase clockwise.
    static func strokeArc(
        _ ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        startDeg: CGFloat,
        endDeg: CGFloat,
        color: CGColor,
        lineWidth: CGFloat,
        cap: CGLineCap = .butt,
        glowColor: CGColor? = nil,
        glowRadius: CGFloat = 0
    ) {
        guard abs(endDeg - startDeg) > 0.1 else { return }
        let startRad = startDeg * .pi / 180.0
        let endRad = endDeg * .pi / 180.0
        ctx.saveGState()
        if let glowColor, glowRadius > 0 {
            ctx.setShadow(offset: .zero, blur: glowRadius, color: glowColor)
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(cap)
        ctx.addArc(center: center, radius: radius, startAngle: startRad, endAngle: endRad, clockwise: endDeg < startDeg)
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func pointOnCircle(center: CGPoint, radius: CGFloat, deg: CGFloat) -> CGPoint {
        let rad = deg * .pi / 180.0
        return CGPoint(x: center.x + cos(rad) * radius, y: center.y + sin(rad) * radius)
    }

    // MARK: - Safe Numeric & Fixed-Skeleton Formatting Helpers

    static func safeInt(_ value: Double, min minVal: Int = -999_999_999, max maxVal: Int = 999_999_999) -> Int {
        guard value.isFinite else { return Swift.max(minVal, Swift.min(maxVal, 0)) }
        let lo = Double(minVal)
        let hi = Double(maxVal)
        let clamped = Swift.max(lo, Swift.min(hi, value))
        return Int(clamped)
    }

    static func safeRoundedInt(_ value: Double, min minVal: Int = -999_999_999, max maxVal: Int = 999_999_999) -> Int {
        guard value.isFinite else { return Swift.max(minVal, Swift.min(maxVal, 0)) }
        let rounded = value.rounded()
        guard rounded.isFinite else { return value < 0 ? minVal : maxVal }
        return safeInt(rounded, min: minVal, max: maxVal)
    }

    static func safeInt(_ value: CGFloat, min minVal: Int = -999_999_999, max maxVal: Int = 999_999_999) -> Int {
        safeInt(Double(value), min: minVal, max: maxVal)
    }

    static func safeRoundedInt(_ value: CGFloat, min minVal: Int = -999_999_999, max maxVal: Int = 999_999_999) -> Int {
        safeRoundedInt(Double(value), min: minVal, max: maxVal)
    }

    static func formatFinite(_ value: Double?, format: String, fallback: String = "--") -> String {
        guard let v = value, v.isFinite else { return fallback }
        return String(format: format, v)
    }

    static func formatSpeedInt(_ speedKmh: Double?) -> (text: String, isAvailable: Bool) {
        guard let s = speedKmh, s.isFinite else { return ("--", false) }
        return (String(format: "%.0f", max(0, min(999_999.0, s))), true)
    }

    static func formatVoltageCurrent(voltage: Double?, current: Double?) -> (text: String, isAvailable: Bool) {
        guard let v = voltage, v.isFinite else { return ("-- V", false) }
        if let c = current, c.isFinite {
            return (String(format: "%.1fV  %+.1fA", v, c), true)
        }
        return (String(format: "%.1fV", v), true)
    }

    static func formatTemps(controller: Double?, motor: Double?) -> (text: String, isAvailable: Bool) {
        let cStr = controller.flatMap { $0.isFinite ? String(format: "%.0f°", $0) : nil } ?? "--°"
        let mStr = motor.flatMap { $0.isFinite ? String(format: "%.0f°", $0) : nil } ?? "--°"
        return ("\(cStr) / \(mStr)", controller != nil || motor != nil)
    }

    static func formatRPM(_ rpm: Int?) -> (text: String, isAvailable: Bool) {
        guard let rpm else { return ("-- rpm", false) }
        return ("\(rpm) rpm", true)
    }

    static func formatPowerWatts(_ watts: Double) -> String {
        "\(safeRoundedInt(watts, min: -999_999_999, max: 999_999_999))"
    }

    static func formatPowerKW(_ watts: Double) -> String {
        let safe = watts.isFinite ? max(-999_999_000.0, min(999_999_000.0, watts)) : 0
        return String(format: "%.1f", safe / 1000.0)
    }

    // MARK: - Telemetry Components

    /// Draws the data-source status pill using domain-based indicator colors.
    static func drawSourcePill(
        _ ctx: CGContext,
        rect: CGRect,
        origin: TelemetryOrigin?,
        rightText: String? = nil,
        lightMode: Bool = false,
        lineWidth: CGFloat = 1.4
    ) {
        let bg = lightMode ? hex(0xF1F5F9) : rgba(0.06, 0.09, 0.14, 0.92)
        let border = lightMode ? hex(0xCBD5E1) : rgba(0.24, 0.34, 0.46, 0.7)
        fillRoundedRect(ctx, rect: rect, radius: rect.height / 2, fill: bg, stroke: border, lineWidth: lineWidth)

        let dotColor = domainColor(for: origin?.domain)
        let dotR: CGFloat = 4.5
        ctx.saveGState()
        ctx.setFillColor(dotColor)
        ctx.setShadow(offset: .zero, blur: 6, color: dotColor)
        ctx.fillEllipse(in: CGRect(x: rect.minX + 12, y: rect.midY - dotR, width: dotR * 2, height: dotR * 2))
        ctx.restoreGState()

        let label = origin?.displayLabel ?? "待连接"
        let textColor: CGColor
        if origin == nil {
            textColor = lightMode ? hex(0x64748B) : hex(0x94A3B8)
        } else {
            textColor = lightMode ? hex(0x0F172A) : hex(0xF1F5F9)
        }
        drawText(ctx, label, x: rect.minX + 27, y: rect.midY - 8, size: 13.5, color: textColor, align: .left, weight: .bold)

        if let rightText, !rightText.isEmpty {
            let subColor = lightMode ? hex(0x475569) : hex(0x94A3B8)
            drawText(ctx, rightText, x: rect.maxX - 12, y: rect.midY - 8, size: 13, color: subColor, align: .right, weight: .bold)
        }
    }

    /// Horizontal bidirectional G-force bar (BRK <-- | --> ACC).
    static func drawGForceBar(
        _ ctx: CGContext,
        rect: CGRect,
        gValue: Double,
        lightMode: Bool = false,
        centerTickWidth: CGFloat = 2.0
    ) {
        let trackBg = lightMode ? hex(0xE2E8F0) : rgba(0.16, 0.20, 0.26, 0.95)
        let labelColor = hex(mutedSlateHex)
        drawText(ctx, "BRK", x: rect.minX, y: rect.midY - 6.5, size: 11, color: labelColor, align: .left, weight: .bold)
        drawText(ctx, "ACC", x: rect.maxX, y: rect.midY - 6.5, size: 11, color: labelColor, align: .right, weight: .bold)

        let barRect = CGRect(x: rect.minX + 34, y: rect.midY - 5, width: max(10, rect.width - 68), height: 10)
        fillRoundedRect(ctx, rect: barRect, radius: 5, fill: trackBg)

        let safeG = gValue.isFinite ? gValue : 0
        let clamped = max(-0.8, min(0.8, safeG)) / 0.8
        let halfW = barRect.width / 2
        let midX = barRect.midX
        if abs(clamped) > 0.03 {
            let fillW = CGFloat(abs(clamped)) * halfW
            let fillRect = clamped >= 0
                ? CGRect(x: midX, y: barRect.minY, width: fillW, height: barRect.height)
                : CGRect(x: midX - fillW, y: barRect.minY, width: fillW, height: barRect.height)
            let color = clamped >= 0 ? hex(0x10B981) : hex(0xF43F5E)
            fillRoundedRect(ctx, rect: fillRect, radius: 4, fill: color)
        }
        drawLine(
            ctx,
            from: CGPoint(x: midX, y: barRect.minY - 3),
            to: CGPoint(x: midX, y: barRect.maxY + 3),
            color: lightMode ? hex(0x475569) : hex(0xE2E8F0),
            width: centerTickWidth
        )
    }

    /// Speed history sparkline with gradient fill and highlighted end marker.
    static func drawSparkline(
        _ ctx: CGContext,
        rect: CGRect,
        values: [Double],
        maxScale: Double,
        lineColor: CGColor,
        fillTopColor: CGColor,
        strokeWidth: CGFloat = 2.6,
        baselineWidth: CGFloat = 1.4
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(rgba(1, 1, 1, 0.12))
        ctx.setLineWidth(baselineWidth)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.move(to: CGPoint(x: rect.minX, y: rect.midY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        ctx.strokePath()
        ctx.restoreGState()

        let finiteValues = values.filter(\.isFinite)
        guard finiteValues.count >= 2 else { return }
        let safeMax = max(20.0, maxScale.isFinite ? maxScale : 80.0)
        let stepX = rect.width / CGFloat(finiteValues.count - 1)
        var points: [CGPoint] = []
        points.reserveCapacity(finiteValues.count)
        for (i, v) in finiteValues.enumerated() {
            let norm = CGFloat(max(0, min(1, v / safeMax)))
            let px = rect.minX + CGFloat(i) * stepX
            let py = rect.maxY - norm * rect.height
            points.append(CGPoint(x: px, y: py))
        }

        guard let firstPt = points.first, let lastPt = points.last else { return }

        let fillPath = CGMutablePath()
        fillPath.move(to: CGPoint(x: firstPt.x, y: rect.maxY))
        for p in points { fillPath.addLine(to: p) }
        fillPath.addLine(to: CGPoint(x: lastPt.x, y: rect.maxY))
        fillPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(fillPath)
        ctx.clip()
        if let grad = CGGradient(colorsSpace: colorSpace, colors: [fillTopColor, rgba(0, 0, 0, 0)] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
        }
        ctx.restoreGState()

        let strokePath = CGMutablePath()
        strokePath.move(to: firstPt)
        for p in points.dropFirst() { strokePath.addLine(to: p) }
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 7, color: lineColor)
        ctx.setStrokeColor(lineColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(strokePath)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: lineColor)
        ctx.setFillColor(rgba(1, 1, 1, 1))
        ctx.fillEllipse(in: CGRect(x: lastPt.x - 4, y: lastPt.y - 4, width: 8, height: 8))
        ctx.restoreGState()
    }

    /// Vector maneuver arrow for navigation HUD.
    static func drawManeuverArrow(
        _ ctx: CGContext,
        maneuver: NavigationManeuverKind,
        center: CGPoint,
        size: CGFloat,
        color: CGColor,
        glow: Bool = true
    ) {
        ctx.saveGState()
        if glow {
            ctx.setShadow(offset: .zero, blur: 16, color: color)
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(4.5, size * 0.14))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let r = size * 0.44
        switch maneuver {
        case .straight:
            ctx.move(to: CGPoint(x: center.x, y: center.y + r))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y - r))
            ctx.move(to: CGPoint(x: center.x - r * 0.55, y: center.y - r * 0.38))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y - r))
            ctx.addLine(to: CGPoint(x: center.x + r * 0.55, y: center.y - r * 0.38))
        case .turnLeft, .slightLeft, .sharpLeft:
            let bendX = center.x + r * 0.35
            let tipX = center.x - r * 0.78
            let topY = center.y - r * 0.32
            ctx.move(to: CGPoint(x: bendX, y: center.y + r * 0.85))
            ctx.addLine(to: CGPoint(x: bendX, y: topY))
            ctx.addLine(to: CGPoint(x: tipX, y: topY))
            ctx.move(to: CGPoint(x: tipX + r * 0.45, y: topY - r * 0.45))
            ctx.addLine(to: CGPoint(x: tipX, y: topY))
            ctx.addLine(to: CGPoint(x: tipX + r * 0.45, y: topY + r * 0.45))
        case .turnRight, .slightRight, .sharpRight:
            let bendX = center.x - r * 0.35
            let tipX = center.x + r * 0.78
            let topY = center.y - r * 0.32
            ctx.move(to: CGPoint(x: bendX, y: center.y + r * 0.85))
            ctx.addLine(to: CGPoint(x: bendX, y: topY))
            ctx.addLine(to: CGPoint(x: tipX, y: topY))
            ctx.move(to: CGPoint(x: tipX - r * 0.45, y: topY - r * 0.45))
            ctx.addLine(to: CGPoint(x: tipX, y: topY))
            ctx.addLine(to: CGPoint(x: tipX - r * 0.45, y: topY + r * 0.45))
        case .uTurn:
            ctx.move(to: CGPoint(x: center.x + r * 0.45, y: center.y + r * 0.85))
            ctx.addLine(to: CGPoint(x: center.x + r * 0.45, y: center.y - r * 0.3))
            ctx.addArc(center: CGPoint(x: center.x, y: center.y - r * 0.3), radius: r * 0.45, startAngle: 0, endAngle: .pi, clockwise: true)
            ctx.addLine(to: CGPoint(x: center.x - r * 0.45, y: center.y + r * 0.55))
            ctx.move(to: CGPoint(x: center.x - r * 0.85, y: center.y + r * 0.15))
            ctx.addLine(to: CGPoint(x: center.x - r * 0.45, y: center.y + r * 0.55))
            ctx.addLine(to: CGPoint(x: center.x - r * 0.05, y: center.y + r * 0.15))
        case .destination:
            ctx.addEllipse(in: CGRect(x: center.x - r * 0.65, y: center.y - r * 0.65, width: r * 1.3, height: r * 1.3))
            ctx.strokePath()
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: center.x - r * 0.25, y: center.y - r * 0.25, width: r * 0.5, height: r * 0.5))
            ctx.restoreGState()
            return
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Dynamic keepout debug overlay using the active `DashScreenProfile`'s keepout zones.
    static func drawKeepoutDebugOverlay(_ ctx: CGContext, profile: DashScreenProfile) {
        var zones: [KeepoutZone] = []
        if let floating = profile.floatingKeepout {
            zones.append(floating)
        }
        zones.append(contentsOf: profile.extraKeepouts)

        for zone in zones {
            guard zone.x.isFinite, zone.y.isFinite, zone.width.isFinite, zone.height.isFinite else { continue }
            let rect = CGRect(x: zone.x, y: zone.y, width: zone.width, height: zone.height)
            guard rect.width > 2, rect.height > 2 else { continue }
            ctx.saveGState()
            ctx.setFillColor(rgba(1.0, 0.2, 0.2, 0.18))
            ctx.fill(rect)
            ctx.setStrokeColor(rgba(1.0, 0.3, 0.3, 0.85))
            ctx.setLineWidth(max(DashScaleMetrics.minOutputStrokeWidth, 1.5))
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(rect.insetBy(dx: 1, dy: 1))
            ctx.restoreGState()

            let title = zone.label.isEmpty ? zone.id : zone.label
            let label = "\(title) (\(safeInt(zone.width, min: 0, max: 99_999))×\(safeInt(zone.height, min: 0, max: 99_999)))"
            drawText(
                ctx,
                label,
                x: rect.midX,
                y: rect.midY - 7,
                size: min(12, max(9, rect.height * 0.35)),
                color: rgba(1, 0.7, 0.7, 0.95),
                align: .center,
                weight: .bold
            )
        }
    }

    // MARK: - Core-4 Telemetry Dock & Glyphs

    static func drawBatteryGlyph(
        _ ctx: CGContext,
        rect: CGRect,
        percent: Double?,
        color: CGColor,
        frameColor: CGColor,
        lineWidth: CGFloat = 2.0
    ) {
        let nubW: CGFloat = max(2.5, rect.width * 0.11)
        let bodyRect = CGRect(x: rect.minX, y: rect.minY + 1, width: rect.width - nubW - 1.5, height: rect.height - 2)
        let radius = min(4.0, bodyRect.height * 0.25)

        fillRoundedRect(ctx, rect: bodyRect, radius: radius, fill: nil, stroke: frameColor, lineWidth: lineWidth)

        let nubH = bodyRect.height * 0.44
        let nubRect = CGRect(x: bodyRect.maxX + 1.5, y: bodyRect.midY - nubH / 2, width: nubW, height: nubH)
        fillRoundedRect(ctx, rect: nubRect, radius: 1.5, fill: frameColor)

        guard let percent, percent.isFinite else { return }
        let frac = CGFloat(max(0.06, min(1.0, percent / 100.0)))
        let inner = bodyRect.insetBy(dx: 3.0, dy: 3.0)
        if inner.width > 1 && inner.height > 1 {
            let fillW = max(2.5, inner.width * frac)
            fillRoundedRect(
                ctx,
                rect: CGRect(x: inner.minX, y: inner.minY, width: fillW, height: inner.height),
                radius: max(1.5, radius - 2.0),
                fill: color
            )
        }
    }

    static func drawRangeGlyph(_ ctx: CGContext, rect: CGRect, color: CGColor) {
        let w = rect.width
        let h = rect.height
        let x = rect.minX
        let y = rect.minY
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x + w * 0.58, y: y + h * 0.04))
        path.addLine(to: CGPoint(x: x + w * 0.14, y: y + h * 0.54))
        path.addLine(to: CGPoint(x: x + w * 0.48, y: y + h * 0.54))
        path.addLine(to: CGPoint(x: x + w * 0.38, y: y + h * 0.96))
        path.addLine(to: CGPoint(x: x + w * 0.86, y: y + h * 0.44))
        path.addLine(to: CGPoint(x: x + w * 0.52, y: y + h * 0.44))
        path.closeSubpath()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(color)
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func drawTripGlyph(_ ctx: CGContext, rect: CGRect, color: CGColor, lineWidth: CGFloat = 2.4) {
        let w = rect.width
        let h = rect.height
        let x = rect.minX
        let y = rect.minY

        let pStart = CGPoint(x: x + w * 0.18, y: y + h * 0.78)
        let pMid1 = CGPoint(x: x + w * 0.36, y: y + h * 0.24)
        let pMid2 = CGPoint(x: x + w * 0.64, y: y + h * 0.72)
        let pEnd = CGPoint(x: x + w * 0.82, y: y + h * 0.22)

        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: pStart)
        ctx.addLine(to: pMid1)
        ctx.addLine(to: pMid2)
        ctx.addLine(to: pEnd)
        ctx.strokePath()

        let r: CGFloat = min(w, h) * 0.15
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: pStart.x - r, y: pStart.y - r, width: r * 2, height: r * 2))
        ctx.fillEllipse(in: CGRect(x: pEnd.x - r * 1.15, y: pEnd.y - r * 1.15, width: r * 2.3, height: r * 2.3))
        ctx.restoreGState()
    }

    static func drawDurationGlyph(_ ctx: CGContext, rect: CGRect, color: CGColor, lineWidth: CGFloat = 2.2) {
        let size = min(rect.width, rect.height)
        let cx = rect.midX
        let cy = rect.midY + size * 0.08
        let r = size * 0.39

        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.move(to: CGPoint(x: cx - r * 0.36, y: cy - r - size * 0.13))
        ctx.addLine(to: CGPoint(x: cx + r * 0.36, y: cy - r - size * 0.13))
        ctx.move(to: CGPoint(x: cx, y: cy - r - size * 0.13))
        ctx.addLine(to: CGPoint(x: cx, y: cy - r))
        ctx.move(to: CGPoint(x: cx, y: cy - r * 0.58))
        ctx.addLine(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(x: cx + r * 0.48, y: cy + r * 0.12))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Fixed-skeleton 4-cell bottom telemetry dock (Battery %, Range, Trip Distance, Duration).
    static func drawCore4TelemetryDock(
        _ ctx: CGContext,
        rc: DashRenderContext,
        dockRect: CGRect = CGRect(x: 16, y: 386, width: 816, height: 84),
        lightMode: Bool = false
    ) {
        let snap = rc.snapshot
        let gap: CGFloat = 10
        let cellW = (dockRect.width - gap * 3) / 4.0
        let cellH = dockRect.height

        let cardFill = lightMode ? hex(0xFFFFFF) : rgba(0.08, 0.11, 0.16, 0.94)
        let cardStroke = lightMode ? hex(0xCBD5E1) : rgba(1, 1, 1, 0.17)
        let labelColor = lightMode ? hex(0x475569) : hex(0xCBD5E1)
        let valueColor = lightMode ? hex(0x0B1220) : hex(0xFFFFFF)
        let mutedValueColor = lightMode ? hex(0x94A3B8) : hex(mutedSlateHex)
        let unitColor = lightMode ? hex(0x475569) : hex(0xCBD5E1)

        let batPctOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        let isLowBat = batPctOpt.map { $0 <= 20 } ?? false
        let batIconColor: CGColor = {
            guard let pct = batPctOpt else { return mutedValueColor }
            if pct <= 20 { return hex(0xEF4444) }
            if pct <= 40 { return hex(0xF59E0B) }
            return lightMode ? hex(0x059669) : hex(0x22C55E)
        }()
        let batValueColor: CGColor = {
            guard batPctOpt != nil else { return mutedValueColor }
            if isLowBat { return lightMode ? hex(0xDC2626) : hex(0xFF4D6D) }
            return valueColor
        }()

        let rangeIconColor = lightMode ? hex(0x0284C7) : hex(0x38BDF8)
        let tripIconColor = lightMode ? hex(0x2563EB) : hex(0xFBBF24)
        let timeIconColor = lightMode ? hex(0x7C3AED) : hex(0xA78BFA)

        let batText = batPctOpt.map { String(format: "%.0f", $0) } ?? "--"
        let rangeOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let rangeText = rangeOpt.map { $0 >= 100 ? String(format: "%.0f", $0) : String(format: "%.1f", $0) } ?? "--"
        let rangeValueColor = rangeOpt != nil ? valueColor : mutedValueColor
        let safeTripDist = snap.tripDistanceKm.isFinite ? max(0, snap.tripDistanceKm) : 0
        let tripText = safeTripDist >= 100 ? String(format: "%.1f", safeTripDist) : String(format: "%.2f", safeTripDist)
        let durText = snap.durationFormatted

        struct CellSpec {
            let title: String
            let value: String
            let unit: String
            let valColor: CGColor
            let accentBorder: CGColor?
            let drawIcon: (CGContext, CGRect) -> Void
            let batteryBarFraction: CGFloat?
            let showBatteryTrack: Bool
        }

        let batteryGlyphStroke = rc.strokeWidth(2.0)
        let tripGlyphStroke = rc.strokeWidth(2.4)
        let durationGlyphStroke = rc.strokeWidth(2.2)

        let specs: [CellSpec] = [
            CellSpec(
                title: "电量",
                value: batText,
                unit: "%",
                valColor: batValueColor,
                accentBorder: isLowBat ? hex(0xEF4444, alpha: 0.85) : nil,
                drawIcon: { c, r in
                    drawBatteryGlyph(
                        c,
                        rect: CGRect(x: r.minX, y: r.minY + 2, width: 25, height: 15),
                        percent: batPctOpt,
                        color: batIconColor,
                        frameColor: batIconColor,
                        lineWidth: batteryGlyphStroke
                    )
                },
                batteryBarFraction: batPctOpt.map { CGFloat($0 / 100.0) },
                showBatteryTrack: true
            ),
            CellSpec(
                title: "估算续航",
                value: rangeText,
                unit: "km",
                valColor: rangeValueColor,
                accentBorder: nil,
                drawIcon: { c, r in
                    drawRangeGlyph(c, rect: CGRect(x: r.minX, y: r.minY, width: 19, height: 19), color: rangeIconColor)
                },
                batteryBarFraction: nil,
                showBatteryTrack: false
            ),
            CellSpec(
                title: "骑行里程",
                value: tripText,
                unit: "km",
                valColor: valueColor,
                accentBorder: nil,
                drawIcon: { c, r in
                    drawTripGlyph(c, rect: CGRect(x: r.minX, y: r.minY, width: 20, height: 19), color: tripIconColor, lineWidth: tripGlyphStroke)
                },
                batteryBarFraction: nil,
                showBatteryTrack: false
            ),
            CellSpec(
                title: "骑行时间",
                value: durText,
                unit: "",
                valColor: valueColor,
                accentBorder: nil,
                drawIcon: { c, r in
                    drawDurationGlyph(c, rect: CGRect(x: r.minX, y: r.minY, width: 20, height: 20), color: timeIconColor, lineWidth: durationGlyphStroke)
                },
                batteryBarFraction: nil,
                showBatteryTrack: false
            )
        ]

        let defaultStroke = rc.strokeWidth(lightMode ? 1.4 : 1.2)
        let alertStroke = rc.strokeWidth(1.8)

        for (idx, spec) in specs.enumerated() {
            let cell = CGRect(x: dockRect.minX + CGFloat(idx) * (cellW + gap), y: dockRect.minY, width: cellW, height: cellH)
            fillRoundedRect(
                ctx,
                rect: cell,
                radius: 14,
                fill: cardFill,
                stroke: spec.accentBorder ?? cardStroke,
                lineWidth: spec.accentBorder != nil ? alertStroke : defaultStroke
            )

            let iconRect = CGRect(x: cell.minX + 14, y: cell.minY + 10, width: 26, height: 20)
            spec.drawIcon(ctx, iconRect)
            drawText(ctx, spec.title, x: cell.minX + 44, y: cell.minY + 11, size: 14.5, color: labelColor, align: .left, weight: .bold)

            let numSize: CGFloat = spec.value.count >= 6 ? 31 : 38
            let numY: CGFloat = spec.value.count >= 6 ? (cell.minY + 39) : (cell.minY + 34)
            drawText(ctx, spec.value, x: cell.minX + 14, y: numY, size: numSize, color: spec.valColor, align: .left, weight: .heavy)

            if !spec.unit.isEmpty {
                let numW = measureTextWidth(spec.value, size: numSize, weight: .heavy)
                drawText(ctx, spec.unit, x: cell.minX + 14 + numW + 5, y: cell.minY + 51, size: 17, color: unitColor, align: .left, weight: .bold)
            }

            if spec.showBatteryTrack {
                let bar = CGRect(x: cell.minX + 14, y: cell.maxY - 7, width: cell.width - 28, height: 3.5)
                fillRoundedRect(ctx, rect: bar, radius: 1.75, fill: lightMode ? hex(0xE2E8F0) : rgba(1, 1, 1, 0.14))
                if let frac = spec.batteryBarFraction, frac > 0 {
                    fillRoundedRect(
                        ctx,
                        rect: CGRect(x: bar.minX, y: bar.minY, width: max(4, bar.width * frac), height: bar.height),
                        radius: 1.75,
                        fill: batIconColor
                    )
                }
            }
        }
    }

    static func drawCompactNavigationCard(
        _ ctx: CGContext,
        rect: CGRect,
        nav: NavigationHUDState,
        lightMode: Bool = false,
        borderWidth: CGFloat = 1.8,
        dividerWidth: CGFloat? = nil
    ) {
        let fill = lightMode ? hex(0xFFFFFF) : rgba(0.05, 0.10, 0.18, 0.96)
        let accent = lightMode ? hex(0x2563EB) : hex(0x22D3EE)
        let titleCol = lightMode ? hex(0x0B1220) : hex(0xFFFFFF)
        let subCol = lightMode ? hex(0x475569) : hex(0xCBD5E1)

        fillRoundedRect(ctx, rect: rect, radius: 14, fill: fill, stroke: accent, lineWidth: borderWidth)

        let arrowSize: CGFloat = min(46, rect.height * 0.44)
        let arrowCenter = CGPoint(x: rect.minX + 34, y: rect.minY + 34)
        drawManeuverArrow(ctx, maneuver: nav.maneuver, center: arrowCenter, size: arrowSize, color: accent, glow: !lightMode)

        drawText(ctx, nav.formattedManeuverDistance, x: rect.minX + 66, y: rect.minY + 11, size: 30, color: titleCol, align: .left, weight: .heavy)
        let road = nav.nextRoadName.isEmpty ? nav.destinationName : nav.nextRoadName
        let actionLine = "\(nav.maneuver.title) \(road)"
        drawText(ctx, String(actionLine.prefix(11)), x: rect.minX + 66, y: rect.minY + 46, size: 14, color: subCol, align: .left, weight: .bold)

        let footerY = rect.maxY - 28
        drawLine(
            ctx,
            from: CGPoint(x: rect.minX + 12, y: footerY - 5),
            to: CGPoint(x: rect.maxX - 12, y: footerY - 5),
            color: lightMode ? hex(0xE2E8F0) : rgba(1, 1, 1, 0.12),
            width: dividerWidth ?? borderWidth
        )
        drawText(ctx, "余 \(nav.formattedRemainingDistance)", x: rect.minX + 14, y: footerY, size: 14.5, color: titleCol, align: .left, weight: .bold)
        drawText(ctx, nav.formattedRemainingTime, x: rect.maxX - 14, y: footerY, size: 14.5, color: accent, align: .right, weight: .bold)
    }

    // MARK: - Rain Alert Banner & Tire Pressure Badge

    private static func drawRainDrop(_ ctx: CGContext, cx: CGFloat, cy: CGFloat, r: CGFloat, color: CGColor) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx, y: cy - r * 2.0))
        path.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + r * 0.35, y: cy - r * 0.85))
        path.addLine(to: CGPoint(x: cx - r, y: cy))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - r * 2.0), control: CGPoint(x: cx - r * 0.35, y: cy - r * 0.85))
        path.closeSubpath()

        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
    }

    static func drawWeatherAlertBanner(_ ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        guard let weather = snap.weather else { return }
        let uptime = rc.signals.nowUptime > 0 ? rc.signals.nowUptime : snap.uptime
        let alpha = CGFloat(weather.bannerAlpha(atUptime: uptime))
        guard alpha > 0.01 else { return }

        let isNavigating = snap.navigation.map { $0.status == .navigating || $0.status == .rerouting } ?? false
        let left: CGFloat = isNavigating ? 250 : 18
        let right: CGFloat = DashRenderContext.rightCardKeepout.minX - 12
        let avail = right - left
        guard avail >= 180 else { return }

        let h: CGFloat = 42
        let y: CGFloat = DashRenderContext.topBarKeepout.maxY + 8
        let w = min(avail, 408)
        let x = left + (avail - w) * 0.5

        let raining = weather.alertLevel >= .rainingNow
        let accent = raining ? rgba(1.0, 0.59, 0.16, alpha) : rgba(0.22, 0.74, 0.97, alpha)
        let bg = rgba(0.03, 0.05, 0.09, 0.92 * alpha)

        let rect = CGRect(x: x, y: y, width: w, height: h)
        fillRoundedRect(ctx, rect: rect, radius: 10, fill: bg, stroke: rgba(1, 1, 1, 0.14 * alpha), lineWidth: rc.strokeWidth(1.0))
        fillRoundedRect(ctx, rect: CGRect(x: x, y: y, width: 5, height: h), radius: 2.5, fill: accent)

        let dropR: CGFloat = 4.8
        let iconX = x + 26
        let iconY = y + h * 0.62
        drawRainDrop(ctx, cx: iconX - dropR * 1.4, cy: iconY - dropR * 0.55, r: dropR * 0.78, color: accent)
        drawRainDrop(ctx, cx: iconX + dropR * 0.85, cy: iconY, r: dropR, color: accent)

        let textX = x + 46
        let maxTextW = w - 58
        var fontSize: CGFloat = 17.5
        if measureTextWidth(weather.alertText, size: fontSize, weight: .bold) > maxTextW {
            fontSize = 15.0
        }
        drawText(
            ctx,
            weather.alertText,
            x: textX,
            y: y + (h - fontSize) * 0.5 - 1,
            size: fontSize,
            color: rgba(1, 1, 1, alpha),
            align: .left,
            weight: .bold
        )
    }

    static func drawTireGlyph(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: CGColor, lineWidth: CGFloat = 2.2) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.setFillColor(color)
        let inner = radius * 0.36
        ctx.fillEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
        ctx.restoreGState()
    }

    static func drawTirePressurePill(
        _ ctx: CGContext,
        rect: CGRect,
        tpms: TirePressureReading,
        lightMode: Bool = false,
        borderWidth: CGFloat = 1.4,
        glyphLineWidth: CGFloat? = nil
    ) {
        guard tpms.hasSamples else { return }
        let alert = tpms.hasAnyAlert
        let bg: CGColor = alert
            ? (lightMode ? hex(0xFEF2F2) : rgba(0.32, 0.06, 0.08, 0.94))
            : (lightMode ? hex(0xFFFFFF) : rgba(0.06, 0.10, 0.16, 0.92))
        let border: CGColor = alert
            ? hex(0xEF4444, alpha: 0.9)
            : (lightMode ? hex(0xCBD5E1) : rgba(0.24, 0.36, 0.50, 0.65))
        let iconCol: CGColor = alert
            ? hex(0xEF4444)
            : (lightMode ? hex(0x0284C7) : hex(0x38BDF8))
        let textCol: CGColor = alert
            ? (lightMode ? hex(0xB91C1C) : hex(0xFECACA))
            : (lightMode ? hex(0x0F172A) : hex(0xF8FAFC))

        fillRoundedRect(ctx, rect: rect, radius: rect.height / 2, fill: bg, stroke: border, lineWidth: alert ? max(1.6, borderWidth) : borderWidth)
        drawTireGlyph(ctx, center: CGPoint(x: rect.minX + 16, y: rect.midY), radius: 6.5, color: iconCol, lineWidth: glyphLineWidth ?? max(borderWidth, 2.2))
        drawText(ctx, tpms.compactBarSummary, x: rect.minX + 30, y: rect.midY - 8.5, size: 14, color: textCol, align: .left, weight: .bold)

        if let ft = tpms.frontTemperatureC, let rt = tpms.rearTemperatureC, ft.isFinite, rt.isFinite, rect.width >= 205 {
            let tempCol = (tpms.isFrontTempAlert || tpms.isRearTempAlert)
                ? hex(0xF97316)
                : (lightMode ? hex(0x64748B) : hex(0x94A3B8))
            let tempStr = String(format: "%.0f/%.0f°", ft, rt)
            drawText(ctx, tempStr, x: rect.maxX - 11, y: rect.midY - 7.5, size: 12.5, color: tempCol, align: .right, weight: .bold)
        }
    }
}
