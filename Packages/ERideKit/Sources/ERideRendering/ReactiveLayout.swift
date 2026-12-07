import CoreGraphics
import ERideDomain
import Foundation

/// Computes aspect-fit uniform scaling, centering offsets, and H.264-safe minimum stroke widths
/// from the 848x480 reference coordinate system to any target `DashScreenProfile`.
public struct DashScaleMetrics: Equatable, Sendable {
    public static let referenceWidth: CGFloat = 848
    public static let referenceHeight: CGFloat = 480
    /// Minimum physical pixel stroke width to survive 4:2:0 H.264 chroma subsampling without dropout.
    public static let minOutputStrokeWidth: CGFloat = 1.4

    public let targetWidth: CGFloat
    public let targetHeight: CGFloat
    public let uniformScale: CGFloat
    public let offsetX: CGFloat
    public let offsetY: CGFloat
    public let minReferenceStrokeWidth: CGFloat

    public init(screenProfile: DashScreenProfile) {
        let tw = CGFloat(max(1, screenProfile.width))
        let th = CGFloat(max(1, screenProfile.height))
        let sx = tw / Self.referenceWidth
        let sy = th / Self.referenceHeight
        let scale = max(0.1, min(sx, sy))

        self.targetWidth = tw
        self.targetHeight = th
        self.uniformScale = scale
        self.offsetX = (tw - Self.referenceWidth * scale) * 0.5
        self.offsetY = (th - Self.referenceHeight * scale) * 0.5
        self.minReferenceStrokeWidth = Self.minOutputStrokeWidth / scale
    }

    /// Clamps a reference-space stroke width so its output pixel width is always >= 1.4 px.
    public func clampedReferenceStroke(_ referenceWidth: CGFloat) -> CGFloat {
        let safe = referenceWidth.isFinite ? max(0, referenceWidth) : minReferenceStrokeWidth
        return max(minReferenceStrokeWidth, safe)
    }

    /// Converts a clamped reference-space stroke width to physical output pixel stroke width.
    public func outputStrokeWidth(forReferenceWidth referenceWidth: CGFloat) -> CGFloat {
        clampedReferenceStroke(referenceWidth) * uniformScale
    }

    /// Maps a point in 848x480 reference space to target pixel coordinates.
    public func mapPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: offsetX + point.x * uniformScale,
            y: offsetY + point.y * uniformScale
        )
    }

    /// Maps a rectangle in 848x480 reference space to target pixel coordinates.
    public func mapRect(_ rect: CGRect) -> CGRect {
        CGRect(
            x: offsetX + rect.origin.x * uniformScale,
            y: offsetY + rect.origin.y * uniformScale,
            width: rect.size.width * uniformScale,
            height: rect.size.height * uniformScale
        )
    }
}

/// Frame rendering context passed to each theme renderer in 848x480 reference coordinates.
public struct DashRenderContext: Sendable {
    public let width: CGFloat = DashScaleMetrics.referenceWidth
    public let height: CGFloat = DashScaleMetrics.referenceHeight
    public let screenProfile: DashScreenProfile
    public let scaleMetrics: DashScaleMetrics
    public let signals: RenderSignals
    public let fx: RenderPowerFX

    /// Reference 848x480 top bar and top-right keepout bounds used by fixed-skeleton themes.
    public static let topBarKeepout = CGRect(x: 0, y: 0, width: 848, height: 46)
    public static let rightCardKeepout = CGRect(x: 616, y: 46, width: 232, height: 214)

    public init(
        screenProfile: DashScreenProfile = .standard848x480,
        signals: RenderSignals,
        fx: RenderPowerFX
    ) {
        self.screenProfile = screenProfile
        self.scaleMetrics = DashScaleMetrics(screenProfile: screenProfile)
        self.signals = signals
        self.fx = fx
    }

    public var snapshot: UnifiedRideSnapshot { signals.snapshot }
    public var maxSpeedScale: Int { max(40, min(999, signals.maxSpeedScale)) }
    public var maxPowerWatts: Double { max(500.0, signals.maxPowerWatts) }
    public var keepoutDebug: Bool { signals.keepoutDebug }
    public var appearanceMode: AppAppearanceMode { signals.appearanceMode }

    public var speedFraction: CGFloat {
        let safeSpeed = fx.displayedSpeed.isFinite ? fx.displayedSpeed : 0
        return CGFloat(max(0, min(1, safeSpeed / Double(maxSpeedScale))))
    }

    public var currentTimeString: String {
        let comp = Calendar.current.dateComponents([.hour, .minute], from: snapshot.timestamp)
        return String(format: "%02d:%02d", comp.hour ?? 0, comp.minute ?? 0)
    }

    /// Returns a reference-space stroke width guaranteed to be >= 1.4 px in output pixel space.
    public func strokeWidth(_ desired: CGFloat) -> CGFloat {
        scaleMetrics.clampedReferenceStroke(desired)
    }
}
