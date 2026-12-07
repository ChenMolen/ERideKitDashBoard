import CoreGraphics
import ERideDomain
import Foundation

/// Theme 2: Virtual Cockpit (`cockpit`) — dual metallic dials with glowing red needle and embedded nav/TPMS.
enum CockpitThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let w = rc.width
        let h = rc.height

        ctx.setFillColor(DashCanvas.hex(0x030508))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let speedCenter = CGPoint(x: 424, y: 214)
        let speedR: CGFloat = 160
        drawMainSpeedDial(ctx, center: speedCenter, radius: speedR, rc: rc)

        if let nav = snap.navigation, nav.status == .navigating || nav.status == .rerouting {
            DashCanvas.drawCompactNavigationCard(
                ctx,
                rect: CGRect(x: 16, y: 56, width: 224, height: 118),
                nav: nav,
                lightMode: false,
                borderWidth: rc.strokeWidth(1.8),
                dividerWidth: rc.strokeWidth(1.0)
            )
            drawCompactPowerCard(ctx, rect: CGRect(x: 16, y: 186, width: 224, height: 186), rc: rc)
        } else {
            let powerCenter = CGPoint(x: 120, y: 152)
            drawPowerSubDial(ctx, center: powerCenter, radius: 92, rc: rc)
            drawLeftAuxCard(ctx, rect: CGRect(x: 18, y: 260, width: 204, height: 112), rc: rc)
        }

        drawRightAuxCard(ctx, rect: CGRect(x: 622, y: 268, width: 210, height: 104), rc: rc)
        DashCanvas.drawCore4TelemetryDock(ctx, rc: rc, lightMode: false)
    }

    private static func drawMainSpeedDial(_ ctx: CGContext, center: CGPoint, radius: CGFloat, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let maxScale = Double(rc.maxSpeedScale)

        if fx.redlineGlow > 0.05 {
            DashCanvas.fillRadialGlow(
                ctx,
                center: center,
                radius: radius + 36,
                innerColor: DashCanvas.rgba(0.95, 0.12, 0.18, CGFloat(0.24 * fx.redlineGlow)),
                outerColor: DashCanvas.rgba(0, 0, 0, 0)
            )
        }

        let dialRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.addEllipse(in: dialRect)
        ctx.clip()
        DashCanvas.fillLinearGradient(
            ctx,
            rect: dialRect,
            colors: [DashCanvas.hex(0x1B222C), DashCanvas.hex(0x0B0F15), DashCanvas.hex(0x141A22)],
            start: CGPoint(x: center.x, y: dialRect.minY),
            end: CGPoint(x: center.x, y: dialRect.maxY)
        )
        ctx.restoreGState()

        ctx.setStrokeColor(DashCanvas.hex(0x8896A8, alpha: 0.72))
        ctx.setLineWidth(rc.strokeWidth(4.5))
        ctx.strokeEllipse(in: dialRect)
        ctx.setStrokeColor(DashCanvas.hex(0x2D3748))
        ctx.setLineWidth(rc.strokeWidth(1.5))
        ctx.strokeEllipse(in: dialRect.insetBy(dx: 8, dy: 8))

        let startDeg: CGFloat = 138
        let sweepDeg: CGFloat = 264
        let redStartDeg = startDeg + sweepDeg * 0.75

        ctx.saveGState()
        let sector = CGMutablePath()
        sector.addArc(center: center, radius: radius - 10, startAngle: redStartDeg * .pi / 180, endAngle: (startDeg + sweepDeg) * .pi / 180, clockwise: false)
        sector.addArc(center: center, radius: radius - 64, startAngle: (startDeg + sweepDeg) * .pi / 180, endAngle: redStartDeg * .pi / 180, clockwise: true)
        sector.closeSubpath()
        ctx.addPath(sector)
        ctx.setFillColor(DashCanvas.rgba(0.92, 0.10, 0.16, fx.redlineActive ? 0.65 : 0.48))
        ctx.fillPath()
        ctx.restoreGState()

        let majorStep = maxScale >= 100 ? 20 : 10
        let totalTicks = DashCanvas.safeInt(maxScale / 2, min: 20, max: 500)
        for i in 0...totalTicks {
            let valInt = i * 2
            let val = Double(valInt)
            let frac = CGFloat(val / maxScale)
            let deg = startDeg + sweepDeg * frac
            let isMajor = valInt % majorStep == 0
            let isMid = valInt % (majorStep / 2) == 0
            let isRed = frac >= 0.75

            let outer = DashCanvas.pointOnCircle(center: center, radius: radius - 11, deg: deg)
            let innerLen: CGFloat = isMajor ? 18 : (isMid ? 12 : 7)
            let inner = DashCanvas.pointOnCircle(center: center, radius: radius - 11 - innerLen, deg: deg)
            let tickCol = isRed
                ? (isMajor ? DashCanvas.hex(0xFFFFFF) : DashCanvas.hex(0xFCA5A5, alpha: 0.75))
                : (isMajor ? DashCanvas.hex(0xF1F5F9) : DashCanvas.hex(0x64748B))
            DashCanvas.drawLine(ctx, from: inner, to: outer, color: tickCol, width: rc.strokeWidth(isMajor ? 2.6 : 1.1))

            if isMajor {
                let lblPt = DashCanvas.pointOnCircle(center: center, radius: radius - 45, deg: deg)
                DashCanvas.drawText(
                    ctx,
                    "\(valInt)",
                    x: lblPt.x,
                    y: lblPt.y - 11,
                    size: 21,
                    color: isRed ? DashCanvas.hex(0xFFFFFF) : DashCanvas.hex(0xE2E8F0),
                    align: .center,
                    weight: .italicBold
                )
            }
        }

        let needleDeg = startDeg + sweepDeg * rc.speedFraction
        let needleInner = DashCanvas.pointOnCircle(center: center, radius: 98, deg: needleDeg)
        let needleTip = DashCanvas.pointOnCircle(center: center, radius: radius - 10, deg: needleDeg)
        DashCanvas.drawLine(ctx, from: needleInner, to: needleTip, color: DashCanvas.hex(0xFF2D3A), width: rc.strokeWidth(4.5), cap: .round, glowColor: DashCanvas.hex(0xFF1E2D), glowRadius: 12)
        DashCanvas.drawLine(ctx, from: needleInner, to: needleTip, color: DashCanvas.hex(0xFFE4E6), width: rc.strokeWidth(1.6), cap: .round)

        let innerR: CGFloat = 100
        let innerRect = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
        ctx.setFillColor(DashCanvas.hex(0x0B0E14))
        ctx.fillEllipse(in: innerRect)
        ctx.setStrokeColor(DashCanvas.hex(0x64748B, alpha: 0.65))
        ctx.setLineWidth(rc.strokeWidth(2.0))
        ctx.strokeEllipse(in: innerRect)

        // Performance red slant mark + brand-neutral ERIDE badge.
        let badgeY = center.y - 68
        let slant = CGMutablePath()
        slant.move(to: CGPoint(x: center.x - 52, y: badgeY + 13))
        slant.addLine(to: CGPoint(x: center.x - 47, y: badgeY))
        slant.addLine(to: CGPoint(x: center.x - 35, y: badgeY))
        slant.addLine(to: CGPoint(x: center.x - 40, y: badgeY + 13))
        slant.closeSubpath()
        ctx.addPath(slant)
        ctx.setFillColor(DashCanvas.hex(0xEF4444))
        ctx.fillPath()
        DashCanvas.drawText(ctx, "ERIDE", x: center.x + 12, y: badgeY - 1, size: 15, color: DashCanvas.hex(0xF8FAFC), align: .center, weight: .italicBold, tracking: 1.4)
        DashCanvas.drawText(ctx, "km/h", x: center.x, y: center.y - 46, size: 15, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedCol = speedFmt.isAvailable ? DashCanvas.hex(0xF8FAFC) : DashCanvas.hex(DashCanvas.mutedSlateHex)
        DashCanvas.drawText(ctx, speedFmt.text, x: center.x, y: center.y - 34, size: 84, color: speedCol, align: .center, weight: .heavy)

        let liveSpeed = snap.speedKmh ?? 0
        let modeTitle = fx.redlineActive ? "全速爆发" : (fx.powerLevel == .regen ? "动能回收" : (liveSpeed > 1 ? "运动模式" : "准备就绪"))
        let modeCol = fx.redlineActive ? DashCanvas.hex(0xFF3B4E) : (fx.powerLevel == .regen ? DashCanvas.hex(0x10B981) : DashCanvas.hex(0xEF4444))
        DashCanvas.drawText(ctx, modeTitle, x: center.x, y: center.y + 58, size: 15, color: modeCol, align: .center, weight: .bold)
        DashCanvas.drawLine(ctx, from: CGPoint(x: center.x - 24, y: center.y + 80), to: CGPoint(x: center.x + 24, y: center.y + 80), color: modeCol, width: rc.strokeWidth(2.0), glowColor: modeCol, glowRadius: 6)

        let isReady = snap.controllerConnected || snap.vehicleHeadConnected || snap.isSimulated
        DashCanvas.drawText(ctx, isReady ? "READY" : "WAIT", x: center.x, y: center.y + radius - 34, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold, tracking: 1.5)
    }

    private static func drawPowerSubDial(_ ctx: CGContext, center: CGPoint, radius: CGFloat, rc: DashRenderContext) {
        let fx = rc.fx
        let snap = rc.snapshot
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()
        DashCanvas.fillLinearGradient(
            ctx,
            rect: rect,
            colors: [DashCanvas.hex(0x1A212B), DashCanvas.hex(0x0B0F15)],
            start: CGPoint(x: center.x, y: rect.minY),
            end: CGPoint(x: center.x, y: rect.maxY)
        )
        ctx.restoreGState()

        ctx.setStrokeColor(DashCanvas.hex(0x8896A8, alpha: 0.7))
        ctx.setLineWidth(rc.strokeWidth(3))
        ctx.strokeEllipse(in: rect)

        DashCanvas.strokeArc(ctx, center: center, radius: radius - 14, startDeg: 125, endDeg: 395, color: DashCanvas.rgba(1, 1, 1, 0.10), lineWidth: rc.strokeWidth(10))
        DashCanvas.strokeArc(ctx, center: center, radius: radius - 14, startDeg: 342, endDeg: 395, color: DashCanvas.rgba(0.92, 0.14, 0.22, 0.45), lineWidth: rc.strokeWidth(10))
        if fx.regenFraction > 0.02 {
            let regenSpan = CGFloat(fx.regenFraction) * 38.0
            DashCanvas.strokeArc(ctx, center: center, radius: radius - 14, startDeg: 165 - regenSpan, endDeg: 165, color: DashCanvas.hex(0x10B981), lineWidth: rc.strokeWidth(10), glowColor: DashCanvas.hex(0x10B981), glowRadius: 6)
        }
        if fx.powerFraction > 0.01 {
            let pEnd = 165.0 + CGFloat(fx.powerFraction) * 230.0
            let arcCol = fx.redlineActive ? DashCanvas.hex(0xFF3B4E) : DashCanvas.hex(0xF8FAFC)
            DashCanvas.strokeArc(ctx, center: center, radius: radius - 14, startDeg: 165, endDeg: pEnd, color: arcCol, lineWidth: rc.strokeWidth(10), glowColor: fx.redlineActive ? DashCanvas.hex(0xFF2D3A) : nil, glowRadius: 8)
            let p1 = DashCanvas.pointOnCircle(center: center, radius: radius - 22, deg: pEnd)
            let p2 = DashCanvas.pointOnCircle(center: center, radius: radius - 5, deg: pEnd)
            DashCanvas.drawLine(ctx, from: p1, to: p2, color: DashCanvas.hex(0xEF4444), width: rc.strokeWidth(3))
        }

        ctx.setStrokeColor(DashCanvas.rgba(1, 1, 1, 0.16))
        ctx.setLineWidth(rc.strokeWidth(1.2))
        ctx.strokeEllipse(in: rect.insetBy(dx: 24, dy: 24))

        if snap.powerWatts != nil {
            DashCanvas.drawText(ctx, "实时功率", x: center.x, y: center.y - 46, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
            let pColor = fx.redlineActive ? DashCanvas.hex(0xFF5A67) : DashCanvas.hex(0xF8FAFC)
            DashCanvas.drawText(ctx, DashCanvas.formatPowerWatts(fx.displayedPowerW), x: center.x, y: center.y - 22, size: 32, color: pColor, align: .center, weight: .heavy)
            DashCanvas.drawText(ctx, "W", x: center.x, y: center.y + 18, size: 15, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)
            DashCanvas.drawText(ctx, String(format: "%.0f W", rc.maxPowerWatts), x: center.x, y: center.y + 42, size: 12, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
        } else if snap.longitudinalG != nil {
            DashCanvas.drawText(ctx, "纵向 G 值", x: center.x, y: center.y - 42, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
            DashCanvas.drawText(ctx, String(format: "%+.2f", fx.displayedG), x: center.x, y: center.y - 16, size: 30, color: DashCanvas.hex(0x38BDF8), align: .center, weight: .heavy)
            DashCanvas.drawText(ctx, "G", x: center.x, y: center.y + 22, size: 14, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)
        } else {
            DashCanvas.drawText(ctx, "实时功率", x: center.x, y: center.y - 46, size: 13, color: DashCanvas.hex(0x94A3B8), align: .center, weight: .medium)
            DashCanvas.drawText(ctx, "--", x: center.x, y: center.y - 22, size: 32, color: DashCanvas.hex(DashCanvas.mutedSlateHex), align: .center, weight: .heavy)
            DashCanvas.drawText(ctx, "W", x: center.x, y: center.y + 18, size: 15, color: DashCanvas.hex(DashCanvas.mutedSlateHex), align: .center, weight: .bold)
        }
    }

    private static func drawCompactPowerCard(_ ctx: CGContext, rect: CGRect, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 14, fill: DashCanvas.rgba(0.08, 0.11, 0.16, 0.90), stroke: DashCanvas.rgba(1, 1, 1, 0.14), lineWidth: rc.strokeWidth(1.2))
        DashCanvas.drawText(ctx, "实时功率", x: rect.minX + 14, y: rect.minY + 14, size: 14, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)

        let pText: String
        let pCol: CGColor
        if snap.powerWatts != nil {
            pText = "\(DashCanvas.formatPowerWatts(fx.displayedPowerW)) W"
            pCol = fx.redlineActive ? DashCanvas.hex(0xFF4D6D) : DashCanvas.hex(0xFFFFFF)
        } else if snap.longitudinalG != nil {
            pText = String(format: "%+.2f G", fx.displayedG)
            pCol = DashCanvas.hex(0xFFFFFF)
        } else {
            pText = "-- W"
            pCol = DashCanvas.hex(DashCanvas.mutedSlateHex)
        }
        DashCanvas.drawText(ctx, pText, x: rect.minX + 14, y: rect.minY + 40, size: 34, color: pCol, align: .left, weight: .heavy)

        let bar = CGRect(x: rect.minX + 14, y: rect.minY + 90, width: rect.width - 28, height: 8)
        DashCanvas.fillRoundedRect(ctx, rect: bar, radius: 4, fill: DashCanvas.rgba(1, 1, 1, 0.14))
        if fx.powerFraction > 0.01 {
            DashCanvas.fillRoundedRect(
                ctx,
                rect: CGRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(fx.powerFraction), height: bar.height),
                radius: 4,
                fill: DashCanvas.powerColor(fraction: fx.powerFraction)
            )
        }

        DashCanvas.drawLine(ctx, from: CGPoint(x: rect.minX + 14, y: rect.minY + 114), to: CGPoint(x: rect.maxX - 14, y: rect.minY + 114), color: DashCanvas.rgba(1, 1, 1, 0.12), width: rc.strokeWidth(1.0))
        DashCanvas.drawText(ctx, "极速", x: rect.minX + 14, y: rect.minY + 124, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, "均速", x: rect.maxX - 14, y: rect.minY + 124, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .right, weight: .bold)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), x: rect.minX + 14, y: rect.minY + 144, size: 24, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.1f"), x: rect.maxX - 14, y: rect.minY + 144, size: 24, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .heavy)
    }

    private static func drawLeftAuxCard(_ ctx: CGContext, rect: CGRect, rc: DashRenderContext) {
        let snap = rc.snapshot
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)
        DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 14, fill: DashCanvas.rgba(0.08, 0.11, 0.16, 0.88), stroke: DashCanvas.rgba(1, 1, 1, 0.14), lineWidth: rc.strokeWidth(1.2))
        DashCanvas.drawText(ctx, "极速", x: rect.minX + 14, y: rect.minY + 12, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, "均速", x: rect.maxX - 14, y: rect.minY + 12, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .right, weight: .bold)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.maxSpeedKmh, format: "%.1f"), x: rect.minX + 14, y: rect.minY + 32, size: 26, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .heavy)
        DashCanvas.drawText(ctx, DashCanvas.formatFinite(snap.avgSpeedKmh, format: "%.1f"), x: rect.maxX - 14, y: rect.minY + 32, size: 26, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .heavy)

        DashCanvas.drawLine(ctx, from: CGPoint(x: rect.minX + 14, y: rect.minY + 72), to: CGPoint(x: rect.maxX - 14, y: rect.minY + 72), color: DashCanvas.rgba(1, 1, 1, 0.12), width: rc.strokeWidth(1.0))
        let dotCol = DashCanvas.domainColor(for: snap.primaryOrigin?.domain)
        ctx.setFillColor(dotCol)
        ctx.fillEllipse(in: CGRect(x: rect.minX + 14, y: rect.minY + 85, width: 8, height: 8))
        let srcLabel = snap.primaryOrigin?.displayLabel ?? "待连接"
        DashCanvas.drawText(ctx, srcLabel, x: rect.minX + 28, y: rect.minY + 82, size: 13.5, color: snap.primaryOrigin == nil ? muted : DashCanvas.hex(0xE2E8F0), align: .left, weight: .bold)

        let rpmFmt = DashCanvas.formatRPM(snap.motorRPM)
        DashCanvas.drawText(ctx, rpmFmt.text, x: rect.maxX - 14, y: rect.minY + 82, size: 13.5, color: rpmFmt.isAvailable ? DashCanvas.hex(0xCBD5E1) : muted, align: .right, weight: .bold)
    }

    private static func drawRightAuxCard(_ ctx: CGContext, rect: CGRect, rc: DashRenderContext) {
        let snap = rc.snapshot
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)
        DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 14, fill: DashCanvas.rgba(0.08, 0.11, 0.16, 0.88), stroke: DashCanvas.rgba(1, 1, 1, 0.14), lineWidth: rc.strokeWidth(1.2))
        DashCanvas.drawText(ctx, "电压", x: rect.minX + 14, y: rect.minY + 12, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
        DashCanvas.drawText(ctx, "峰值功率", x: rect.maxX - 14, y: rect.minY + 12, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .right, weight: .bold)

        let vFmt = DashCanvas.formatVoltageCurrent(voltage: snap.busVoltageVolts, current: nil)
        DashCanvas.drawText(ctx, vFmt.isAvailable ? vFmt.text : "--V", x: rect.minX + 14, y: rect.minY + 32, size: 24, color: vFmt.isAvailable ? DashCanvas.hex(0xFFFFFF) : muted, align: .left, weight: .heavy)
        let peakStr = snap.powerWatts != nil || snap.peakPowerWatts > 0 ? String(format: "%.0fW", snap.peakPowerWatts) : "--W"
        DashCanvas.drawText(ctx, peakStr, x: rect.maxX - 14, y: rect.minY + 32, size: 24, color: (snap.powerWatts != nil || snap.peakPowerWatts > 0) ? DashCanvas.hex(0xFBBF24) : muted, align: .right, weight: .heavy)

        DashCanvas.drawLine(ctx, from: CGPoint(x: rect.minX + 14, y: rect.minY + 68), to: CGPoint(x: rect.maxX - 14, y: rect.minY + 68), color: DashCanvas.rgba(1, 1, 1, 0.12), width: rc.strokeWidth(1.0))
        if let tpms = snap.tirePressure, tpms.hasSamples {
            let alert = tpms.hasAnyAlert
            let tpCol = alert ? DashCanvas.hex(0xFCA5A5) : DashCanvas.hex(0x38BDF8)
            DashCanvas.drawTireGlyph(ctx, center: CGPoint(x: rect.minX + 20, y: rect.minY + 86), radius: 5.5, color: alert ? DashCanvas.hex(0xEF4444) : DashCanvas.hex(0x38BDF8), lineWidth: rc.strokeWidth(2.2))
            DashCanvas.drawText(ctx, tpms.compactBarSummary, x: rect.minX + 32, y: rect.minY + 78, size: 13.5, color: tpCol, align: .left, weight: .bold)
            DashCanvas.drawText(ctx, rc.currentTimeString, x: rect.maxX - 14, y: rect.minY + 78, size: 13.5, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .bold)
        } else {
            let temps = DashCanvas.formatTemps(controller: snap.controllerTempC, motor: snap.motorTempC)
            let cStr = snap.controllerTempC.flatMap { $0.isFinite ? String(format: "%.0f°", $0) : nil } ?? "--°"
            let mStr = snap.motorTempC.flatMap { $0.isFinite ? String(format: "%.0f°", $0) : nil } ?? "--°"
            DashCanvas.drawText(ctx, "控 \(cStr) / 机 \(mStr)", x: rect.minX + 14, y: rect.minY + 78, size: 13.5, color: temps.isAvailable ? DashCanvas.hex(0xCBD5E1) : muted, align: .left, weight: .bold)
            DashCanvas.drawText(ctx, rc.currentTimeString, x: rect.maxX - 14, y: rect.minY + 78, size: 13.5, color: DashCanvas.hex(0xFFFFFF), align: .right, weight: .bold)
        }
    }
}
