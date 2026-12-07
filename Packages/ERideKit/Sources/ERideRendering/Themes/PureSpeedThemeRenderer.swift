import CoreGraphics
import ERideDomain
import Foundation

/// Theme 11: Pure Speed (`purespeed`) — oversized speed numerals, controller power strip, and core-4 dock.
enum PureSpeedThemeRenderer {
    static func render(in ctx: CGContext, rc: DashRenderContext) {
        let snap = rc.snapshot
        let fx = rc.fx
        let w = rc.width
        let h = rc.height
        let muted = DashCanvas.hex(DashCanvas.mutedSlateHex)

        DashCanvas.fillLinearGradient(
            ctx,
            rect: CGRect(x: 0, y: 0, width: w, height: h),
            colors: [DashCanvas.hex(0x060A12), DashCanvas.hex(0x020408)],
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: h)
        )

        let isNavigating = snap.navigation.map { $0.status == .navigating || $0.status == .rerouting } ?? false

        if isNavigating, let nav = snap.navigation {
            DashCanvas.drawCompactNavigationCard(
                ctx,
                rect: CGRect(x: 16, y: 54, width: 226, height: 112),
                nav: nav,
                lightMode: false,
                borderWidth: rc.strokeWidth(1.8),
                dividerWidth: rc.strokeWidth(1.0)
            )
            DashCanvas.drawSourcePill(ctx, rect: CGRect(x: 16, y: 176, width: 226, height: 30), origin: snap.primaryOrigin, rightText: rc.currentTimeString, lineWidth: rc.strokeWidth(1.2))
        } else {
            DashCanvas.drawSourcePill(ctx, rect: CGRect(x: 18, y: 54, width: 248, height: 32), origin: snap.primaryOrigin, rightText: rc.currentTimeString, lineWidth: rc.strokeWidth(1.2))
        }

        let speedFmt = DashCanvas.formatSpeedInt(snap.speedKmh != nil ? fx.displayedSpeed : nil)
        let speedCol = !speedFmt.isAvailable
            ? muted
            : (fx.redlineActive ? DashCanvas.hex(0xFF4D6D) : DashCanvas.hex(0xFFFFFF))
        let speedCenterX: CGFloat = isNavigating ? 426 : 368
        DashCanvas.drawText(
            ctx,
            speedFmt.text,
            x: speedCenterX,
            y: 62,
            size: 194,
            color: speedCol,
            align: .center,
            weight: .heavy,
            glowColor: (speedFmt.isAvailable && fx.redlineActive) ? DashCanvas.hex(0xFF2D55, alpha: 0.5) : nil,
            glowRadius: 14
        )
        let speedW = DashCanvas.measureTextWidth(speedFmt.text, size: 194, weight: .heavy)
        DashCanvas.drawText(ctx, "km/h", x: speedCenterX + speedW / 2 + 10, y: 214, size: 24, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)

        let barRect = CGRect(x: 16, y: 282, width: w - 32, height: 10)
        DashCanvas.fillRoundedRect(ctx, rect: barRect, radius: 5, fill: DashCanvas.rgba(1, 1, 1, 0.12))
        if fx.powerFraction > 0.01 {
            let pCol = DashCanvas.powerColor(fraction: fx.powerFraction)
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width * CGFloat(fx.powerFraction), height: 10), radius: 5, fill: pCol)
        } else if fx.regenFraction > 0.02 {
            DashCanvas.fillRoundedRect(ctx, rect: CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width * CGFloat(fx.regenFraction) * 0.45, height: 10), radius: 5, fill: DashCanvas.hex(0x22C55E))
        }

        let stripY: CGFloat = 306
        let stripH: CGFloat = 66
        let gap: CGFloat = 10
        let cellW = (w - 32 - gap * 2) / 3.0

        let powerCellText = snap.powerWatts != nil ? "\(DashCanvas.formatPowerWatts(fx.displayedPowerW)) W" : "-- W"
        let powerCellCol = snap.powerWatts != nil
            ? (fx.displayedPowerW < -20 ? DashCanvas.hex(0x22C55E) : DashCanvas.hex(0xFFFFFF))
            : muted
        let vi = DashCanvas.formatVoltageCurrent(voltage: snap.busVoltageVolts, current: snap.lineCurrentAmps)
        let viText = snap.busVoltageVolts != nil ? vi.text.replacingOccurrences(of: "  ", with: " · ") : "-- V"
        let maxSpdStr = snap.maxSpeedKmh.isFinite ? String(format: "%.0f km/h", snap.maxSpeedKmh) : "-- km/h"
        let temps = DashCanvas.formatTemps(controller: snap.controllerTempC, motor: snap.motorTempC)

        let cells: [(String, String, CGColor)] = [
            ("实时功率", powerCellText, powerCellCol),
            ("电压 / 电流", viText, vi.isAvailable ? DashCanvas.hex(0xFFFFFF) : muted),
            ("极速 / 温度", "\(maxSpdStr) · \(temps.text)", DashCanvas.hex(0xE2E8F0))
        ]
        let cellStrokeW = rc.strokeWidth(1.0)
        for (idx, item) in cells.enumerated() {
            let rect = CGRect(x: 16 + CGFloat(idx) * (cellW + gap), y: stripY, width: cellW, height: stripH)
            DashCanvas.fillRoundedRect(ctx, rect: rect, radius: 12, fill: DashCanvas.rgba(0.08, 0.11, 0.16, 0.78), stroke: DashCanvas.rgba(1, 1, 1, 0.12), lineWidth: cellStrokeW)
            DashCanvas.drawText(ctx, item.0, x: rect.minX + 14, y: rect.minY + 9, size: 13, color: DashCanvas.hex(0xCBD5E1), align: .left, weight: .bold)
            DashCanvas.drawText(ctx, item.1, x: rect.minX + 14, y: rect.minY + 30, size: 22, color: item.2, align: .left, weight: .heavy)
        }

        DashCanvas.drawCore4TelemetryDock(ctx, rc: rc, lightMode: false)
    }
}
