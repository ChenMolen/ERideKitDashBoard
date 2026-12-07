import CoreGraphics
import ERideDomain
import Foundation

/// Theme 10: Daylight (`daylight`) — high-contrast light-mode layout for direct sunlight readability.
enum DaylightThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(0x94A3B8)

        ctx.setFillColor(DashCanvas.hex(0xF1F5F9))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let cardFill = DashCanvas.hex(0xFFFFFF)
        let cardStroke = DashCanvas.hex(0xCBD5E1)
        let strokeW = rc.strokeWidth(1.4)
        let isNavigating = snap.navigation.map { $0.status == .navigating || $0.status == .rerouting } ?? false

        if isNavigating, let nav = snap.navigation {
            DashCanvas.drawCompactNavigationCard(
                ctx,
                rect: CGRect(x: 16, y: 54, width: 208, height: 152),
                nav: nav,
                lightMode: true,
                borderWidth: rc.strokeWidth(1.8),
                dividerWidth: rc.strokeWidth(1.0)
            )
            drawPowerCard(ctx, rect: CGRect(x: 16, y: 218, width: 208, height: 156), rc: rc, fill: cardFill, stroke: cardStroke)
        } else {
            drawPowerCard(ctx, rect: CGRect(x: 16, y: 54, width: 208, height: 156), rc: rc, fill: cardFill, stroke: cardStroke)

            let statCard = CGRect(x: 16, y: 222, width: 208, height: 152)
            DashCanvas.fillRoundedRect(ctx, rect: statCard, radius: 16, fill: cardFill, stroke: cardStroke, lineWidth: strokeW)
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: statCard.minX + 14, y: statCard.minY + 14, width: 5, height: 20), radius: 2.5, fill: DashCanvas.hex(0xEA580C))
            DashCanvas.drawText(ctx, "极速 / 均速", x: statCard.minX + 26, y: statCard.minY + 15, size: 15, color: DashCanvas.hex(0x334155), align: .left, weight: .bold)

            DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), x: statCard.minX + 16, y: statCard.minY + 48, size: 36, color: DashCanvas.hex(0x0B1220), align: .left, weight: .heavy)
            DashCanvas.drawText(ctx, "极速 km/h", x: statCard.minX + 16, y: statCard.minY + 90, size: 13, color: DashCanvas.hex(0x475569), align: .left, weight: .bold)

            DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.1f"), x: statCard.maxX - 16, y: statCard.minY + 48, size: 32, color: DashCanvas.hex(0x0B1220), align: .right, weight: .heavy)
            DashCanvas.drawText(ctx, "均速", x: statCard.maxX - 16, y: statCard.minY + 90, size: 13, color: DashCanvas.hex(0x475569), align: .right, weight: .bold)

            DashCanvas.drawLine(ctx, from: CGPoint(x: statCard.minX + 14, y: statCard.maxY - 34), to: CGPoint(x: statCard.maxX - 14, y: statCard.maxY - 34), color: DashCanvas.hex(0xE2E8F0), width: rc.strokeWidth(1.0))
            let rpmStr = DashCanvas.formatRPM(snap.motorRPM).text
            DashCanvas.drawText(ctx, "\(rpmStr) · \(rc.currentTimeString)", x: statCard.midX, y: statCard.maxY - 26, size: 13.5, color: DashCanvas.hex(0x475569), align: .center, weight: .bold)
        }

        let mainCard = CGRect(x: 236, y: 54, width: 366, height: 320)
        DashCanvas.fillRoundedRect(ctx, rect: mainCard, radius: 18, fill: cardFill, stroke: cardStroke, lineWidth: rc.strokeWidth(1.5))

        DashCanvas.drawSourcePill(
            ctx,
            rect: CGRect(x: mainCard.midX - 130, y: mainCard.minY + 14, width: 260, height: 30),
            origin: snap.primaryOrigin,
            rightText: snap.headingFormatted,
            lightMode: true,
            lineWidth: rc.strokeWidth(1.2)
        )

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedCol = !speedFmt.isAvailable ? muted : (fx.redlineActive ? DashCanvas.hex(0xDC2626) : DashCanvas.hex(0x0B1220))
        DashCanvas.drawText(ctx, speedFmt.text, x: mainCard.midX, y: mainCard.minY + 56, size: 146, color: speedCol, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, "KM/H", x: mainCard.midX, y: mainCard.minY + 212, size: 22, color: DashCanvas.hex(0x2563EB), align: .center, weight: .heavy)

        let barRect = CGRect(x: mainCard.minX + 26, y: mainCard.minY + 258, width: mainCard.width - 52, height: 18)
        DashCanvas.fillRoundedRect(ctx, rect: barRect, radius: 9, fill: DashCanvas.hex(0xE2E8F0))
        if snap.speedKmh != nil {
            let fillW = max(18, barRect.width * rc.speedFraction)
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), radius: 9, fill: fx.redlineActive ? DashCanvas.hex(0xDC2626) : DashCanvas.hex(0x2563EB))
        }

        for i in 0...4 {
            let val = rc.maxSpeedScale * i / 4
            let x = barRect.minX + CGFloat(i) / 4.0 * barRect.width
            DashCanvas.drawText(ctx, "\(val)", x: x, y: barRect.maxY + 8, size: 13, color: DashCanvas.hex(0x475569), align: .center, weight: .bold)
        }

        let rightCard = CGRect(x: 614, y: 268, width: 218, height: 106)
        DashCanvas.fillRoundedRect(ctx, rect: rightCard, radius: 16, fill: cardFill, stroke: cardStroke, lineWidth: strokeW)
        DashCanvas.drawText(ctx, "母线电压", x: rightCard.minX + 14, y: rightCard.minY + 12, size: 14, color: DashCanvas.hex(0x475569), align: .left, weight: .bold)
        let vFmt = DashCanvas.formatVoltageCurrent(voltage: snap.busVoltageVolts, current: nil)
        DashCanvas.drawText(ctx, vFmt.text, x: rightCard.maxX - 14, y: rightCard.minY + 9, size: 22, color: vFmt.isAvailable ? DashCanvas.hex(0x0B1220) : muted, align: .right, weight: .heavy)

        DashCanvas.drawText(ctx, "控温 / 电机", x: rightCard.minX + 14, y: rightCard.minY + 46, size: 14, color: DashCanvas.hex(0x475569), align: .left, weight: .bold)
        let temps = DashCanvas.formatTemps(controller: snap.controllerTempC, motor: snap.motorTempC)
        DashCanvas.drawText(ctx, temps.text, x: rightCard.maxX - 14, y: rightCard.minY + 45, size: 18, color: temps.isAvailable ? DashCanvas.hex(0x0B1220) : muted, align: .right, weight: .heavy)

        if let tpms = snap.tirePressure, tpms.hasSamples {
            let alert = tpms.hasAnyAlert
            let iconCol = alert ? DashCanvas.hex(0xDC2626) : DashCanvas.hex(0x0284C7)
            let textCol = alert ? DashCanvas.hex(0xB91C1C) : DashCanvas.hex(0x0F172A)
            DashCanvas.drawTireGlyph(ctx, center: CGPoint(x: rightCard.minX + 20, y: rightCard.maxY - 18), radius: 5.5, color: iconCol, lineWidth: rc.strokeWidth(2.2))
            DashCanvas.drawText(ctx, tpms.compactBarSummary, x: rightCard.minX + 32, y: rightCard.maxY - 26, size: 14, color: textCol, align: .left, weight: .bold)
        } else {
            DashCanvas.drawGForceBar(
                ctx,
                rect: CGRect(x: rightCard.minX + 14, y: rightCard.maxY - 26, width: rightCard.width - 28, height: 16),
                gValue: fx.displayedG,
                lightMode: true,
                centerTickWidth: rc.strokeWidth(2.0)
            )
        }

        DashCanvas.drawCore4TelemetryDock(ctx, rc: rc, lightMode: true)
    }

    private static func drawPowerCard(_ ctx: CGContext, rect: CGRect, rc: DashRenderContext, fill: CGColor, stroke: CGColor) {
        let snap = rc.snapshot
        let fx = rc.fx
        let muted = DashCanvas.hex(0x94A3B8)
        DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 16, fill: fill, stroke: stroke, lineWidth: rc.strokeWidth(1.4))
        DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: rect.minX + 14, y: rect.minY + 14, width: 5, height: 20), radius: 2.5, fill: DashCanvas.hex(0x2563EB))
        DashCanvas.drawText(ctx, "实时功率", x: rect.minX + 26, y: rect.minY + 15, size: 15, color: DashCanvas.hex(0x334155), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, fx.powerLevel.chineseLabel, x: rect.maxX - 14, y: rect.minY + 15, size: 14, color: DashCanvas.hex(0xD97706), align: .right, weight: .bold)

        let pText: String
        let pUnit: String
        let pCol: CGColor
        if snap.powerWatts != nil {
            pText = DashCanvas.formatPowerWatts(fx.displayedPowerW)
            pUnit = "W"
            pCol = DashCanvas.hex(0x0B1220)
        } else if snap.longitudinalG != nil {
            pText = String(format: "%+.2f", fx.displayedG)
            pUnit = "G"
            pCol = DashCanvas.hex(0x0B1220)
        } else {
            pText = "--"
            pUnit = "W"
            pCol = muted
        }
        DashCanvas.drawText(ctx, pText, x: rect.minX + 16, y: rect.minY + 50, size: 42, color: pCol, align: .left, weight: .heavy)
        let pW = DashCanvas.measureTextWidth(pText, size: 42, weight: .heavy)
        DashCanvas.drawText(ctx, pUnit, x: rect.minX + 16 + pW + 6, y: rect.minY + 70, size: 18, color: DashCanvas.hex(0x475569), align: .left, weight: .bold)

        let segs = 12
        let lit = DashCanvas.safeRoundedInt(fx.powerFraction * Double(segs), min: 0, max: segs)
        let segW = (rect.width - 28 - CGFloat(segs - 1) * 4) / CGFloat(segs)
        for i in 0..<segs {
            let col = i < lit ? DashCanvas.powerColor(fraction: Double(i) / Double(segs - 1)) : DashCanvas.hex(0xE2E8F0)
            DashCanvas.fillRoundedRect(
                ctx,
                rect: CGRect(x: rect.minX + 14 + CGFloat(i) * (segW + 4), y: rect.maxY - 30, width: segW, height: 14),
                radius: 3,
                fill: col
            )
        }
    }
}
