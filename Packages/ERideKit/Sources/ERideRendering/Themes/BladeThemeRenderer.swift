import CoreGraphics
import ERideDomain
import Foundation

/// Theme 4: Blade Sport (`blade`) — black/amber motorsport TFT layout with hockey-stick power bar.
enum BladeThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        ctx.setFillColor(DashCanvas.hex(0x030304))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        DashCanvas.drawText(ctx, rc.currentTimeString, x: 28, y: 56, size: 28, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawText(ctx, "里程", x: 446, y: 65, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let tripDist = snap.tripDistanceKm.isFinite ? max(0, snap.tripDistanceKm) : 0
        DashCanvas.drawText(ctx, String(format: "%.1f", tripDist), x: 564, y: 58, size: 27, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .heavy)
        DashCanvas.drawText(ctx, "km", x: 570, y: 68, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)

        DashCanvas.fillLinearGradient(
            ctx,
            rect: CGRect(x: 24, y: 98, width: 580, height: 2),
            colors: [DashCanvas.rgba(0.96, 0.58, 0.08, 0.1), DashCanvas.hex(0xF59E0B), DashCanvas.rgba(0.96, 0.58, 0.08, 0.1)],
            start: CGPoint(x: 24, y: 99),
            end: CGPoint(x: 604, y: 99)
        )

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedCol = !speedFmt.isAvailable ? muted : (fx.redlineActive ? DashCanvas.hex(0xFFE4E6) : DashCanvas.hex(0xFFFFFF))
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: 248,
            y: 100,
            size: 142,
            color: speedCol,
            align: .center,
            weight: .italicBold,
            glowColor: (speedFmt.isAvailable && fx.redlineActive) ? DashCanvas.hex(0xEF4444, alpha: 0.6) : nil,
            glowRadius: 12
        )
        DashCanvas.drawText(ctx, "km/h", x: 388, y: 126, size: 17, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .italicBold)

        if snap.powerWatts != nil {
            DashCanvas.drawText(ctx, "功率", x: 446, y: 214, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
            let pColor = fx.redlineActive ? DashCanvas.hex(0xFCA5A5) : DashCanvas.hex(0xFFFFFF)
            DashCanvas.drawText(ctx, DashCanvas.formatPowerWatts(fx.displayedPowerW), x: 582, y: 196, size: 36, color: pColor, align: .right, weight: .italicBold)
            DashCanvas.drawText(ctx, "W", x: 588, y: 215, size: 15, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)

            DashCanvas.drawText(ctx, "峰值", x: 446, y: 256, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
            DashCanvas.drawText(ctx, String(format: "%.0f", snap.peakPowerWatts), x: 582, y: 246, size: 25, color: DashCanvas.hex(0xFB923C), align: .right, weight: .italicBold)
            DashCanvas.drawText(ctx, "W", x: 588, y: 257, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
        } else if snap.longitudinalG != nil {
            DashCanvas.drawText(ctx, "纵向 G", x: 446, y: 214, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
            DashCanvas.drawText(ctx, String(format: "%+.2f", fx.displayedG), x: 590, y: 198, size: 34, color: DashCanvas.hex(0xFB923C), align: .right, weight: .italicBold)
        } else {
            DashCanvas.drawText(ctx, "功率", x: 446, y: 214, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
            DashCanvas.drawText(ctx, "--", x: 582, y: 196, size: 36, color: muted, align: .right, weight: .italicBold)
            DashCanvas.drawText(ctx, "W", x: 588, y: 215, size: 15, color: muted, align: .left, weight: .bold)
        }

        DashCanvas.drawText(ctx, "均速", x: 28, y: 282, size: 15, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.1f"), x: 116, y: 278, size: 22, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, "km/h", x: 170, y: 284, size: 14, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .medium)

        let pill = CGMutablePath()
        pill.move(to: CGPoint(x: 20, y: 310))
        pill.addLine(to: CGPoint(x: 244, y: 310))
        pill.addLine(to: CGPoint(x: 258, y: 338))
        pill.addLine(to: CGPoint(x: 20, y: 338))
        pill.closeSubpath()
        ctx.addPath(pill)
        ctx.setFillColor(DashCanvas.hex(0xF59E0B))
        ctx.fillPath()
        DashCanvas.drawText(ctx, "极速", x: 28, y: 316, size: 15, color: DashCanvas.hex(0x09090B), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "%.1f km/h", snap.maxSpeedKmh.isFinite ? snap.maxSpeedKmh : 0), x: 116, y: 313, size: 20, color: DashCanvas.hex(0x09090B), align: .left, weight: .heavy)

        drawHockeyStickPowerBar(ctx, rc: rc)

        DashCanvas.drawText(ctx, "车电", x: 734, y: 344, size: 14, color: DashCanvas.hex(0xCBD5E1), align: .right, weight: .medium)
        let batBox = CGRect(x: 744, y: 336, width: 70, height: 64)
        DashCanvas.fillRoundedRect(ctx, rect: batBox, radius: 8, fill: DashCanvas.hex(0x09090B), stroke: DashCanvas.hex(0xFFFFFF), lineWidth: rc.strokeWidth(2.2))
        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        let batNum = batOpt.map { String(format: "%.0f", $0) } ?? "--"
        DashCanvas.drawText(ctx, batNum, x: batBox.midX, y: batBox.minY + 10, size: 28, color: batOpt != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, "%", x: batBox.midX, y: batBox.maxY - 20, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)

        DashCanvas.fillLinearGradient(
            ctx,
            rect: CGRect(x: 24, y: 438, width: 580, height: 2),
            colors: [DashCanvas.rgba(0.96, 0.58, 0.08, 0.1), DashCanvas.hex(0xF59E0B), DashCanvas.rgba(0.96, 0.58, 0.08, 0.1)],
            start: CGPoint(x: 24, y: 439),
            end: CGPoint(x: 604, y: 439)
        )

        let srcCol = DashCanvas.domainColor(for: snap.primaryOrigin?.domain)
        let srcLabel = snap.primaryOrigin?.displayLabel ?? "待连接"
        ctx.setFillColor(srcCol)
        ctx.fillEllipse(in: CGRect(x: 28, y: 454, width: 9, height: 9))
        DashCanvas.drawText(ctx, srcLabel, x: 44, y: 450, size: 15, color: snap.primaryOrigin == nil ? muted : DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)

        let vi = DashCanvas.formatVoltageCurrent(voltage: snap.busVoltageVolts, current: snap.lineCurrentAmps)
        DashCanvas.drawText(ctx, vi.text, x: 240, y: 450, size: 15, color: vi.isAvailable ? DashCanvas.hex(0xCBD5E1) : muted, align: .center, weight: .bold)

        DashCanvas.drawText(ctx, "续航", x: 368, y: 451, size: 14, color: DashCanvas.hex(0x94A3B8), align: .right, weight: .medium)
        let rngOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let rngStr = rngOpt.map { String(format: "%.0f km", $0) } ?? "-- km"
        DashCanvas.drawText(ctx, rngStr, x: 378, y: 446, size: 22, color: rngOpt != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .left, weight: .heavy)

        DashCanvas.drawText(ctx, "航向  \(snap.cardinalHeading)", x: 560, y: 448, size: 17, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .bold)
    }

    private static func drawHockeyStickPowerBar(_ ctx: CGContext, rc: DashRenderContext) {
        let fx = rc.fx

        let regenPath = CGMutablePath()
        regenPath.move(to: CGPoint(x: 20, y: 352))
        regenPath.addLine(to: CGPoint(x: 54, y: 352))
        regenPath.addLine(to: CGPoint(x: 72, y: 404))
        regenPath.addLine(to: CGPoint(x: 38, y: 404))
        regenPath.closeSubpath()
        ctx.addPath(regenPath)
        ctx.setFillColor(fx.regenFraction > 0.05 ? DashCanvas.hex(0x10B981) : DashCanvas.hex(0x27272A))
        ctx.fillPath()
        DashCanvas.drawText(ctx, "回收", x: 54, y: 412, size: 12, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)

        func profile(_ t: CGFloat) -> (x: CGFloat, topY: CGFloat, botY: CGFloat) {
            let x = 66 + t * 754
            if t <= 0.35 {
                return (x, 352, 404)
            } else if t <= 0.55 {
                let u = (t - 0.35) / 0.20
                return (x, 352 - u * 74, 404 - u * 98)
            } else {
                return (x, 278, 306)
            }
        }

        let segments = 36
        let fillFrac = CGFloat(fx.powerFraction)
        let peakFrac = CGFloat(fx.peakHoldFraction)

        for i in 0..<segments {
            let t0 = CGFloat(i) / CGFloat(segments)
            let t1 = CGFloat(i + 1) / CGFloat(segments)
            let p0 = profile(t0)
            let p1 = profile(t1)
            let overlap: CGFloat = i < segments - 1 ? 0.9 : 0
            let slant: CGFloat = 10

            let quad = CGMutablePath()
            quad.move(to: CGPoint(x: p0.x, y: p0.topY))
            quad.addLine(to: CGPoint(x: p1.x + overlap, y: p1.topY))
            quad.addLine(to: CGPoint(x: p1.x + overlap + slant, y: p1.botY))
            quad.addLine(to: CGPoint(x: p0.x + slant, y: p0.botY))
            quad.closeSubpath()

            let isRedZone = t0 >= 0.80
            let isLit = t1 <= fillFrac + 0.005

            let col: CGColor
            if isLit {
                col = isRedZone ? DashCanvas.hex(0xEF4444) : DashCanvas.hex(0xFBBF24)
            } else {
                col = isRedZone ? DashCanvas.hex(0x451218) : DashCanvas.hex(0x222227)
            }
            ctx.addPath(quad)
            ctx.setFillColor(col)
            ctx.fillPath()
        }

        if peakFrac > 0.06 {
            let pk = profile(min(0.99, peakFrac))
            DashCanvas.drawLine(ctx, from: CGPoint(x: pk.x, y: pk.topY), to: CGPoint(x: pk.x + 10, y: pk.botY), color: DashCanvas.hex(0xFFFFFF), width: rc.strokeWidth(3.2), glowColor: DashCanvas.hex(0xFFFFFF), glowRadius: 5)
        }

        let redStart = profile(0.80)
        let redEnd = profile(1.0)
        DashCanvas.drawLine(ctx, from: CGPoint(x: redStart.x, y: redStart.topY - 2), to: CGPoint(x: redEnd.x, y: redEnd.topY - 2), color: DashCanvas.hex(0xEF4444), width: rc.strokeWidth(3.5))

        let maxKW = DashCanvas.safeRoundedInt(rc.maxPowerWatts / 1000.0, min: 2, max: 999_999)
        let tickStep = max(1, (maxKW + 11) / 12)
        var ticks = Array(stride(from: 0, through: maxKW, by: tickStep))
        if ticks.last != maxKW {
            ticks.append(maxKW)
        }
        for kw in ticks {
            let t = CGFloat(kw) / CGFloat(maxKW)
            let pt = profile(t)
            if kw > 0 && kw < maxKW {
                DashCanvas.drawLine(ctx, from: CGPoint(x: pt.x, y: pt.topY), to: CGPoint(x: pt.x + 10, y: pt.botY), color: DashCanvas.hex(0x030304), width: rc.strokeWidth(2.5))
            }
            let numCol = kw == maxKW ? DashCanvas.hex(0xEF4444) : DashCanvas.hex(0xFFFFFF)
            DashCanvas.drawText(ctx, "\(kw)", x: pt.x + 12, y: pt.botY + 8, size: 17, color: numCol, align: .center, weight: .italicBold)
        }
    }
}
