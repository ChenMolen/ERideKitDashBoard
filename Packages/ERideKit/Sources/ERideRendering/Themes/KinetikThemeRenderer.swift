import CoreGraphics
import ERideDomain
import Foundation

/// Theme 3: Kinetik Race (`kinetik`) — notched cyber-grid panel with centered power arc and bottom energy bars.
enum KinetikThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        ctx.setFillColor(DashCanvas.hex(0x040406))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let leftPanel = makeNotchedLeftPath()
        ctx.saveGState()
        ctx.addPath(leftPanel)
        ctx.setFillColor(DashCanvas.hex(0x0A0A0E))
        ctx.fillPath()

        ctx.addPath(leftPanel)
        ctx.clip()
        ctx.setStrokeColor(DashCanvas.rgba(1, 1, 1, 0.035))
        ctx.setLineWidth(rc.strokeWidth(1.0))
        for gx in stride(from: CGFloat(14), to: 610, by: 24) {
            ctx.move(to: CGPoint(x: gx, y: 52)); ctx.addLine(to: CGPoint(x: gx, y: 468))
        }
        for gy in stride(from: CGFloat(52), to: 468, by: 24) {
            ctx.move(to: CGPoint(x: 14, y: gy)); ctx.addLine(to: CGPoint(x: 610, y: gy))
        }
        ctx.strokePath()
        ctx.restoreGState()

        ctx.addPath(leftPanel)
        ctx.setStrokeColor(DashCanvas.rgba(0.45, 0.48, 0.55, 0.45))
        ctx.setLineWidth(rc.strokeWidth(1.5))
        ctx.strokePath()

        let chevron = CGMutablePath()
        chevron.move(to: CGPoint(x: 32, y: 230))
        chevron.addLine(to: CGPoint(x: 17, y: 252))
        chevron.addLine(to: CGPoint(x: 32, y: 274))
        ctx.saveGState()
        ctx.setStrokeColor(DashCanvas.hex(0xF43F5E))
        ctx.setLineWidth(rc.strokeWidth(4.5))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(chevron)
        ctx.strokePath()
        ctx.restoreGState()

        let srcDot = DashCanvas.domainColor(for: snap.primaryOrigin?.domain)
        ctx.setFillColor(srcDot)
        ctx.fillEllipse(in: CGRect(x: 52, y: 72, width: 8, height: 8))
        let srcLabel = snap.primaryOrigin?.displayLabel ?? "待连接"
        DashCanvas.drawText(ctx, srcLabel, x: 68, y: 69, size: 13.5, color: snap.primaryOrigin == nil ? muted : DashCanvas.hex(0xE2E8F0), align: .left, weight: .bold)

        DashCanvas.drawText(ctx, "K I N E T I K", x: 414, y: 68, size: 15, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .bold, tracking: 2.0)
        ctx.setFillColor(DashCanvas.hex(0xF43F5E))
        ctx.fillEllipse(in: CGRect(x: 478, y: 74, width: 6, height: 6))

        DashCanvas.drawText(ctx, "极速", x: 54, y: 106, size: 13, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.0f"), x: 54, y: 126, size: 36, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawLine(ctx, from: CGPoint(x: 54, y: 172), to: CGPoint(x: 100, y: 172), color: DashCanvas.hex(0xFFFFFF), width: rc.strokeWidth(3.5))

        DashCanvas.drawText(ctx, "均速", x: 156, y: 106, size: 13, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.0f"), x: 156, y: 126, size: 36, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawLine(ctx, from: CGPoint(x: 156, y: 172), to: CGPoint(x: 202, y: 172), color: DashCanvas.hex(0xF43F5E), width: rc.strokeWidth(3.5))

        DashCanvas.drawText(ctx, "里程", x: 54, y: 222, size: 13, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        let tripDist = snap.tripDistanceKm.isFinite ? max(0, snap.tripDistanceKm) : 0
        DashCanvas.drawText(ctx, String(format: "%.1f km", tripDist), x: 248, y: 217, size: 20, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .bold)
        DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 248, width: 194, height: 6), radius: 3, fill: DashCanvas.rgba(1, 1, 1, 0.14))
        let tripFrac = CGFloat(min(1.0, tripDist / 30.0))
        if tripFrac > 0 {
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 248, width: max(10, 194 * tripFrac), height: 6), radius: 3, fill: DashCanvas.hex(0xF43F5E))
        }

        DashCanvas.drawText(ctx, "航向", x: 54, y: 294, size: 13, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, snap.headingFormatted, x: 248, y: 289, size: 20, color: snap.headingDegrees != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .right, weight: .bold)
        DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 320, width: 194, height: 6), radius: 3, fill: DashCanvas.rgba(1, 1, 1, 0.14))
        if let rpm = snap.motorRPM {
            let rpmFrac = CGFloat(min(1.0, Double(max(0, rpm)) / 1200.0))
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 320, width: max(10, 194 * rpmFrac), height: 6), radius: 3, fill: DashCanvas.hex(0xE2E8F0))
        }

        let arcCenter = CGPoint(x: 420, y: 234)
        let arcR: CGFloat = 132
        let arcWidth = rc.strokeWidth(16)
        DashCanvas.strokeArc(ctx, center: arcCenter, radius: arcR, startDeg: 142, endDeg: 178, color: DashCanvas.rgba(0.10, 0.55, 0.42, 0.28), lineWidth: arcWidth)
        DashCanvas.strokeArc(ctx, center: arcCenter, radius: arcR, startDeg: 180, endDeg: 398, color: DashCanvas.rgba(1, 1, 1, 0.12), lineWidth: arcWidth)
        DashCanvas.strokeArc(ctx, center: arcCenter, radius: arcR, startDeg: 344, endDeg: 398, color: DashCanvas.rgba(0.95, 0.18, 0.28, 0.32), lineWidth: arcWidth)

        if fx.regenFraction > 0.02 {
            let span = CGFloat(fx.regenFraction) * 34
            DashCanvas.strokeArc(ctx, center: arcCenter, radius: arcR, startDeg: 178 - span, endDeg: 178, color: DashCanvas.hex(0x10B981), lineWidth: arcWidth, glowColor: DashCanvas.hex(0x10B981), glowRadius: 8)
        }
        if fx.powerFraction > 0.01 {
            let pEnd = 180.0 + CGFloat(fx.powerFraction) * 218.0
            let arcCol = fx.redlineActive ? DashCanvas.hex(0xFF2A4B) : DashCanvas.hex(0xFFFFFF)
            DashCanvas.strokeArc(ctx, center: arcCenter, radius: arcR, startDeg: 180, endDeg: pEnd, color: arcCol, lineWidth: arcWidth, glowColor: fx.redlineActive ? DashCanvas.hex(0xFF2A4B) : DashCanvas.rgba(1, 1, 1, 0.35), glowRadius: 12)
        }

        DashCanvas.drawLine(ctx, from: CGPoint(x: arcCenter.x - arcR - 12, y: arcCenter.y), to: CGPoint(x: arcCenter.x - arcR + 12, y: arcCenter.y), color: DashCanvas.hex(0xFFFFFF), width: rc.strokeWidth(2.5))
        DashCanvas.drawText(ctx, "回收", x: arcCenter.x - arcR + 10, y: arcCenter.y + 88, size: 12, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
        DashCanvas.drawText(ctx, String(format: "%.0f W", rc.maxPowerWatts), x: arcCenter.x + arcR - 6, y: arcCenter.y + 88, size: 12, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)

        let loadCenter = CGPoint(x: 580, y: 248)
        ctx.setStrokeColor(fx.redlineActive ? DashCanvas.hex(0xFF2A4B) : DashCanvas.hex(0xF43F5E, alpha: 0.6))
        ctx.setLineWidth(rc.strokeWidth(fx.redlineActive ? 3.5 : 2.0))
        ctx.strokeEllipse(in: CGRect(x: loadCenter.x - 10, y: loadCenter.y - 10, width: 20, height: 20))
        DashCanvas.drawText(ctx, "满载", x: loadCenter.x, y: loadCenter.y + 15, size: 12, color: DashCanvas.hex(0xF43F5E), align: .center, weight: .bold)

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        DashCanvas.drawText(ctx, speedFmt.text, x: arcCenter.x, y: arcCenter.y - 68, size: 98, color: speedFmt.isAvailable ? DashCanvas.hex(0xFFFFFF) : muted, align: .center, weight: .heavy)
        DashCanvas.drawText(ctx, "km/h", x: arcCenter.x, y: arcCenter.y + 42, size: 16, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .bold)

        if snap.powerWatts != nil {
            DashCanvas.drawText(ctx, "\(DashCanvas.formatPowerWatts(fx.displayedPowerW)) W", x: arcCenter.x, y: arcCenter.y + 84, size: 28, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .heavy)
            DashCanvas.drawText(ctx, "实时功率", x: arcCenter.x, y: arcCenter.y + 120, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
        } else if snap.longitudinalG != nil {
            DashCanvas.drawText(ctx, String(format: "%+.2f G", fx.displayedG), x: arcCenter.x, y: arcCenter.y + 84, size: 28, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .heavy)
            DashCanvas.drawText(ctx, "纵向 G 值", x: arcCenter.x, y: arcCenter.y + 120, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
        } else {
            DashCanvas.drawText(ctx, "-- W", x: arcCenter.x, y: arcCenter.y + 84, size: 28, color: muted, align: .center, weight: .heavy)
            DashCanvas.drawText(ctx, "实时功率", x: arcCenter.x, y: arcCenter.y + 120, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
        }

        let barW: CGFloat = 532
        let batOpt = snap.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }
        let voltStr = snap.busVoltageVolts.flatMap { $0.isFinite ? String(format: " · %.1fV", $0) : nil } ?? ""
        let batLabel = batOpt.map { String(format: "%.0f%%%@", $0, voltStr) } ?? (voltStr.isEmpty ? "--%" : "--%\(voltStr)")
        DashCanvas.drawText(ctx, "车电", x: 54, y: 386, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, batLabel, x: 586, y: 382, size: 20, color: batOpt != nil ? DashCanvas.hex(0xFFFFFF) : muted, align: .right, weight: .heavy)
        DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 408, width: barW, height: 6), radius: 3, fill: DashCanvas.rgba(1, 1, 1, 0.14))
        if let bat = batOpt, bat > 0 {
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 408, width: barW * CGFloat(bat / 100.0), height: 6), radius: 3, fill: DashCanvas.hex(0xFFFFFF))
        }

        let rangeOpt = snap.estimatedRangeKm.flatMap { $0.isFinite ? max(0, $0) : nil }
        let rangeLabel = rangeOpt.map { String(format: "%.1f km", $0) } ?? "-- km"
        DashCanvas.drawText(ctx, "续航", x: 54, y: 425, size: 13, color: DashCanvas.hex(0xF43F5E), align: .left, weight: .medium)
        DashCanvas.drawText(ctx, rangeLabel, x: 586, y: 421, size: 20, color: rangeOpt != nil ? DashCanvas.hex(0xF43F5E) : muted, align: .right, weight: .heavy)
        DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 447, width: barW, height: 6), radius: 3, fill: DashCanvas.rgba(1, 1, 1, 0.14))
        if let rng = rangeOpt, rng > 0 {
            let rangeFrac = CGFloat(min(1.0, rng / 80.0))
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: 54, y: 447, width: barW * rangeFrac, height: 6), radius: 3, fill: DashCanvas.hex(0xF43F5E))
        }

        let rightCard = CGRect(x: 616, y: 274, width: 220, height: 194)
        DashCanvas.fillRoundedRect(ctx, rect: rightCard, radius: 12, fill: DashCanvas.hex(0x0B0B10), stroke: DashCanvas.rgba(0.45, 0.48, 0.55, 0.45), lineWidth: rc.strokeWidth(1.5))

        DashCanvas.drawText(ctx, rc.currentTimeString, x: 632, y: 288, size: 36, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawText(ctx, "当前时间", x: 632, y: 332, size: 12.5, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)

        let peakStr = (snap.powerWatts != nil || snap.peakPowerWatts > 0) ? String(format: "%.0f W", snap.peakPowerWatts) : "-- W"
        DashCanvas.drawText(ctx, peakStr, x: 632, y: 356, size: 26, color: (snap.powerWatts != nil || snap.peakPowerWatts > 0) ? DashCanvas.hex(0xF43F5E) : muted, align: .left, weight: .heavy)
        DashCanvas.drawText(ctx, "峰值功率", x: 632, y: 388, size: 12.5, color: DashCanvas.hex(0xF43F5E, alpha: 0.85), align: .left, weight: .medium)

        let delta = fx.displayedSpeed - (snap.avgSpeedKmh.isFinite ? snap.avgSpeedKmh : 0)
        let deltaBox = CGRect(x: 632, y: 414, width: 188, height: 26)
        DashCanvas.fillRoundedRect(ctx, rect: deltaBox, radius: 4, fill: DashCanvas.hex(0x14151B), stroke: DashCanvas.rgba(1, 1, 1, 0.25), lineWidth: rc.strokeWidth(1.0))
        let deltaFrac = CGFloat(max(0, min(1, abs(delta) / 30.0)))
        if deltaFrac > 0.02 {
            let fillR = CGRect(x: deltaBox.minX + 2, y: deltaBox.minY + 2, width: (deltaBox.width - 4) * deltaFrac, height: deltaBox.height - 4)
            DashCanvas.fillLinearGradient(
                ctx,
                rect: fillR,
                colors: [delta >= 0 ? DashCanvas.hex(0xFFFFFF) : DashCanvas.hex(0xF43F5E), DashCanvas.rgba(0, 0, 0, 0)],
                start: CGPoint(x: fillR.minX, y: fillR.midY),
                end: CGPoint(x: fillR.maxX, y: fillR.midY)
            )
        }
        DashCanvas.drawText(ctx, String(format: "%+.1f", delta), x: deltaBox.maxX - 8, y: deltaBox.minY + 5, size: 15, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .bold)
        DashCanvas.drawText(ctx, "均速差值", x: 632, y: 445, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
    }

    private static func makeNotchedLeftPath() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 28, y: 54))
        p.addLine(to: CGPoint(x: 594, y: 54))
        p.addLine(to: CGPoint(x: 608, y: 68))
        p.addLine(to: CGPoint(x: 608, y: 468))
        p.addLine(to: CGPoint(x: 28, y: 468))
        p.addLine(to: CGPoint(x: 14, y: 454))
        p.addLine(to: CGPoint(x: 14, y: 282))
        p.addLine(to: CGPoint(x: 6, y: 266))
        p.addLine(to: CGPoint(x: 6, y: 238))
        p.addLine(to: CGPoint(x: 14, y: 222))
        p.addLine(to: CGPoint(x: 14, y: 68))
        p.closeSubpath()
        return p
    }
}
