import CoreGraphics
import CoreVideo
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Thread-safe dashboard vector rendering engine (11 fixed-skeleton themes, CoreGraphics + CoreText).
/// Dynamically caches `CVPixelBufferPool` and `CGContext` instances per target `(width, height)`
/// defined by `DashScreenProfile`.
public final class DashboardRenderer: @unchecked Sendable {
    private struct SizeKey: Hashable {
        let width: Int
        let height: Int
    }

    private let lock = NSLock()
    private let previewContextLock = NSLock()
    private var pools: [SizeKey: CVPixelBufferPool] = [:]
    private var previewContexts: [SizeKey: CGContext] = [:]
    private var fxState = RenderPowerFX()

    public init() {
        _ = pool(for: SizeKey(width: DashScreenProfiles.standard848x480.width, height: DashScreenProfiles.standard848x480.height))
    }

    public func resetFX() {
        lock.withLock { fxState = RenderPowerFX() }
    }

    /// Renders a frame wrapped in a Pure-Foundation `DisplayFrame` with zero-copy `CVPixelBuffer`.
    public func renderFrame(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480
    ) -> DisplayFrame? {
        guard let buffer = renderPixelBuffer(themeID: themeID, signals: signals, screenProfile: screenProfile) else {
            return nil
        }
        return Self.wrapPixelBuffer(buffer, timestampUptime: signals.nowUptime)
    }

    /// Wraps an existing `CVPixelBuffer` into a `DisplayFrame`.
    public static func wrapPixelBuffer(_ buffer: CVPixelBuffer, timestampUptime: TimeInterval) -> DisplayFrame {
        DisplayFrame(
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            pixelFormat: .bgra32,
            timestampUptime: timestampUptime,
            nativeBuffer: buffer as AnyObject,
            pixelData: nil
        )
    }

    /// Safely extracts a `CVPixelBuffer` from `DisplayFrame.nativeBuffer` using CoreFoundation TypeID verification.
    public static func pixelBuffer(from frame: DisplayFrame) -> CVPixelBuffer? {
        guard let obj = frame.nativeBuffer else { return nil }
        let cfRef = obj as CFTypeRef
        guard CFGetTypeID(cfRef) == CVPixelBufferGetTypeID() else { return nil }
        return unsafeBitCast(cfRef, to: CVPixelBuffer.self)
    }

    /// Renders a frame to a pooled 32BGRA `CVPixelBuffer` at `screenProfile` dimensions.
    public func renderPixelBuffer(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480
    ) -> CVPixelBuffer? {
        renderPixelBufferWithOptionalPreview(
            themeID: themeID,
            signals: signals,
            screenProfile: screenProfile,
            capturePreviewImage: false
        )?.pixelBuffer
    }

    /// Renders a frame to a `CVPixelBuffer` and optionally captures a `CGImage` from the same pass.
    public func renderPixelBufferWithOptionalPreview(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480,
        capturePreviewImage: Bool
    ) -> (pixelBuffer: CVPixelBuffer, previewImage: CGImage?)? {
        let fx: RenderPowerFX = lock.withLock {
            fxState.step(
                snapshot: signals.snapshot,
                maxSpeedScale: signals.maxSpeedScale,
                maxPowerWatts: signals.maxPowerWatts,
                nowUptime: signals.nowUptime
            )
            return fxState
        }
        let rc = DashRenderContext(screenProfile: screenProfile, signals: signals, fx: fx)
        return renderPixelBuffer(themeID: themeID, context: rc, capturePreviewImage: capturePreviewImage)
    }

    /// Deterministic rendering entry point using an explicit `DashRenderContext`.
    public func renderPixelBuffer(themeID: String, context rc: DashRenderContext) -> CVPixelBuffer? {
        renderPixelBuffer(themeID: themeID, context: rc, capturePreviewImage: false)?.pixelBuffer
    }

