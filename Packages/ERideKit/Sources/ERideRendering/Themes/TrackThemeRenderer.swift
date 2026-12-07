import CoreGraphics
import ERideDomain
import Foundation

/// Theme 9: Track Telemetry (`track`) — racing segmented top bar, tenth-decimal speed card, and 5-tile dock.
enum TrackThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        ctx.setFillColor(DashCanvas.hex(0x060709))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let barCount = 26
        let litBars = DashCanvas.safeRoundedInt(rc.speedFraction * CGFloat(barCount), min: 0, max: barCount)
        let startX: CGFloat = 22
        let barW: CGFloat = 18
        let gap: CGFloat = 4.2
        for i in 0..<barCount {
            let f = CGFloat(i) / CGFloat(barCount - 1)
            let bx = startX + CGFloat(i) * (barW + gap)
            let topY = 72 - f * 18
            let botY: CGFloat = 102
            let slant: CGFloat = 4.5

            let p = CGMutablePath()
            p.move(to: CGPoint(x: bx + slant, y: topY))
            p.addLine(to: CGPoint(x: bx + barW + slant, y: topY - 0.6))
            p.addLine(to: CGPoint(x: bx + barW, y: botY))
            p.addLine(to: CGPoint(x: bx, y: botY))
            p.closeSubpath()

            let col: CGColor
            if i < litBars && snap.speedKmh != nil {
                if f < 0.45 { col = DashCanvas.hex(0x10B981) }
                else if f < 0.78 { col = DashCanvas.hex(0xFBBF24) }
                else { col = DashCanvas.hex(0xEF4444) }
            } else {
                col = DashCanvas.hex(0x1C1E24)
            }
            ctx.addPath(p); ctx.setFillColor(col); ctx.fillPath()
        }

        let maxScale = rc.maxSpeedScale
        for idx in 0...4 {
            let val = maxScale * idx / 4
            let x = startX + CGFloat(idx) / 4.0 * (CGFloat(barCount) * (barW + gap) - gap)
            DashCanvas.drawText(ctx, "\(val)", x: x, y: 108, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .bold)
        }

        let cardFill = DashCanvas.hex(0x121419)
        let cardStroke = DashCanvas.hex(0x272B35)

        let mainCard = CGRect(x: 20, y: 128, width: 580, height: 226)
        DashCanvas.fillRoundedRect(ctx, rect: mainCard, radius: 14, fill: cardFill, stroke: cardStroke, lineWidth: rc.strokeWidth(1.4))

        let dotCol = DashCanvas.domainColor(for: snap.primaryOrigin?.domain)
        let srcLabel = snap.primaryOrigin?.displayLabel ?? "待连接"
        let rpmText = DashCanvas.formatRPM(snap.motorRPM).text
        ctx.setFillColor(dotCol)
        ctx.fillEllipse(in: CGRect(x: mainCard.minX + 18, y: mainCard.minY + 20, width: 9, height: 9))
        DashCanvas.drawText(ctx, "\(srcLabel) · \(rpmText)", x: mainCard.minX + 34, y: mainCard.minY + 16, size: 14, color: snap.primaryOrigin == nil ? muted : DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)

        if snap.speedKmh != nil {
            let clampedSpd = fx.displayedSpeed.isFinite ? max(0, fx.displayedSpeed) : 0
            let tenths = DashCanvas.safeRoundedInt(clampedSpd * 10.0, min: 0, max: 9_999_999)
            let intPart = tenths / 10
            let decPart = tenths % 10
            let intStr = "\(intPart)"
            DashCanvas.drawText(ctx, intStr, x: mainCard.minX + 240, y: mainCard.minY + 34, size: 132, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .heavy)
            let intW = DashCanvas.measureTextWidth(intStr, size: 132, weight: .heavy)
            DashCanvas.drawText(ctx, ".\(decPart)", x: mainCard.minX + 240 + intW / 2 + 8, y: mainCard.minY + 104, size: 54, color: DashCanvas.hex(0xFBBF24), align: .left, weight: .heavy)
        } else {
            let intStr = "--"
            DashCanvas.drawText(ctx, intStr, x: mainCard.minX + 240, y: mainCard.minY + 34, size: 132, color: muted, align: .center, weight: .heavy)
            let intW = DashCanvas.measureTextWidth(intStr, size: 132, weight: .heavy)
            DashCanvas.drawText(ctx, ".-", x: mainCard.minX + 240 + intW / 2 + 8, y: mainCard.minY + 104, size: 54, color: muted, align: .left, weight: .heavy)
        }

        DashCanvas.drawText(ctx, "KM/H", x: mainCard.maxX - 24, y: mainCard.minY + 52, size: 22, color: DashCanvas.hex(0x94A3B8), align: .right, weight: .heavy)
        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        let batStr = batOpt.map { String(format: "车电 %.0f%%", $0) } ?? "车电 --"
        DashCanvas.drawText(ctx, batStr, x: mainCard.maxX - 24, y: mainCard.minY + 128, size: 16, color: batOpt != nil ? DashCanvas.hex(0x34D399) : muted, align: .right, weight: .bold)

        let vStr = snap.busVoltageVolts.flatMap { $0.isFinite ? String(format: "%.1fV", $0) : nil } ?? "--V"
        let tStr = snap.controllerTempC.flatMap { $0.isFinite ? String(format: "%.0f°C", $0) : nil } ?? "--°C"
        DashCanvas.drawText(ctx, "\(vStr) · \(tStr)", x: mainCard.maxX - 24, y: mainCard.minY + 154, size: 13, color: (snap.busVoltageVolts != nil || snap.controllerTempC != nil) ? DashCanvas.hex(0x94A3B8) : muted, align: .right, weight: .medium)

        DashCanvas.drawGForceBar(
            ctx,
            rect: CGRect(x: mainCard.minX + 28, y: mainCard.maxY - 34, width: mainCard.width - 56, height: 20),
            gValue: fx.displayedG,
            centerTickWidth: rc.strokeWidth(2.0)
        )

        let pCard = CGRect(x: 614, y: 272, width: 214, height: 82)
        DashCanvas.fillRoundedRect(ctx, rect: pCard, radius: 12, fill: cardFill, stroke: cardStroke, lineWidth: rc.strokeWidth(1.3))
        DashCanvas.drawText(ctx, "实时功率", x: pCard.minX + 12, y: pCard.minY + 10, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, fx.powerLevel.chineseLabel, x: pCard.minX + 12, y: pCard.minY + 26, size: 14, color: DashCanvas.hex(0xFBBF24), align: .left, weight: .bold)

        let pVal: String
        let pCol: CGColor
        if snap.powerWatts != nil {
            pVal = "\(DashCanvas.formatPowerKW(fx.displayedPowerW)) kW"
            pCol = DashCanvas.hex(0xFFFFFF)
        } else if snap.longitudinalG != nil {
            pVal = String(format: "%+.1fG", fx.displayedG)
            pCol = DashCanvas.hex(0xFFFFFF)
        } else {
            pVal = "-- kW"
            pCol = muted
        }
        DashCanvas.drawText(ctx, pVal, x: pCard.maxX - 12, y: pCard.minY + 12, size: 24, color: pCol, align: .right, weight: .heavy)

        let miniBars = 12
        let miniLit = DashCanvas.safeRoundedInt(fx.powerFraction * Double(miniBars), min: 0, max: miniBars)
        for i in 0..<miniBars {
            let bx = pCard.minX + 36 + CGFloat(i) * 13.5
            let col = i < miniLit ? DashCanvas.powerColor(fraction: Double(i) / Double(miniBars - 1)) : DashCanvas.rgba(1, 1, 1, 0.1)
            ctx.setFillColor(col)
            ctx.fill(CGRect(x: bx, y: pCard.minY + 48, width: 9.5, height: 11))
        }
        DashCanvas.drawText(ctx, String(format: "回收 -%.0fW", snap.peakRegenWatts), x: pCard.minX + 12, y: pCard.maxY - 18, size: 11, color: DashCanvas.hex(0x34D399), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, String(format: "峰值 %.1fkW", snap.peakPowerWatts / 1000.0), x: pCard.maxX - 12, y: pCard.maxY - 18, size: 11, color: DashCanvas.hex(0xFB923C), align: .right, weight: .bold)

        let rngOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let tiles: [(String, String, CGColor)] = [
            ("本次里程", String(format: "%.2f km", snap.tripDistanceKm.isFinite ? snap.tripDistanceKm : 0), DashCanvas.hex(0xFFFFFF)),
            ("最高车速", DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), DashCanvas.hex(0xFB923C)),
            ("平均车速", DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.1f"), DashCanvas.hex(0x38BDF8)),
            ("骑行时长", snap.durationFormatted, DashCanvas.hex(0x10B981)),
            ("剩余续航", rngOpt.map { String(format: "%.1f km", $0) } ?? "-- km", rngOpt != nil ? DashCanvas.hex(0x34D399) : muted)
        ]
        let tileW: CGFloat = 152
        let tileGap: CGFloat = 12
        for (i, t) in tiles.enumerated() {
            let tx = 20 + CGFloat(i) * (tileW + tileGap)
            let rect = CGRect(x: tx, y: 368, width: tileW, height: 94)
            DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 12, fill: cardFill, stroke: cardStroke, lineWidth: rc.strokeWidth(1.2))
            DashCanvas.drawText(ctx, t.0, x: rect.midX, y: rect.minY + 16, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
            DashCanvas.drawText(ctx, t.1, x: rect.midX, y: rect.minY + 46, size: 24, color: t.2, align: .center, weight: .heavy)
        }
    }
}
