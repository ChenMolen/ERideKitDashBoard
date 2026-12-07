import CoreGraphics
import ERideDomain
import Foundation

/// Theme 7: Moto Pro (`motopro`) — stepped G-force ladder, speed ribbon, and bottom info capsules.
enum MotoProThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        ctx.setFillColor(DashCanvas.hex(0x05080D))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let stripeColors = [DashCanvas.hex(0x38BDF8), DashCanvas.hex(0x2563EB), DashCanvas.hex(0xEF4444)]
        for (idx, col) in stripeColors.enumerated() {
            let sx: CGFloat = 24 + CGFloat(idx) * 11
            let p = CGMutablePath()
            p.move(to: CGPoint(x: sx, y: 82)); p.addLine(to: CGPoint(x: sx + 5, y: 60))
            p.addLine(to: CGPoint(x: sx + 12, y: 60)); p.addLine(to: CGPoint(x: sx + 7, y: 82))
            p.closeSubpath()
            ctx.addPath(p); ctx.setFillColor(col); ctx.fillPath()
        }
        DashCanvas.drawText(ctx, "动态 PRO", x: 64, y: 60, size: 21, color: DashCanvas.hex(0x38BDF8), align: .left, weight: .italicBold)

        let srcDot = DashCanvas.domainColor(for: snap.primaryOrigin?.domain)
        let srcLabel = snap.primaryOrigin?.displayLabel ?? "待连接"
        ctx.setFillColor(srcDot)
        ctx.fillEllipse(in: CGRect(x: 24, y: 94, width: 8, height: 8))
        DashCanvas.drawText(ctx, srcLabel, x: 38, y: 91, size: 13.5, color: snap.primaryOrigin == nil ? muted : DashCanvas.hex(0x4ADE80), align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "里程", x: 200, y: 65, size: 13.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let tripDist = snap.tripDistanceKm.isFinite ? max(0, snap.tripDistanceKm) : 0
        DashCanvas.drawText(ctx, String(format: "%.2f", tripDist), x: 294, y: 58, size: 24, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawText(ctx, "km", x: 374, y: 68, size: 13.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, "航向  \(snap.headingFormatted)", x: 200, y: 91, size: 13.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)

        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        drawBatteryIcon(ctx, rect: CGRect(x: 456, y: 62, width: 36, height: 18), percent: batOpt, lineWidth: rc.strokeWidth(1.8))
        let batStr = batOpt.map { String(format: "%.0f%%", $0) } ?? "--%"
        DashCanvas.drawText(ctx, batStr, x: 500, y: 60, size: 22, color: batOpt != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .left, weight: .heavy)

        let rngOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let rngStr = rngOpt.map { String(format: "续航 %.0f km", $0) } ?? "续航 --"
        DashCanvas.drawText(ctx, rngStr, x: 456, y: 91, size: 14, color: rngOpt != nil ? DashCanvas.hex(0x4ADE80) : muted, align: .left, weight: .bold)

        DashCanvas.drawLine(ctx, from: CGPoint(x: 24, y: 114), to: CGPoint(x: 602, y: 114), color: DashCanvas.hex(0x06B6D4), width: rc.strokeWidth(2.0), glowColor: DashCanvas.hex(0x06B6D4), glowRadius: 6)

        drawSteppedGLadder(ctx, x: 24, y: 126, gValue: fx.displayedG)

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedCol = !speedFmt.isAvailable ? muted : (fx.redlineActive ? DashCanvas.hex(0xFF4D5E) : DashCanvas.hex(0xFFFFFF))
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: 288,
            y: 120,
            size: 136,
            color: speedCol,
            align: .center,
            weight: .italicBold,
            glowColor: speedFmt.isAvailable ? (fx.redlineActive ? DashCanvas.hex(0xEF4444) : DashCanvas.rgba(0.22, 0.78, 1.0, 0.3)) : nil,
            glowRadius: 12
        )
        DashCanvas.drawText(ctx, "km/h", x: 396, y: 226, size: 19, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)

        let badgeChar: String
        let badgeCol: CGColor
        switch fx.powerLevel {
        case .max:   badgeChar = "S+"; badgeCol = DashCanvas.hex(0xEF4444)
        case .boost: badgeChar = "B";  badgeCol = DashCanvas.hex(0xF97316)
        case .sport: badgeChar = "S";  badgeCol = DashCanvas.hex(0xF59E0B)
        case .regen: badgeChar = "R";  badgeCol = DashCanvas.hex(0x10B981)
        default:     badgeChar = "E";  badgeCol = DashCanvas.hex(0x38BDF8)
        }
        let box = CGMutablePath()
        box.move(to: CGPoint(x: 412, y: 126)); box.addLine(to: CGPoint(x: 454, y: 126))
        box.addLine(to: CGPoint(x: 446, y: 168)); box.addLine(to: CGPoint(x: 404, y: 168))
        box.closeSubpath()
        ctx.addPath(box); ctx.setFillColor(DashCanvas.withAlpha(badgeCol, 0.16)); ctx.fillPath()
        ctx.addPath(box); ctx.setStrokeColor(badgeCol); ctx.setLineWidth(rc.strokeWidth(2.2)); ctx.strokePath()
        DashCanvas.drawText(ctx, badgeChar, x: 429, y: 133, size: 25, color: badgeCol, align: .center, weight: .italicBold)

        drawMiniPowerArc(ctx, center: CGPoint(x: 530, y: 194), radius: 56, rc: rc)
        drawSteppedSpeedRibbon(ctx, rc: rc)
        drawBottomCapsules(ctx, rc: rc)
    }

    private static func drawBatteryIcon(_ ctx: CGContext, rect: CGRect, percent: Double?, lineWidth: CGFloat) {
        let strokeCol = percent != nil ? DashCanvas.hex(0xCBD5E1) : DashCanvas.hex(DashCanvas.mutedSlateHex)
        DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 3, fill: nil, stroke: strokeCol, lineWidth: lineWidth)
        ctx.setFillColor(strokeCol)
        ctx.fill(CGRect(x: rect.maxX + 1, y: rect.midY - 4, width: 3.5, height: 8))
        guard let percent else { return }
        let fillW = max(0, (rect.width - 6) * CGFloat(max(0, min(1, percent / 100))))
        let col = percent <= 20 ? DashCanvas.hex(0xEF4444) : DashCanvas.hex(0x84CC16)
        DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: rect.minX + 3, y: rect.minY + 3, width: fillW, height: rect.height - 6), radius: 1.5, fill: col)
    }

    private static func drawSteppedGLadder(_ ctx: CGContext, x: CGFloat, y: CGFloat, gValue: Double) {
        let safeG = gValue.isFinite ? gValue : 0
        let isAcc = safeG >= 0
        DashCanvas.drawText(ctx, isAcc ? "加速" : "制动", x: x, y: y, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "%+.2fG", safeG), x: x + 124, y: y, size: 15, color: isAcc ? DashCanvas.hex(0x22D3EE) : DashCanvas.hex(0xF43F5E), align: .right, weight: .heavy)

        let bars = 9
        let lit = DashCanvas.safeRoundedInt(min(0.8, abs(safeG)) / 0.8 * Double(bars), min: 0, max: bars)
        for i in 0..<bars {
            let fromBottom = bars - 1 - i
            let barW = 24 + CGFloat(fromBottom) * 8.0
            let by = y + 26 + CGFloat(i) * 11.5
            let bx = x + 90 - barW
            let isLit = fromBottom < lit
            let col = isLit ? (isAcc ? DashCanvas.hex(0x22D3EE) : DashCanvas.hex(0xF43F5E)) : DashCanvas.rgba(1, 1, 1, 0.12)
            ctx.setFillColor(col)
            ctx.fill(CGRect(x: bx, y: by, width: barW, height: 7.5))
        }
        DashCanvas.drawText(ctx, "0.8", x: x + 98, y: y + 24, size: 11.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, "0.4", x: x + 98, y: y + 70, size: 11.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, "0", x: x + 98, y: y + 116, size: 11.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
    }

    private static func drawMiniPowerArc(_ ctx: CGContext, center: CGPoint, radius: CGFloat, rc: DashRenderContext) {
        let fx = rc.fx
        let snap = rc.snapshot
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)
        let segs = 20
        let lit = DashCanvas.safeRoundedInt(fx.powerFraction * Double(segs), min: 0, max: segs)
        let segWidth = rc.strokeWidth(4.5)
        for i in 0..<segs {
            let f = Double(i) / Double(segs - 1)
            let deg = 175 + CGFloat(f) * 205
            let p1 = DashCanvas.pointOnCircle(center: center, radius: radius - 11, deg: deg)
            let p2 = DashCanvas.pointOnCircle(center: center, radius: radius, deg: deg)
            let col = i < lit ? DashCanvas.powerColor(fraction: f) : DashCanvas.rgba(1, 1, 1, 0.10)
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: col, width: segWidth)
        }
        DashCanvas.strokeArc(
            ctx,
            center: center,
            radius: radius - 5,
            startDeg: 140,
            endDeg: 172,
            color: fx.regenFraction > 0.05 ? DashCanvas.hex(0x10B981) : DashCanvas.rgba(0.1, 0.6, 0.4, 0.2),
            lineWidth: rc.strokeWidth(7)
        )

        let pKW: String
        let pCol: CGColor
        let unitLabel: String
        if snap.powerWatts != nil {
            pKW = DashCanvas.formatPowerKW(fx.displayedPowerW)
            pCol = DashCanvas.hex(0xFFFFFF)
            unitLabel = "\(fx.powerLevel.rawValue) kW"
        } else if snap.longitudinalG != nil {
            pKW = String(format: "%+.1f", fx.displayedG)
            pCol = DashCanvas.hex(0xFFFFFF)
            unitLabel = "G-FORCE"
        } else {
            pKW = "--"
            pCol = muted
            unitLabel = "POWER kW"
        }
        DashCanvas.drawText(ctx, pKW, x: center.x, y: center.y - 16, size: 26, color: pCol, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, unitLabel, x: center.x, y: center.y + 16, size: 11.5, color: DashCanvas.hex(0xF59E0B), align: .center, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "-%.0fW  峰值 %.1fkW", snap.peakRegenWatts, snap.peakPowerWatts / 1000.0), x: center.x, y: center.y + 42, size: 11, color: DashCanvas.hex(0x4ADE80), align: .center, weight: .bold)
    }

    private static func drawSteppedSpeedRibbon(_ ctx: CGContext, rc: DashRenderContext) {
        let maxScale = rc.maxSpeedScale
        let frac = rc.speedFraction

        func ribbonY(_ t: CGFloat) -> CGFloat {
            if t <= 0.17 { return 366 }
            if t <= 0.25 {
                let u = (t - 0.17) / 0.08
                return 366 - u * 48
            }
            return 318
        }

        let xStart: CGFloat = 54
        let xSpan: CGFloat = 744
        let botY: CGFloat = 400
        let slant: CGFloat = 18

        let steps = 40
        for i in 0..<steps {
            let t0 = CGFloat(i) / CGFloat(steps)
            let t1 = CGFloat(i + 1) / CGFloat(steps)
            let x0 = xStart + t0 * xSpan
            let x1 = xStart + t1 * xSpan + (i < steps - 1 ? 0.9 : 0)
            let y0 = ribbonY(t0)
            let y1 = ribbonY(t1)

            let quad = CGMutablePath()
            quad.move(to: CGPoint(x: x0 + slant, y: y0))
            quad.addLine(to: CGPoint(x: x1 + slant, y: y1))
            quad.addLine(to: CGPoint(x: x1, y: botY))
            quad.addLine(to: CGPoint(x: x0, y: botY))
            quad.closeSubpath()

            let isLit = t1 <= frac + 0.004 && rc.snapshot.speedKmh != nil
            let col: CGColor
            if isLit {
                if t0 >= 0.75 {
                    col = DashCanvas.hex(0xEF4444)
                } else {
                    col = DashCanvas.rgba(0.10 + t0 * 0.45, 0.62 + t0 * 0.30, 0.96, 1.0)
                }
            } else {
                if t0 >= 0.87 { col = DashCanvas.hex(0x4F1522) }
                else if t0 >= 0.75 { col = DashCanvas.hex(0x522A16) }
                else { col = DashCanvas.hex(0x161D26) }
            }
            ctx.addPath(quad); ctx.setFillColor(col); ctx.fillPath()
        }

        let whiteLine = CGMutablePath()
        whiteLine.move(to: CGPoint(x: 24, y: 360))
        whiteLine.addLine(to: CGPoint(x: xStart + 0.17 * xSpan + slant, y: 360))
        whiteLine.addLine(to: CGPoint(x: xStart + 0.25 * xSpan + slant, y: 312))
        whiteLine.addLine(to: CGPoint(x: xStart + 0.75 * xSpan + slant, y: 312))
        ctx.saveGState()
        ctx.setStrokeColor(DashCanvas.hex(0xFFFFFF)); ctx.setLineWidth(rc.strokeWidth(3.5)); ctx.setLineJoin(.round)
        ctx.addPath(whiteLine); ctx.strokePath()
        ctx.restoreGState()

        DashCanvas.drawLine(
            ctx,
            from: CGPoint(x: xStart + 0.75 * xSpan + slant, y: 312),
            to: CGPoint(x: xStart + xSpan + slant, y: 312),
            color: DashCanvas.hex(0xEF4444),
            width: rc.strokeWidth(4),
            glowColor: DashCanvas.hex(0xEF4444),
            glowRadius: 6
        )

        let tickStep = maxScale >= 100 ? 20 : 10
        for v in stride(from: 0, through: maxScale, by: tickStep) {
            let t = CGFloat(v) / CGFloat(maxScale)
            let tx = xStart + t * xSpan + slant
            let ty = ribbonY(t) - 34
            let isRed = t >= 0.75
            DashCanvas.drawText(
                ctx,
                "\(v)",
                x: tx,
                y: ty,
                size: 22,
                color: isRed ? DashCanvas.hex(0xFF4D5E) : DashCanvas.hex(0xE2E8F0),
                align: .center,
                weight: .italicBold,
                glowColor: isRed ? DashCanvas.hex(0xEF4444) : nil,
                glowRadius: 6
            )
        }
    }

    private static func drawBottomCapsules(_ ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let yTop: CGFloat = 416
        let yBot: CGFloat = 462
        let strokeW = rc.strokeWidth(1.5)

        func drawSlantBox(_ x0: CGFloat, _ x1: CGFloat, fill: CGColor, stroke: CGColor?) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x0 + 12, y: yTop)); p.addLine(to: CGPoint(x: x1 + 12, y: yTop))
            p.addLine(to: CGPoint(x: x1, y: yBot)); p.addLine(to: CGPoint(x: x0, y: yBot))
            p.closeSubpath()
            ctx.addPath(p); ctx.setFillColor(fill); ctx.fillPath()
            if let stroke { ctx.addPath(p); ctx.setStrokeColor(stroke); ctx.setLineWidth(strokeW); ctx.strokePath() }
        }

        drawSlantBox(20, 82, fill: DashCanvas.hex(0x0284C7), stroke: nil)
        drawSlantBox(82, 276, fill: DashCanvas.hex(0xF8FAFC), stroke: nil)
        DashCanvas.drawText(ctx, "计时", x: 56, y: yTop + 14, size: 15, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .bold)
        DashCanvas.drawText(ctx, snap.durationFormatted, x: 256, y: yTop + 10, size: 24, color: DashCanvas.hex(0x0F172A), align: .right, weight: .heavy)

        drawSlantBox(288, 548, fill: DashCanvas.hex(0x0F172A), stroke: DashCanvas.hex(0x94A3B8, alpha: 0.6))
        DashCanvas.drawText(ctx, "极速", x: 312, y: yTop + 14, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "%.1f km/h", snap.maxSpeedKmh.isFinite ? snap.maxSpeedKmh : 0), x: 534, y: yTop + 11, size: 22, color: DashCanvas.hex(0xF59E0B), align: .right, weight: .heavy)

        drawSlantBox(560, 818, fill: DashCanvas.hex(0x0F172A), stroke: DashCanvas.hex(0x94A3B8, alpha: 0.6))
        DashCanvas.drawText(ctx, "均速", x: 584, y: yTop + 14, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "%.1f km/h", snap.avgSpeedKmh.isFinite ? snap.avgSpeedKmh : 0), x: 804, y: yTop + 11, size: 22, color: DashCanvas.hex(0x38BDF8), align: .right, weight: .heavy)
    }
}
