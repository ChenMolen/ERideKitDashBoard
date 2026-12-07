import CoreGraphics
import ERideDomain
import Foundation

/// Theme 5: Aurora Mech (`aurora`) — expanding plasma energy wings, floating embers, and hex core.
enum AuroraThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        let bgColors = fx.redlineActive
            ? [DashCanvas.hex(0x160711), DashCanvas.hex(0x090512), DashCanvas.hex(0x18090D)]
            : [DashCanvas.hex(0x041118), DashCanvas.hex(0x050A14), DashCanvas.hex(0x06161B)]
        DashCanvas.fillLinearGradient(
            ctx,
            rect: CGRect(x: 0, y: 0, width: w, height: h),
            colors: bgColors,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: w, y: h)
        )

        let primary = fx.redlineActive ? DashCanvas.hex(0xFF4D6D) : DashCanvas.hex(0x2DD4BF)
        let secondary = fx.redlineActive ? DashCanvas.hex(0xFBBF24) : DashCanvas.hex(0x38BDF8)
        let breath = CGFloat(0.5 + 0.5 * sin(fx.animTime * 2.2))

        let core = CGPoint(x: 356, y: 248)
        let wingOpen = CGFloat(0.28 + 0.72 * max(fx.powerFraction, Double(rc.speedFraction) * 0.75))

        DashCanvas.fillRadialGlow(
            ctx,
            center: core,
            radius: 210 + breath * 22,
            innerColor: fx.redlineActive ? DashCanvas.rgba(1.0, 0.22, 0.36, 0.24) : DashCanvas.rgba(0.12, 0.85, 0.75, 0.20),
            outerColor: DashCanvas.rgba(0, 0, 0, 0)
        )

        drawEnergyWings(ctx, core: core, openFactor: wingOpen, breath: breath, primary: primary, secondary: secondary, redline: fx.redlineActive, lineWidth: rc.strokeWidth(1.6))
        drawFloatingEmbers(ctx, width: w, height: h, time: fx.animTime, primary: primary, secondary: secondary)

        DashCanvas.drawText(ctx, "AURORA // MECH", x: 26, y: 56, size: 17, color: primary, align: .left, weight: .italicBold, glowColor: primary, glowRadius: 6, tracking: 1.4)
        DashCanvas.drawText(ctx, fx.redlineActive ? "OVERDRIVE · 翼展爆发" : "ECO CORE · 极光巡航", x: 26, y: 80, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)

        drawHexCore(ctx, center: core, radius: 118, primary: primary, secondary: secondary, progress: rc.speedFraction, breath: breath, rc: rc)

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: core.x,
            y: core.y - 68,
            size: 96,
            color: speedFmt.isAvailable ? DashCanvas.hex(0xFFFFFF) : muted,
            align: .center,
            weight: .italicBold,
            glowColor: speedFmt.isAvailable ? primary : nil,
            glowRadius: 14
        )
        DashCanvas.drawText(ctx, "KM/H", x: core.x, y: core.y + 34, size: 15, color: secondary, align: .center, weight: .bold, tracking: 2.0)

        let powerText: String
        let powerCol: CGColor
        if snap.powerWatts != nil {
            powerText = "\(DashCanvas.formatPowerWatts(fx.displayedPowerW)) W"
            powerCol = secondary
        } else if snap.longitudinalG != nil {
            powerText = String(format: "%+.2f G", fx.displayedG)
            powerCol = secondary
        } else {
            powerText = "-- W"
            powerCol = muted
        }
        DashCanvas.drawText(ctx, powerText, x: core.x, y: core.y + 62, size: 22, color: powerCol, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, fx.powerLevel.rawValue, x: core.x, y: core.y + 92, size: 12.5, color: primary, align: .center, weight: .bold, tracking: 2.0)

        let leftCard = CGRect(x: 24, y: 120, width: 148, height: 244)
        DashCanvas.fillRoundedRect(ctx, rect: leftCard, radius: 12, fill: DashCanvas.rgba(0.05, 0.10, 0.14, 0.72), stroke: DashCanvas.withAlpha(primary, 0.35), lineWidth: rc.strokeWidth(1.2))
        DashCanvas.drawText(ctx, "动力电控", x: leftCard.minX + 14, y: leftCard.minY + 14, size: 12.5, color: primary, align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "转速", x: leftCard.minX + 14, y: leftCard.minY + 42, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let rpmFmt = DashCanvas.formatRPM(snap.motorRPM)
        DashCanvas.drawText(ctx, rpmFmt.text, x: leftCard.minX + 14, y: leftCard.minY + 58, size: 20, color: rpmFmt.isAvailable ? DashCanvas.hex(0xFFFFFF) : muted, align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "母线电压 / 电流", x: leftCard.minX + 14, y: leftCard.minY + 96, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let vi = DashCanvas.formatVoltageCurrent(voltage: snap.busVoltageVolts, current: snap.lineCurrentAmps)
        DashCanvas.drawText(ctx, vi.text, x: leftCard.minX + 14, y: leftCard.minY + 114, size: 16, color: vi.isAvailable ? secondary : muted, align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "控温 / 电机", x: leftCard.minX + 14, y: leftCard.minY + 150, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let temps = DashCanvas.formatTemps(controller: snap.controllerTempC, motor: snap.motorTempC)
        DashCanvas.drawText(ctx, temps.text, x: leftCard.minX + 14, y: leftCard.minY + 168, size: 18, color: temps.isAvailable ? DashCanvas.hex(0xF8FAFC) : muted, align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "峰值功率", x: leftCard.minX + 14, y: leftCard.minY + 202, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let hasPeak = snap.powerWatts != nil || snap.peakPowerWatts > 0
        DashCanvas.drawText(ctx, hasPeak ? String(format: "%.0f W", snap.peakPowerWatts) : "-- W", x: leftCard.minX + 14, y: leftCard.minY + 218, size: 18, color: hasPeak ? DashCanvas.hex(0xFBBF24) : muted, align: .left, weight: .heavy)

        let rightCard = CGRect(x: 560, y: 274, width: 266, height: 184)
        DashCanvas.fillRoundedRect(ctx, rect: rightCard, radius: 12, fill: DashCanvas.rgba(0.05, 0.10, 0.14, 0.78), stroke: DashCanvas.withAlpha(primary, 0.4), lineWidth: rc.strokeWidth(1.2))

        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        let batText = batOpt.map { String(format: "%.0f%%", $0) } ?? "--%"
        DashCanvas.drawText(ctx, "车电", x: rightCard.minX + 16, y: rightCard.minY + 14, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, batText, x: rightCard.minX + 16, y: rightCard.minY + 32, size: 28, color: batOpt != nil ? primary : muted, align: .left, weight: .heavy)

        let rngOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let rngText = rngOpt.map { String(format: "%.1f km", $0) } ?? "-- km"
        DashCanvas.drawText(ctx, "预估续航", x: rightCard.maxX - 16, y: rightCard.minY + 14, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .right, weight: .medium)
        DashCanvas.drawText(ctx, rngText, x: rightCard.maxX - 16, y: rightCard.minY + 34, size: 24, color: rngOpt != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .right, weight: .bold)

        let rowY = rightCard.minY + 86
        DashCanvas.drawLine(ctx, from: CGPoint(x: rightCard.minX + 14, y: rowY - 8), to: CGPoint(x: rightCard.maxX - 14, y: rowY - 8), color: DashCanvas.rgba(1, 1, 1, 0.12), width: rc.strokeWidth(1.0))
        DashCanvas.drawText(ctx, "里程", x: rightCard.minX + 16, y: rowY, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, String(format: "%.1f km", snap.tripDistanceKm.isFinite ? snap.tripDistanceKm : 0), x: rightCard.minX + 16, y: rowY + 18, size: 18, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "极速", x: rightCard.midX, y: rowY, size: 12, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), x: rightCard.midX, y: rowY + 18, size: 18, color: secondary, align: .center, weight: .bold)

        DashCanvas.drawText(ctx, "时长", x: rightCard.maxX - 16, y: rowY, size: 12, color: DashCanvas.hex(0x94A3B8), align: .right, weight: .medium)
        DashCanvas.drawText(ctx, snap.durationFormatted, x: rightCard.maxX - 16, y: rowY + 18, size: 18, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .bold)

        DashCanvas.drawGForceBar(
            ctx,
            rect: CGRect(x: rightCard.minX + 14, y: rightCard.maxY - 34, width: rightCard.width - 28, height: 22),
            gValue: fx.displayedG,
            centerTickWidth: rc.strokeWidth(2.0)
        )

        DashCanvas.drawSourcePill(
            ctx,
            rect: CGRect(x: 24, y: 424, width: 224, height: 32),
            origin: snap.primaryOrigin,
            rightText: snap.headingFormatted,
            lineWidth: rc.strokeWidth(1.2)
        )
    }

    private static func drawEnergyWings(_ ctx: CGContext, core: CGPoint, openFactor: CGFloat, breath: CGFloat, primary: CGColor, secondary: CGColor, redline: Bool, lineWidth: CGFloat) {
        for side in [-1.0, 1.0] as [CGFloat] {
            for layer in 0..<3 {
                let f = CGFloat(layer)
                let spread = (85 + f * 48) * openFactor + breath * 8
                let lift = -32 + f * 34 - openFactor * 26
                let path = CGMutablePath()
                path.move(to: CGPoint(x: core.x + side * 78, y: core.y - 16 + f * 18))
                path.addQuadCurve(
                    to: CGPoint(x: core.x + side * (110 + spread), y: core.y + lift - 42),
                    control: CGPoint(x: core.x + side * (102 + spread * 0.55), y: core.y + lift - 58)
                )
                path.addLine(to: CGPoint(x: core.x + side * (95 + spread * 0.78), y: core.y + lift + 10))
                path.closeSubpath()

                ctx.saveGState()
                ctx.addPath(path)
                let fillAlpha: CGFloat = (redline ? 0.24 : 0.16) - f * 0.03
                ctx.setFillColor(DashCanvas.withAlpha(layer == 1 ? secondary : primary, max(0.05, fillAlpha)))
                ctx.fillPath()

                ctx.addPath(path)
                ctx.setStrokeColor(DashCanvas.withAlpha(primary, max(0.1, 0.55 - f * 0.12)))
                ctx.setLineWidth(lineWidth)
                ctx.setShadow(offset: .zero, blur: 10, color: primary)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
    }

    private static func drawHexCore(_ ctx: CGContext, center: CGPoint, radius: CGFloat, primary: CGColor, secondary: CGColor, progress: CGFloat, breath: CGFloat, rc: DashRenderContext) {
        DashCanvas.strokeArc(ctx, center: center, radius: radius + 12, startDeg: 135, endDeg: 405, color: DashCanvas.rgba(1, 1, 1, 0.12), lineWidth: rc.strokeWidth(5))
        let activeEnd = 135 + progress * 270
        DashCanvas.strokeArc(ctx, center: center, radius: radius + 12, startDeg: 135, endDeg: activeEnd, color: primary, lineWidth: rc.strokeWidth(6), cap: .round, glowColor: primary, glowRadius: 12)

        ctx.saveGState()
        ctx.setFillColor(DashCanvas.rgba(0.03, 0.07, 0.11, 0.85))
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.setStrokeColor(DashCanvas.withAlpha(secondary, 0.35 + breath * 0.25))
        ctx.setLineWidth(rc.strokeWidth(1.5))
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()
    }

    private static func drawFloatingEmbers(_ ctx: CGContext, width: CGFloat, height: CGFloat, time: Double, primary: CGColor, secondary: CGColor) {
        for i in 0..<18 {
            let seed = Double(i) * 1.732
            let baseX = CGFloat(((seed * 197.3).truncatingRemainder(dividingBy: Double(width - 80))) + 40)
            let speed = 14.0 + Double(i % 5) * 7.0
            let rawY = Double(height) - ((time * speed + seed * 91.0).truncatingRemainder(dividingBy: Double(height - 70)))
            let y = max(56, CGFloat(rawY))
            let x = baseX + CGFloat(sin(time * 1.4 + seed) * 12.0)
            let r = CGFloat(1.8 + Double(i % 3) * 1.1)
            let alpha = CGFloat(0.25 + 0.45 * abs(sin(time * 1.8 + seed)))
            let col = DashCanvas.withAlpha(i % 2 == 0 ? primary : secondary, alpha)
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 6, color: col)
            ctx.setFillColor(col)
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            ctx.restoreGState()
        }
    }
}
