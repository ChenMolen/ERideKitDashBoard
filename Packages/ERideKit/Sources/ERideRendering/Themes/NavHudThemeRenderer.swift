import CoreGraphics
import ERideDomain
import Foundation
import ImageIO

/// Theme 1: Nav HUD (`navhud`) — symmetrical cockpit with left nav/radar viewport and gull-wing power blade.
enum NavHudThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height

        ctx.setFillColor(DashCanvas.hex(0x020408))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let accent = fx.redlineActive ? DashCanvas.hex(0xFF2D55) : DashCanvas.hex(0x22D3EE)
        DashCanvas.fillRadialGlow(
            ctx,
            center: CGPoint(x: w / 2, y: 175),
            radius: 210,
            innerColor: fx.redlineActive ? DashCanvas.rgba(1.0, 0.12, 0.25, 0.16) : DashCanvas.rgba(0.08, 0.65, 0.85, 0.11),
            outerColor: DashCanvas.rgba(0, 0, 0, 0)
        )

        let navRect = CGRect(x: 12, y: 48, width: 222, height: 210)
        drawNavViewport(ctx, rect: navRect, rc: rc, accent: accent)

        DashCanvas.drawText(ctx, rc.currentTimeString, x: w / 2, y: 50, size: 19, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedColor = !speedFmt.isAvailable
            ? DashCanvas.hex(DashCanvas.mutedSlateHex)
            : (fx.redlineActive ? DashCanvas.hex(0xFFE4E6) : DashCanvas.hex(0xFFFFFF))
        let speedGlow = speedFmt.isAvailable
            ? (fx.redlineActive ? DashCanvas.hex(0xFF2D55, alpha: 0.75) : DashCanvas.hex(0x38BDF8, alpha: 0.35))
            : nil
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: w / 2 - 4,
            y: 70,
            size: 140,
            color: speedColor,
            align: .center,
            weight: .italicBold,
            glowColor: speedGlow,
            glowRadius: 14
        )
        DashCanvas.drawText(ctx, "K M / H", x: w / 2, y: 222, size: 15, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold, tracking: 2.0)

        drawPitchLadder(ctx, x: 256, yTop: 78, height: 150, fillFraction: rc.speedFraction, isLeft: true, accent: accent, rc: rc)
        drawPitchLadder(ctx, x: 592, yTop: 78, height: 150, fillFraction: rc.speedFraction, isLeft: false, accent: accent, rc: rc)

        drawGullWingPowerBlade(ctx, rc: rc)

        let mutedCol = DashCanvas.hex(DashCanvas.mutedSlateHex)
        let vi = DashCanvas.formatVoltageCurrent(voltage: snap.busVoltageVolts, current: nil)
        let hasPower = snap.powerWatts != nil
        let hasG = snap.longitudinalG != nil

        if hasPower {
            let pColor = fx.redlineActive ? DashCanvas.hex(0xFF6B81) : DashCanvas.hex(0xFFFFFF)
            let pText = DashCanvas.formatPowerWatts(fx.displayedPowerW)
            let pW = DashCanvas.measureTextWidth(pText, size: 40, weight: .italicBold)
            DashCanvas.drawText(ctx, pText, x: w / 2 - 12, y: 310, size: 40, color: pColor, align: .center, weight: .italicBold, glowColor: accent, glowRadius: 6)
            DashCanvas.drawText(ctx, "W", x: w / 2 + pW / 2 - 2, y: 328, size: 18, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
            let peakStr = snap.peakPowerWatts.isFinite ? String(format: "%.0fW", snap.peakPowerWatts) : "--W"
            let maxSpdStr = snap.maxSpeedKmh.isFinite ? String(format: "%.0f", snap.maxSpeedKmh) : "--"
            let auxStr = "峰值 \(peakStr) · \(vi.text) · 极速 \(maxSpdStr)"
            DashCanvas.drawText(ctx, auxStr, x: w / 2, y: 358, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)
        } else if hasG {
            let gStr = String(format: "%+.2f G", fx.displayedG)
            DashCanvas.drawText(ctx, gStr, x: w / 2, y: 312, size: 36, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .italicBold)
            DashCanvas.drawText(ctx, "纵向加速 · GPS 兜底", x: w / 2, y: 358, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .center, weight: .bold)
        } else {
            DashCanvas.drawText(ctx, "-- W", x: w / 2, y: 312, size: 36, color: mutedCol, align: .center, weight: .italicBold)
            DashCanvas.drawText(ctx, "峰值 --W · \(vi.text) · 极速 --", x: w / 2, y: 358, size: 13.5, color: mutedCol, align: .center, weight: .bold)
        }

        let srcColor = DashCanvas.domainColor(for: snap.primaryOrigin?.domain)
        let srcLabel = snap.primaryOrigin?.displayLabel ?? "待连接"
        ctx.setFillColor(srcColor)
        ctx.fillEllipse(in: CGRect(x: 22, y: 358, width: 8, height: 8))
        let avgStr = snap.avgSpeedKmh.isFinite ? String(format: "%.1f", snap.avgSpeedKmh) : "--"
        DashCanvas.drawText(
            ctx,
            "\(srcLabel) · 均速 \(avgStr)",
            x: 36,
            y: 355,
            size: 13.5,
            color: snap.primaryOrigin == nil ? mutedCol : DashCanvas.hex(0xCBD5E1),
            align: .left,
            weight: .bold
        )

        let temps = DashCanvas.formatTemps(controller: snap.controllerTempC, motor: snap.motorTempC)
        DashCanvas.drawText(
            ctx,
            "\(temps.text) · \(snap.headingFormatted)",
            x: w - 22,
            y: 355,
            size: 13.5,
            color: temps.isAvailable ? DashCanvas.hex(0xCBD5E1) : mutedCol,
            align: .right,
            weight: .bold
        )

        DashCanvas.drawCore4TelemetryDock(ctx, rc: rc, lightMode: false)
    }

    private static func drawNavViewport(_ ctx: CGContext, rect: CGRect, rc: DashRenderContext, accent: CGColor) {
        let nav = rc.snapshot.navigation
        let thinLine = rc.strokeWidth(1.0)
        let accentLine = rc.strokeWidth(2.0)
        DashCanvas.drawLine(ctx, from: CGPoint(x: rect.minX + 6, y: rect.minY), to: CGPoint(x: rect.minX + 42, y: rect.minY), color: accent, width: accentLine)
        DashCanvas.drawLine(ctx, from: CGPoint(x: rect.maxX - 42, y: rect.minY), to: CGPoint(x: rect.maxX - 6, y: rect.minY), color: accent, width: accentLine)

        if let nav, nav.status == .navigating || nav.status == .rerouting {
            if nav.simpleMode {
                DashCanvas.drawManeuverArrow(ctx, maneuver: nav.maneuver, center: CGPoint(x: rect.midX, y: rect.minY + 66), size: 68, color: accent, glow: true)
                DashCanvas.drawText(ctx, nav.formattedManeuverDistance, x: rect.midX, y: rect.minY + 118, size: 34, color: DashCanvas.hex(0xFFFFFF), align: .center, weight: .bold)
                DashCanvas.drawText(ctx, "余 \(nav.formattedRemainingDistance)", x: rect.midX, y: rect.minY + 168, size: 20, color: accent, align: .center, weight: .bold)
                return
            }

            DashCanvas.fillRoundedRect(ctx, rect: rect.insetBy(dx: 0, dy: 4), radius: 14, fill: DashCanvas.hex(0x060B14), stroke: DashCanvas.rgba(0.15, 0.35, 0.48, 0.45), lineWidth: thinLine)

            if let imgData = nav.darkMapImageData,
               let src = CGImageSourceCreateWithData(imgData as CFData, nil),
               let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                ctx.saveGState()
                let mapRect = CGRect(x: rect.minX + 2, y: rect.minY + 56, width: rect.width - 4, height: rect.height - 62)
                ctx.addPath(CGPath(roundedRect: mapRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
                ctx.clip()
                ctx.translateBy(x: 0, y: mapRect.minY + mapRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(cgImg, in: mapRect)
                ctx.restoreGState()
                ctx.setFillColor(DashCanvas.rgba(0.02, 0.05, 0.10, 0.45))
                ctx.fill(CGRect(x: rect.minX + 2, y: rect.minY + 56, width: rect.width - 4, height: rect.height - 62))
            } else {
                drawTacticalGrid(ctx, rect: CGRect(x: rect.minX + 6, y: rect.minY + 62, width: rect.width - 12, height: rect.height - 88), lineWidth: thinLine)
            }

            DashCanvas.drawManeuverArrow(ctx, maneuver: nav.maneuver, center: CGPoint(x: rect.minX + 28, y: rect.minY + 34), size: 32, color: accent, glow: true)
            DashCanvas.drawText(ctx, nav.formattedManeuverDistance, x: rect.minX + 56, y: rect.minY + 10, size: 28, color: DashCanvas.hex(0xFFFFFF), align: .left, weight: .bold)
            let roadLabel = "\(nav.maneuver.title) \(nav.nextRoadName.isEmpty ? nav.destinationName : nav.nextRoadName)"
            DashCanvas.drawText(ctx, String(roadLabel.prefix(13)), x: rect.minX + 56, y: rect.minY + 42, size: 13.5, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .medium)

            let routeArea = CGRect(x: rect.minX + 18, y: rect.minY + 70, width: rect.width - 36, height: 104)
            if nav.projectedRoutePoints.count >= 2 {
                let path = CGMutablePath()
                for (idx, pt) in nav.projectedRoutePoints.enumerated() {
                    let px = routeArea.midX + CGFloat(pt.x) * (routeArea.width * 0.42)
                    let py = routeArea.midY - CGFloat(pt.y) * (routeArea.height * 0.44)
                    if idx == 0 { path.move(to: CGPoint(x: px, y: py)) } else { path.addLine(to: CGPoint(x: px, y: py)) }
                }
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 10, color: accent)
                ctx.setStrokeColor(accent)
                ctx.setLineWidth(rc.strokeWidth(5))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.setStrokeColor(DashCanvas.hex(0xFFFFFF))
                ctx.setLineWidth(accentLine)
                ctx.addPath(path)
                ctx.strokePath()
                ctx.restoreGState()
            }

            let carPt = CGPoint(x: routeArea.midX, y: routeArea.maxY - 22)
            let carPath = CGMutablePath()
            carPath.move(to: CGPoint(x: carPt.x, y: carPt.y - 12))
            carPath.addLine(to: CGPoint(x: carPt.x - 8, y: carPt.y + 8))
            carPath.addLine(to: CGPoint(x: carPt.x, y: carPt.y + 4))
            carPath.addLine(to: CGPoint(x: carPt.x + 8, y: carPt.y + 8))
            carPath.closeSubpath()
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 8, color: accent)
            ctx.addPath(carPath)
            ctx.setFillColor(DashCanvas.hex(0xFFFFFF))
            ctx.fillPath()
            ctx.restoreGState()

            DashCanvas.drawText(ctx, "余 \(nav.formattedRemainingDistance)", x: rect.minX + 10, y: rect.maxY - 24, size: 13.5, color: DashCanvas.hex(0xF8FAFC), align: .left, weight: .bold)
            DashCanvas.drawText(ctx, nav.formattedRemainingTime, x: rect.maxX - 10, y: rect.maxY - 24, size: 13.5, color: accent, align: .right, weight: .bold)
        } else {
            DashCanvas.fillRoundedRect(ctx, rect: rect.insetBy(dx: 0, dy: 4), radius: 14, fill: DashCanvas.hex(0x050912), stroke: DashCanvas.rgba(0.16, 0.36, 0.48, 0.4), lineWidth: thinLine)
            let c = CGPoint(x: rect.midX, y: rect.midY + 6)
            for r in [CGFloat(26), 52, 76] {
                ctx.setStrokeColor(DashCanvas.rgba(0.15, 0.65, 0.85, 0.20))
                ctx.setLineWidth(thinLine)
                ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
            let sweepDeg = CGFloat((rc.fx.animTime * 75.0).truncatingRemainder(dividingBy: 360))
            let sweepEnd = DashCanvas.pointOnCircle(center: c, radius: 76, deg: sweepDeg)
            DashCanvas.drawLine(ctx, from: c, to: sweepEnd, color: accent, width: accentLine, cap: .round, glowColor: accent, glowRadius: 8)
            DashCanvas.drawText(ctx, "自由巡航雷达", x: rect.minX + 12, y: rect.minY + 14, size: 12.5, color: accent, align: .left, weight: .bold)
            DashCanvas.drawText(ctx, rc.snapshot.headingFormatted, x: rect.maxX - 12, y: rect.minY + 14, size: 12.5, color: DashCanvas.hex(0xCBD5E1), align: .right, weight: .bold)

            let altStr = rc.snapshot.altitudeMeters.flatMap { $0.isFinite ? String(format: "海拔 %.0fm", $0) : nil } ?? "海拔 --m"
            let ecuStr = rc.snapshot.controllerTempC.flatMap { $0.isFinite ? String(format: "电控 %.0f°C", $0) : nil } ?? "电控 --°C"
            DashCanvas.drawText(ctx, altStr, x: rect.minX + 12, y: rect.maxY - 24, size: 12, color: DashCanvas.hex(0x94A3B8), align: .left, weight: .medium)
            DashCanvas.drawText(ctx, ecuStr, x: rect.maxX - 12, y: rect.maxY - 24, size: 12, color: DashCanvas.hex(0x94A3B8), align: .right, weight: .medium)
        }
    }

    private static func drawTacticalGrid(_ ctx: CGContext, rect: CGRect, lineWidth: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(DashCanvas.rgba(0.22, 0.45, 0.62, 0.14))
        ctx.setLineWidth(lineWidth)
        var x = rect.minX
        while x <= rect.maxX {
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += 26
        }
        var y = rect.minY
        while y <= rect.maxY {
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += 26
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawPitchLadder(_ ctx: CGContext, x: CGFloat, yTop: CGFloat, height: CGFloat, fillFraction: CGFloat, isLeft: Bool, accent: CGColor, rc: DashRenderContext) {
        let tickDir: CGFloat = isLeft ? 1 : -1
        let yBottom = yTop + height
        DashCanvas.drawLine(ctx, from: CGPoint(x: x, y: yTop), to: CGPoint(x: x, y: yBottom), color: DashCanvas.rgba(1, 1, 1, 0.18), width: rc.strokeWidth(2.5))
        DashCanvas.drawLine(ctx, from: CGPoint(x: x, y: yTop), to: CGPoint(x: x, y: yTop + height * 0.22), color: DashCanvas.rgba(0.95, 0.22, 0.32, 0.65), width: rc.strokeWidth(3))

        let activeH = height * max(0, min(1, fillFraction))
        if activeH > 2 {
            DashCanvas.drawLine(
                ctx,
                from: CGPoint(x: x, y: yBottom),
                to: CGPoint(x: x, y: yBottom - activeH),
                color: accent,
                width: rc.strokeWidth(3.5),
                cap: .round,
                glowColor: accent,
                glowRadius: 8
            )
        }

        for i in 0...8 {
            let ty = yBottom - (CGFloat(i) / 8.0) * height
            let isMajor = i % 2 == 0
            let len: CGFloat = isMajor ? 14 : 8
            let active = (CGFloat(i) / 8.0) <= fillFraction
            let col = i >= 7 ? DashCanvas.rgba(0.95, 0.25, 0.35, 0.75) : (active ? accent : DashCanvas.rgba(1, 1, 1, 0.28))
            DashCanvas.drawLine(ctx, from: CGPoint(x: x, y: ty), to: CGPoint(x: x + tickDir * len, y: ty), color: col, width: rc.strokeWidth(isMajor ? 2.0 : 1.2))
        }

        let ptrY = yBottom - activeH
        let px = x + tickDir * 16
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: px + tickDir * 7, y: ptrY))
        tri.addLine(to: CGPoint(x: px, y: ptrY - 5))
        tri.addLine(to: CGPoint(x: px, y: ptrY + 5))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(DashCanvas.hex(0xFFFFFF))
        ctx.fillPath()
    }

    private static func drawGullWingPowerBlade(_ ctx: CGContext, rc: DashRenderContext) {
        let w = rc.width
        let midX = w / 2
        let frac = CGFloat(max(0.06, min(1.0, rc.fx.powerFraction)))
        let peakColor = DashCanvas.powerColor(fraction: rc.fx.powerFraction)

        func wingY(atX x: CGFloat) -> CGFloat {
            let d = abs(x - midX) / midX
            return 264 + pow(d, 1.35) * 62
        }

        let basePath = CGMutablePath()
        basePath.move(to: CGPoint(x: 16, y: wingY(atX: 16)))
        for step in stride(from: CGFloat(24), through: w - 16, by: 16) {
            basePath.addLine(to: CGPoint(x: step, y: wingY(atX: step)))
        }
        ctx.saveGState()
        ctx.setStrokeColor(DashCanvas.rgba(0.42, 0.55, 0.68, 0.35))
        ctx.setLineWidth(rc.strokeWidth(4))
        ctx.addPath(basePath)
        ctx.strokePath()
        ctx.restoreGState()

        let redZoneWidth = rc.strokeWidth(4)
        for side in [-1.0, 1.0] as [CGFloat] {
            let x1 = midX + side * (midX * 0.72)
            let x2 = midX + side * (midX - 18)
            DashCanvas.drawLine(ctx, from: CGPoint(x: x1, y: wingY(atX: x1)), to: CGPoint(x: x2, y: wingY(atX: x2)), color: DashCanvas.rgba(0.85, 0.16, 0.28, 0.45), width: redZoneWidth)
        }

        let halfSpan = (midX - 24) * frac
        let leftX = midX - halfSpan
        let rightX = midX + halfSpan

        let bladePath = CGMutablePath()
        bladePath.move(to: CGPoint(x: leftX, y: wingY(atX: leftX)))
        var cur = leftX + 10
        while cur < rightX {
            bladePath.addLine(to: CGPoint(x: cur, y: wingY(atX: cur)))
            cur += 10
        }
        bladePath.addLine(to: CGPoint(x: rightX, y: wingY(atX: rightX)))
        bladePath.addLine(to: CGPoint(x: rightX, y: wingY(atX: rightX) + 12))
        cur = rightX - 10
        while cur > leftX {
            let thickness = 18.0 - (abs(cur - midX) / max(1, halfSpan)) * 7.0
            bladePath.addLine(to: CGPoint(x: cur, y: wingY(atX: cur) + thickness))
            cur -= 10
        }
        bladePath.addLine(to: CGPoint(x: leftX, y: wingY(atX: leftX) + 12))
        bladePath.closeSubpath()

        let glowPath = CGMutablePath()
        glowPath.move(to: CGPoint(x: leftX, y: wingY(atX: leftX) + 12))
        glowPath.addLine(to: CGPoint(x: midX, y: wingY(atX: midX) + 18))
        glowPath.addLine(to: CGPoint(x: rightX, y: wingY(atX: rightX) + 12))
        glowPath.addLine(to: CGPoint(x: rightX, y: wingY(atX: rightX) + 46))
        glowPath.addLine(to: CGPoint(x: midX, y: wingY(atX: midX) + 54))
        glowPath.addLine(to: CGPoint(x: leftX, y: wingY(atX: leftX) + 46))
        glowPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(glowPath)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: DashCanvas.colorSpace,
            colors: [DashCanvas.powerColor(fraction: rc.fx.powerFraction, alpha: 0.25), DashCanvas.rgba(0, 0, 0, 0)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: midX, y: 290), end: CGPoint(x: midX, y: 360), options: [])
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 12, color: peakColor)
        ctx.addPath(bladePath)
        ctx.clip()
        let edgeColor = DashCanvas.powerColor(fraction: rc.fx.powerFraction, alpha: 0.92)
        if let grad = CGGradient(
            colorsSpace: DashCanvas.colorSpace,
            colors: [edgeColor, DashCanvas.hex(0xE0F2FE), edgeColor] as CFArray,
            locations: [0, 0.5, 1]
        ) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: leftX, y: 290), end: CGPoint(x: rightX, y: 290), options: [])
        }
        ctx.restoreGState()

        let tipStroke = rc.strokeWidth(2.5)
        DashCanvas.drawLine(ctx, from: CGPoint(x: leftX, y: wingY(atX: leftX) - 5), to: CGPoint(x: leftX, y: wingY(atX: leftX) + 16), color: DashCanvas.hex(0xFFFFFF), width: tipStroke)
        DashCanvas.drawLine(ctx, from: CGPoint(x: rightX, y: wingY(atX: rightX) - 5), to: CGPoint(x: rightX, y: wingY(atX: rightX) + 16), color: DashCanvas.hex(0xFFFFFF), width: tipStroke)
    }
}
