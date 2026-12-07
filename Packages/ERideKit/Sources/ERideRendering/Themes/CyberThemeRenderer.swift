import CoreGraphics
import ERideDomain
import Foundation

/// Theme 8: Cyber Neon (`cyber`) — 3-card layout with segmented speed arc and live speed sparkline.
enum CyberThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        DashCanvas.fillLinearGradient(
            ctx,
            rect: CGRect(x: 0, y: 0, width: w, height: h),
            colors: [DashCanvas.hex(0x050A12), DashCanvas.hex(0x07101C), DashCanvas.hex(0x04080F)],
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: w, y: h)
        )

        DashCanvas.drawLine(ctx, from: CGPoint(x: 0, y: 48), to: CGPoint(x: 608, y: 48), color: DashCanvas.hex(0x0EA5E9, alpha: 0.4), width: rc.strokeWidth(1.5))
        DashCanvas.drawSourcePill(ctx, rect: CGRect(x: 274, y: 58, width: 282, height: 30), origin: snap.primaryOrigin, rightText: snap.headingFormatted, lineWidth: rc.strokeWidth(1.2))

        let cardFill = DashCanvas.hex(0x0A1220, alpha: 0.92)
        let cardBorder = DashCanvas.hex(0x1E3A5F, alpha: 0.85)
        let cardStrokeW = rc.strokeWidth(1.3)

        let powerCard = CGRect(x: 18, y: 62, width: 204, height: 196)
        DashCanvas.fillRoundedRect(ctx, rect: powerCard, radius: 14, fill: cardFill, stroke: cardBorder, lineWidth: cardStrokeW)
        DashCanvas.drawText(ctx, "电机功率", x: powerCard.minX + 14, y: powerCard.minY + 12, size: 13, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, fx.powerLevel.rawValue, x: powerCard.maxX - 14, y: powerCard.minY + 12, size: 13, color: DashCanvas.hex(0xF59E0B), align: .right, weight: .heavy)

        let pCenter = CGPoint(x: powerCard.midX, y: powerCard.minY + 114)
        let pSegs = 22
        let pLit = DashCanvas.safeRoundedInt(fx.powerFraction * Double(pSegs), min: 0, max: pSegs)
        let pSegWidth = rc.strokeWidth(4.5)
        for i in 0..<pSegs {
            let f = Double(i) / Double(pSegs - 1)
            let deg = 175 + CGFloat(f) * 205
            let p1 = DashCanvas.pointOnCircle(center: pCenter, radius: 52, deg: deg)
            let p2 = DashCanvas.pointOnCircle(center: pCenter, radius: 66, deg: deg)
            let col = i < pLit ? DashCanvas.powerColor(fraction: f) : DashCanvas.rgba(1, 1, 1, 0.08)
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: col, width: pSegWidth)
        }

        let pText: String
        let pUnit: String
        let pCol: CGColor
        if snap.powerWatts != nil {
            pText = DashCanvas.formatPowerKW(fx.displayedPowerW)
            pUnit = "kW"
            pCol = DashCanvas.hex(0xFFFFFF)
        } else if snap.longitudinalG != nil {
            pText = String(format: "%+.1f", fx.displayedG)
            pUnit = "G"
            pCol = DashCanvas.hex(0xFFFFFF)
        } else {
            pText = "--"
            pUnit = "kW"
            pCol = muted
        }
        DashCanvas.drawText(ctx, pText, x: pCenter.x, y: pCenter.y - 18, size: 30, color: pCol, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, pUnit, x: pCenter.x, y: pCenter.y + 18, size: 13, color: DashCanvas.hex(0xF59E0B), align: .center, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "峰值 %.1fkW", snap.peakPowerWatts / 1000.0), x: powerCard.minX + 14, y: powerCard.maxY - 26, size: 12, color: DashCanvas.hex(0xFB923C), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "回收 -%.0fW", snap.peakRegenWatts), x: powerCard.maxX - 14, y: powerCard.maxY - 26, size: 12, color: DashCanvas.hex(0x34D399), align: .right, weight: .bold)

        let tripCard = CGRect(x: 18, y: 272, width: 204, height: 192)
        DashCanvas.fillRoundedRect(ctx, rect: tripCard, radius: 14, fill: cardFill, stroke: cardBorder, lineWidth: cardStrokeW)
        DashCanvas.drawText(ctx, "本次骑行 TRIP", x: tripCard.minX + 14, y: tripCard.minY + 14, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .bold)
        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        let batBadge = batOpt.map { String(format: "车电 %.0f%%", $0) } ?? "车电 --"
        DashCanvas.drawText(ctx, batBadge, x: tripCard.maxX - 14, y: tripCard.minY + 14, size: 12.5, color: batOpt != nil ? DashCanvas.hex(0x4ADE80) : muted, align: .right, weight: .bold)

        let rngOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let rows: [(String, String, CGColor)] = [
            ("里程", String(format: "%.2f km", snap.tripDistanceKm.isFinite ? snap.tripDistanceKm : 0), DashCanvas.hex(0xFFFFFF)),
            ("时长", snap.durationFormatted, DashCanvas.hex(0x22D3EE)),
            ("续航", rngOpt.map { String(format: "%.1f km", $0) } ?? "-- km", rngOpt != nil ? DashCanvas.hex(0x4ADE80) : muted)
        ]
        for (idx, row) in rows.enumerated() {
            let ry = tripCard.minY + 54 + CGFloat(idx) * 44
            if idx > 0 {
                DashCanvas.drawLine(ctx, from: CGPoint(x: tripCard.minX + 14, y: ry - 10), to: CGPoint(x: tripCard.maxX - 14, y: ry - 10), color: DashCanvas.rgba(1, 1, 1, 0.08), width: rc.strokeWidth(1.0))
            }
            DashCanvas.drawText(ctx, row.0, x: tripCard.minX + 14, y: ry + 4, size: 13.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
            DashCanvas.drawText(ctx, row.1, x: tripCard.maxX - 14, y: ry, size: 20, color: row.2, align: .right, weight: .heavy)
        }

        let c = CGPoint(x: 416, y: 264)
        let segCount = 44
        let litSegs = DashCanvas.safeRoundedInt(rc.speedFraction * CGFloat(segCount), min: 0, max: segCount)
        let speedSegWidth = rc.strokeWidth(5.5)
        DashCanvas.strokeArc(ctx, center: c, radius: 158, startDeg: 135, endDeg: 405, color: DashCanvas.rgba(0.15, 0.55, 0.78, 0.25), lineWidth: rc.strokeWidth(1.5))
        for i in 0..<segCount {
            let f = CGFloat(i) / CGFloat(segCount - 1)
            let deg = 135 + f * 270
            let p1 = DashCanvas.pointOnCircle(center: c, radius: 132, deg: deg)
            let p2 = DashCanvas.pointOnCircle(center: c, radius: 150, deg: deg)
            let col: CGColor
            if i < litSegs {
                col = f >= 0.80 ? DashCanvas.hex(0xEF4444) : DashCanvas.rgba(0.05 + f * 0.2, 0.85 - f * 0.35, 1.0, 1.0)
            } else {
                col = DashCanvas.rgba(1, 1, 1, 0.08)
            }
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: col, width: speedSegWidth)
        }

        let tipDeg = 135 + rc.speedFraction * 270
        let tipPt = DashCanvas.pointOnCircle(center: c, radius: 141, deg: tipDeg)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: DashCanvas.hex(0x38BDF8))
        ctx.setFillColor(DashCanvas.hex(0xFFFFFF))
        ctx.fillEllipse(in: CGRect(x: tipPt.x - 5, y: tipPt.y - 5, width: 10, height: 10))
        ctx.restoreGState()

        let step = rc.maxSpeedScale >= 100 ? 20 : 10
        for v in stride(from: 0, through: rc.maxSpeedScale, by: step) {
            let deg = 135 + CGFloat(v) / CGFloat(rc.maxSpeedScale) * 270
            let pt = DashCanvas.pointOnCircle(center: c, radius: 112, deg: deg)
            DashCanvas.drawText(ctx, "\(v)", x: pt.x, y: pt.y - 7, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .bold)
        }

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: c.x,
            y: c.y - 46,
            size: 88,
            color: speedFmt.isAvailable ? DashCanvas.hex(0xFFFFFF) : muted,
            align: .center,
            weight: .heavy,
            glowColor: speedFmt.isAvailable ? DashCanvas.hex(0x38BDF8, alpha: 0.45) : nil,
            glowRadius: 12
        )
        DashCanvas.drawText(ctx, "K M / H", x: c.x, y: c.y + 52, size: 15, color: DashCanvas.hex(0x22D3EE), align: .center, weight: .bold, tracking: 1.5)

        DashCanvas.drawGForceBar(
            ctx,
            rect: CGRect(x: 298, y: 382, width: 236, height: 22),
            gValue: fx.displayedG,
            centerTickWidth: rc.strokeWidth(2.0)
        )

        let rightCard = CGRect(x: 616, y: 272, width: 214, height: 192)
        DashCanvas.fillRoundedRect(ctx, rect: rightCard, radius: 14, fill: cardFill, stroke: cardBorder, lineWidth: cardStrokeW)
        DashCanvas.drawText(ctx, "极速 MAX", x: rightCard.minX + 14, y: rightCard.minY + 14, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), x: rightCard.minX + 14, y: rightCard.minY + 34, size: 24, color: DashCanvas.hex(0xF59E0B), align: .left, weight: .heavy)

        DashCanvas.drawText(ctx, "均速 AVG", x: rightCard.midX + 8, y: rightCard.minY + 14, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.1f"), x: rightCard.midX + 8, y: rightCard.minY + 34, size: 24, color: DashCanvas.hex(0x38BDF8), align: .left, weight: .heavy)

        DashCanvas.drawLine(ctx, from: CGPoint(x: rightCard.minX + 14, y: rightCard.minY + 72), to: CGPoint(x: rightCard.maxX - 14, y: rightCard.minY + 72), color: DashCanvas.rgba(1, 1, 1, 0.1), width: rc.strokeWidth(1.0))

        DashCanvas.drawSparkline(
            ctx,
            rect: CGRect(x: rightCard.minX + 14, y: rightCard.minY + 86, width: rightCard.width - 28, height: 88),
            values: snap.speedHistory,
            maxScale: Double(rc.maxSpeedScale),
            lineColor: DashCanvas.hex(0x22D3EE),
            fillTopColor: DashCanvas.rgba(0.10, 0.72, 0.90, 0.30),
            strokeWidth: rc.strokeWidth(2.6),
            baselineWidth: rc.strokeWidth(1.0)
        )
    }
}