    private func renderPixelBuffer(
        themeID: String,
        context rc: DashRenderContext,
        capturePreviewImage: Bool
    ) -> (pixelBuffer: CVPixelBuffer, previewImage: CGImage?)? {
        let w = max(1, rc.screenProfile.width)
        let h = max(1, rc.screenProfile.height)
        let key = SizeKey(width: w, height: h)

        var buffer: CVPixelBuffer?
        if let activePool = pool(for: key) {
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, activePool, &buffer)
        }
        if buffer == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                w,
                h,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &buffer
            )
        }
        guard let buffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: base,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: DashCanvas.colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        let entry = ThemeRegistry.resolvedEntry(forID: themeID)
        drawTheme(entry, in: ctx, targetWidth: w, targetHeight: h, rc: rc)

        let preview = capturePreviewImage ? ctx.makeImage() : nil
        return (buffer, preview)
    }

    /// Renders directly to a `CGImage` for UI preview or snapshot export using a pooled `CGContext`.
    public func renderCGImage(
        themeID: String,
        signals: RenderSignals,
        screenProfile: DashScreenProfile = .standard848x480
    ) -> CGImage? {
        let fx: RenderPowerFX = lock.withLock {
            fxState.step(
                snapshot: signals.snapshot,
                maxSpeedScale: signals.maxSpeedScale,
                maxPowerWatts: signals.maxPowerWatts,
                nowUptime: signals.nowUptime
            )
            return fxState
        }
        let rc = DashRenderContext(screenProfile: screenProfile, signals: signals, fx: fx)
        return renderCGImage(themeID: themeID, context: rc)
    }

    /// Deterministic `CGImage` rendering using an explicit `DashRenderContext`.
    public func renderCGImage(themeID: String, context rc: DashRenderContext) -> CGImage? {
        let w = max(1, rc.screenProfile.width)
        let h = max(1, rc.screenProfile.height)
        let key = SizeKey(width: w, height: h)

        previewContextLock.lock()
        defer { previewContextLock.unlock() }

        let ctx: CGContext
        if let existing = previewContexts[key] {
            ctx = existing
        } else {
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let created = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: DashCanvas.colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }
            created.translateBy(x: 0, y: CGFloat(h))
            created.scaleBy(x: 1, y: -1)
            created.setAllowsAntialiasing(true)
            created.setShouldAntialias(true)
            if previewContexts.count >= 8 {
                previewContexts.removeAll(keepingCapacity: true)
            }
            previewContexts[key] = created
            ctx = created
        }

        let entry = ThemeRegistry.resolvedEntry(forID: themeID)
        ctx.saveGState()
        drawTheme(entry, in: ctx, targetWidth: w, targetHeight: h, rc: rc)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    public static func encodeJPEG(_ image: CGImage, quality: CGFloat = 0.82) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Private Pipeline

    private func pool(for key: SizeKey) -> CVPixelBufferPool? {
        lock.withLock {
            if let existing = pools[key] {
                return existing
            }
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 4
            ]
            let pbAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: key.width,
                kCVPixelBufferHeightKey as String: key.height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            var created: CVPixelBufferPool?
            if CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, pbAttrs as CFDictionary, &created) == kCVReturnSuccess,
               let created {
                if pools.count >= 8 {
                    pools.removeAll(keepingCapacity: true)
                }
                pools[key] = created
                return created
            }
            return nil
        }
    }

    private func drawTheme(
        _ entry: RegisteredTheme,
        in ctx: CGContext,
        targetWidth: Int,
        targetHeight: Int,
        rc: DashRenderContext
    ) {
        let bgFill = entry.descriptor.isLightAppearance ? DashCanvas.hex(0xF1F5F9) : DashCanvas.hex(0x020408)
        ctx.setFillColor(bgFill)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(targetWidth), height: CGFloat(targetHeight)))

        ctx.saveGState()
        ctx.translateBy(x: rc.scaleMetrics.offsetX, y: rc.scaleMetrics.offsetY)
        ctx.scaleBy(x: rc.scaleMetrics.uniformScale, y: rc.scaleMetrics.uniformScale)

        entry.render(ctx, rc)

        if entry.navOverlayPlacement == .topLeftCompact,
           let nav = rc.snapshot.navigation,
           nav.status == .navigating || nav.status == .rerouting {
            DashCanvas.drawCompactNavigationCard(
                ctx,
                rect: CGRect(x: 16, y: 54, width: 224, height: 102),
                nav: nav,
                lightMode: entry.descriptor.isLightAppearance,
                borderWidth: rc.strokeWidth(1.8),
                dividerWidth: rc.strokeWidth(1.0)
            )
        }

        if let tpms = rc.snapshot.tirePressure, tpms.hasSamples {
            let pillStroke = rc.strokeWidth(1.4)
            let glyphStroke = rc.strokeWidth(2.2)
            switch entry.tpmsOverlayPlacement {
            case .embedded:
                break
            case .adaptiveLeft:
                let isNav = rc.snapshot.navigation.map { $0.status == .navigating || $0.status == .rerouting } ?? false
                let rect = isNav
                    ? CGRect(x: 16, y: 214, width: 226, height: 32)
                    : CGRect(x: 18, y: 94, width: 248, height: 32)
                DashCanvas.drawTirePressurePill(ctx, rect: rect, tpms: tpms, lightMode: entry.descriptor.isLightAppearance, borderWidth: pillStroke, glyphLineWidth: glyphStroke)
            case .belowKeepout:
                DashCanvas.drawTirePressurePill(
                    ctx,
                    rect: CGRect(x: 618, y: 266, width: 214, height: 32),
                    tpms: tpms,
                    lightMode: entry.descriptor.isLightAppearance,
                    borderWidth: pillStroke,
                    glyphLineWidth: glyphStroke
                )
            }
        }

        DashCanvas.drawWeatherAlertBanner(ctx, rc: rc)
        ctx.restoreGState()

        if rc.keepoutDebug {
            DashCanvas.drawKeepoutDebugOverlay(ctx, profile: rc.screenProfile)
        }
    }
}
