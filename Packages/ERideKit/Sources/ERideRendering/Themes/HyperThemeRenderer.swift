import CoreGraphics
import ERideDomain
import Foundation

/// Theme 6: Hyperdrive (`hyper`) — 60-segment neon speed ring, rotating inner turbine, and warp starfield.
enum HyperThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        DashCanvas.fillLinearGradient(
            ctx,
            rect: CGRect(x: 0, y: 0, width: w, height: h),
            colors: fx.redlineActive
                ? [DashCanvas.hex(0x160514), DashCanvas.hex(0x0B0516), DashCanvas.hex(0x1E0812)]
                : [DashCanvas.hex(0x080716), DashCanvas.hex(0x05050F), DashCanvas.hex(0x0A081A)],
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: w, y: h)
        )

        let center = CGPoint(x: 300, y: 248)
        drawWarpStars(ctx, center: center, speedFrac: rc.speedFraction, phase: fx.wheelPhase, redline: fx.redlineActive, lineWidth: rc.strokeWidth(1.5))

        if fx.redlineGlow > 0.05 {
            let a = CGFloat(0.28 * fx.redlineGlow * (0.75 + 0.25 * sin(fx.animTime * 7.0)))
            DashCanvas.fillLinearGradient(
                ctx,
                rect: CGRect(x: 0, y: 0, width: 70, height: h),
                colors: [DashCanvas.rgba(1.0, 0.12, 0.30, a), DashCanvas.rgba(0, 0, 0, 0)],
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 70, y: 0)
            )
            DashCanvas.fillLinearGradient(
                ctx,
                rect: CGRect(x: 0, y: h - 70, width: w, height: 70),
                colors: [DashCanvas.rgba(0, 0, 0, 0), DashCanvas.rgba(1.0, 0.12, 0.30, a)],
                start: CGPoint(x: 0, y: h - 70),
                end: CGPoint(x: 0, y: h)
            )
        }

        DashCanvas.drawText(
            ctx,
            "HYPERDRIVE",
            x: 24,
            y: 58,
            size: 19,
            color: fx.redlineActive ? DashCanvas.hex(0xFF4D8D) : DashCanvas.hex(0x38BDF8),
            align: .left,
            weight: .italicBold,
            tracking: 1.5
        )
        DashCanvas.drawText(ctx, snap.headingFormatted, x: 24, y: 86, size: 13.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)

        drawVerticalBatteryColumn(ctx, x: 24, y: 122, snap: snap)
        drawHyperRing(ctx, center: center, rc: rc)

        DashCanvas.drawSourcePill(ctx, rect: CGRect(x: 462, y: 58, width: 146, height: 30), origin: snap.primaryOrigin, lineWidth: rc.strokeWidth(1.2))
        drawVerticalGBar(ctx, centerX: 586, topY: 122, height: 134, gValue: fx.displayedG, rc: rc)

        let card = CGRect(x: 512, y: 282, width: 318, height: 180)
        DashCanvas.fillRoundedRect(
            ctx,
            rect: card,
            radius: 10,
            fill: DashCanvas.rgba(0.05, 0.07, 0.14, 0.88),
            stroke: fx.redlineActive ? DashCanvas.hex(0xFF4D8D, alpha: 0.7) : DashCanvas.hex(0x38BDF8, alpha: 0.65),
            lineWidth: rc.strokeWidth(1.4)
        )

        DashCanvas.drawText(ctx, "里程", x: card.minX + 18, y: card.minY + 12, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, String(format: "%.2f", snap.tripDistanceKm.isFinite ? snap.tripDistanceKm : 0), x: card.minX + 18, y: card.minY + 32, size: 22, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)

        DashCanvas.drawText(ctx, "计时", x: card.minX + 118, y: card.minY + 12, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, snap.durationFormatted, x: card.minX + 118, y: card.minY + 32, size: 22, color: DashCanvas.hex(0x22D3EE), align: .left, weight: .heavy)

        DashCanvas.drawText(ctx, "极速", x: card.minX + 224, y: card.minY + 12, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), x: card.minX + 224, y: card.minY + 32, size: 22, color: snap.maxSpeedKmh.isFinite ? DashCanvas.hex(0xF472B6) : muted, align: .left, weight: .heavy)

        DashCanvas.drawText(ctx, "速度曲线", x: card.minX + 18, y: card.minY + 66, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, String(format: "均速 %.1f km/h", snap.avgSpeedKmh.isFinite ? snap.avgSpeedKmh : 0), x: card.maxX - 16, y: card.minY + 66, size: 13, color: DashCanvas.hex(0x22D3EE), align: .right, weight: .bold)

        DashCanvas.drawSparkline(
            ctx,
            rect: CGRect(x: card.minX + 16, y: card.minY + 90, width: card.width - 32, height: 74),
            values: snap.speedHistory,
            maxScale: Double(rc.maxSpeedScale),
            lineColor: DashCanvas.hex(0xEC4899),
            fillTopColor: DashCanvas.rgba(0.85, 0.25, 0.65, 0.35),
            strokeWidth: rc.strokeWidth(2.6),
            baselineWidth: rc.strokeWidth(1.0)
        )
    }

    private static func drawWarpStars(_ ctx: CGContext, center: CGPoint, speedFrac: CGFloat, phase: Double, redline: Bool, lineWidth: CGFloat) {
        let lenScale = 12.0 + speedFrac * 62.0
        for i in 0..<24 {
            let angle = CGFloat(i) * (2 * .pi / 24.0) + 0.13
            let baseDist = CGFloat((phase * 42.0 + Double(i) * 37.0).truncatingRemainder(dividingBy: 260.0)) + 150
            let p1 = CGPoint(x: center.x + cos(angle) * baseDist, y: center.y + sin(angle) * baseDist)
            let p2 = CGPoint(x: center.x + cos(angle) * (baseDist + lenScale), y: center.y + sin(angle) * (baseDist + lenScale))
            let col = redline ? DashCanvas.rgba(1.0, 0.25, 0.55, 0.25) : DashCanvas.rgba(0.28, 0.72, 1.0, 0.22)
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: col, width: lineWidth, cap: .round)
        }
    }

    private static func drawVerticalBatteryColumn(_ ctx: CGContext, x: CGFloat, y: CGFloat, snap: UnifiedRideSnapshot) {
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)
        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        DashCanvas.drawText(ctx, "车电", x: x, y: y, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let batText = batOpt.map { String(format: "%.0f%%", $0) } ?? "--%"
        DashCanvas.drawText(ctx, batText, x: x, y: y + 18, size: 22, color: batOpt != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .left, weight: .heavy)

        let totalBars = 14
        let litBars = DashCanvas.safeRoundedInt((batOpt ?? 0) / 100.0 * Double(totalBars), min: 0, max: totalBars)
        let colY = y + 54
        for i in 0..<totalBars {
            let idxFromBottom = totalBars - 1 - i
            let barRect = CGRect(x: x + 2, y: colY + CGFloat(i) * 14, width: 42, height: 10)
            let isLit = idxFromBottom < litBars && batOpt != nil
            let fill: CGColor
            if !isLit {
                fill = DashCanvas.rgba(1, 1, 1, 0.08)
            } else if (batOpt ?? 100) <= 20 {
                fill = DashCanvas.hex(0xEF4444)
            } else {
                fill = DashCanvas.hex(0x10B981)
            }
            DashCanvas.fillRoundedRect(ctx, rect: barRect, radius: 3, fill: fill)
        }

        let rngOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        DashCanvas.drawText(ctx, "续航", x: x, y: colY + 206, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let rngText = rngOpt.map { String(format: "%.0f km", $0) } ?? "-- km"
        DashCanvas.drawText(ctx, rngText, x: x, y: colY + 226, size: 20, color: rngOpt != nil ? DashCanvas.hex(0x34D399) : muted, align: .left, weight: .heavy)
    }

    private static func drawHyperRing(_ ctx: CGContext, center: CGPoint, rc: DashRenderContext) {
        let fx = rc.fx
        let snap = rc.snapshot
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)
        let startDeg: CGFloat = 135
        let sweepDeg: CGFloat = 270
        let segments = 60
        let outerR: CGFloat = 186
        let innerR: CGFloat = 160
        let litCount = DashCanvas.safeRoundedInt(rc.speedFraction * CGFloat(segments), min: 0, max: segments)
        let ringSegWidth = rc.strokeWidth(4.2)

        DashCanvas.strokeArc(ctx, center: center, radius: outerR + 8, startDeg: startDeg, endDeg: startDeg + sweepDeg, color: DashCanvas.rgba(0.22, 0.78, 0.95, 0.35), lineWidth: rc.strokeWidth(1.5))

        for i in 0..<segments {
            let frac = CGFloat(i) / CGFloat(segments - 1)
            let deg = startDeg + frac * sweepDeg
            let isLit = i < litCount
            let isRed = frac >= 0.80

            let p1 = DashCanvas.pointOnCircle(center: center, radius: innerR, deg: deg)
            let p2 = DashCanvas.pointOnCircle(center: center, radius: outerR, deg: deg)
            let col: CGColor
            if isLit {
                if frac < 0.45 {
                    col = DashCanvas.rgba(0.12 + frac * 0.9, 0.75 - frac * 0.6, 1.0, 1.0)
                } else if frac < 0.78 {
                    let t = (frac - 0.45) / 0.33
                    col = DashCanvas.rgba(0.55 + t * 0.45, 0.42 - t * 0.22, 1.0 - t * 0.3, 1.0)
                } else {
                    col = DashCanvas.hex(0xFF2D6F)
                }
            } else {
                col = isRed ? DashCanvas.rgba(0.55, 0.12, 0.22, 0.35) : DashCanvas.rgba(1, 1, 1, 0.08)
            }
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: col, width: ringSegWidth)
        }

        let headDeg = startDeg + rc.speedFraction * sweepDeg
        let headPt = DashCanvas.pointOnCircle(center: center, radius: (innerR + outerR) / 2, deg: headDeg)
        DashCanvas.fillRadialGlow(
            ctx,
            center: headPt,
            radius: 26,
            innerColor: fx.redlineActive ? DashCanvas.rgba(1.0, 0.2, 0.45, 0.85) : DashCanvas.rgba(0.85, 0.45, 1.0, 0.8),
            outerColor: DashCanvas.rgba(0, 0, 0, 0)
        )
        ctx.setFillColor(DashCanvas.hex(0xFFFFFF))
        ctx.fillEllipse(in: CGRect(x: headPt.x - 6, y: headPt.y - 6, width: 12, height: 12))

        let maxScale = rc.maxSpeedScale
        let step = maxScale >= 100 ? 20 : 10
        for v in stride(from: 0, through: maxScale, by: step) {
            let deg = startDeg + CGFloat(v) / CGFloat(maxScale) * sweepDeg
            let pt = DashCanvas.pointOnCircle(center: center, radius: innerR - 22, deg: deg)
            DashCanvas.drawText(ctx, "\(v)", x: pt.x, y: pt.y - 7, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)
        }

        let turbineDegOffset = CGFloat((fx.wheelPhase * 18.0).truncatingRemainder(dividingBy: 360))
        let turbineCol = fx.redlineActive ? DashCanvas.hex(0xFF3366, alpha: 0.8) : DashCanvas.hex(0xF59E0B, alpha: 0.72)
        let turbineWidth = rc.strokeWidth(3)
        for seg in 0..<12 {
            let a0 = turbineDegOffset + CGFloat(seg) * 30
            DashCanvas.strokeArc(ctx, center: center, radius: 118, startDeg: a0, endDeg: a0 + 16, color: turbineCol, lineWidth: turbineWidth)
        }

        let pSegs = 28
        let pLit = DashCanvas.safeRoundedInt(fx.powerFraction * Double(pSegs), min: 0, max: pSegs)
        let pSegWidth = rc.strokeWidth(3.5)
        for i in 0..<pSegs {
            let f = Double(i) / Double(pSegs - 1)
            let deg = 165 + CGFloat(f) * 210
            let p1 = DashCanvas.pointOnCircle(center: center, radius: 98, deg: deg)
            let p2 = DashCanvas.pointOnCircle(center: center, radius: 108, deg: deg)
            let col = i < pLit ? DashCanvas.powerColor(fraction: f) : DashCanvas.rgba(1, 1, 1, 0.08)
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: col, width: pSegWidth)
        }

        let tag = fx.redlineActive ? "W A R P" : "H Y P E R"
        DashCanvas.drawText(ctx, tag, x: center.x, y: center.y - 76, size: 13.5, color: fx.redlineActive ? DashCanvas.hex(0xFF4D6D) : DashCanvas.hex(0xC084FC), align: .center, weight: .bold, tracking: 2.0)

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedCol = !speedFmt.isAvailable ? muted : (fx.redlineActive ? DashCanvas.hex(0xFFE4E6) : DashCanvas.hex(0xF3E8FF))
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: center.x,
            y: center.y - 54,
            size: 96,
            color: speedCol,
            align: .center,
            weight: .italicBold,
            glowColor: speedFmt.isAvailable ? (fx.redlineActive ? DashCanvas.hex(0xFF2D55) : DashCanvas.hex(0xA855F7)) : nil,
            glowRadius: 16
        )
        DashCanvas.drawText(ctx, "K M / H", x: center.x, y: center.y + 46, size: 13.5, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .bold, tracking: 1.5)

        let pStr: String
        let pCol: CGColor
        if snap.powerWatts != nil {
            pStr = "\(DashCanvas.formatPowerKW(fx.displayedPowerW)) kW"
            pCol = DashCanvas.hex(0xFFFFFF)
        } else if snap.longitudinalG != nil {
            pStr = String(format: "%+.2f G", fx.displayedG)
            pCol = DashCanvas.hex(0xFFFFFF)
        } else {
            pStr = "-- kW"
            pCol = muted
        }
        DashCanvas.drawText(ctx, pStr, x: center.x, y: center.y + 72, size: 22, color: pCol, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, fx.powerLevel.rawValue, x: center.x, y: center.y + 102, size: 13, color: fx.redlineActive ? DashCanvas.hex(0xFF2D55) : DashCanvas.hex(0xF59E0B), align: .center, weight: .bold, tracking: 2.0)
    }

    private static func drawVerticalGBar(_ ctx: CGContext, centerX: CGFloat, topY: CGFloat, height: CGFloat, gValue: Double, rc: DashRenderContext) {
        DashCanvas.drawText(ctx, "加速", x: centerX - 18, y: topY - 4, size: 12, color: DashCanvas.hex(0x34D399), align: .right, weight: .bold)
        DashCanvas.drawText(ctx, "制动", x: centerX - 18, y: topY + height - 10, size: 12, color: DashCanvas.hex(0xF43F5E), align: .right, weight: .bold)

        let barRect = CGRect(x: centerX - 7, y: topY, width: 14, height: height)
        DashCanvas.fillRoundedRect(ctx, rect: barRect, radius: 7, fill: DashCanvas.rgba(1, 1, 1, 0.08), stroke: DashCanvas.rgba(1, 1, 1, 0.14), lineWidth: rc.strokeWidth(1.0))

        let midY = barRect.midY
        let safeG = gValue.isFinite ? gValue : 0
        let norm = max(-0.8, min(0.8, safeG)) / 0.8
        let fillH = CGFloat(abs(norm)) * (height / 2 - 4)
        if fillH > 2 {
            let fRect = norm >= 0
                ? CGRect(x: barRect.minX + 2, y: midY - fillH, width: barRect.width - 4, height: fillH)
                : CGRect(x: barRect.minX + 2, y: midY, width: barRect.width - 4, height: fillH)
            let col = norm >= 0 ? DashCanvas.hex(0x10B981) : DashCanvas.hex(0xF43F5E)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 10, color: col)
            DashCanvas.fillRoundedRect(ctx, rect: fRect, radius: 5, fill: col)
            ctx.restoreGState()
        }
        DashCanvas.drawLine(ctx, from: CGPoint(x: centerX - 12, y: midY), to: CGPoint(x: centerX + 12, y: midY), color: DashCanvas.hex(0xFFFFFF), width: rc.strokeWidth(2.0))

        DashCanvas.drawText(ctx, String(format: "%+.2f", safeG), x: centerX - 18, y: midY - 12, size: 22, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .heavy)
        DashCanvas.drawText(ctx, "G", x: centerX - 18, y: midY + 14, size: 13, color: DashCanvas.hex(0x94A3B8), align: .right, weight: .bold)
    }
}
