// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room CVPixelBuffer unwrap, [UInt8] pixelData swizzle, and CoreImage JPEG encoder.

import CoreImage
import CoreVideo
import ERideDomain
import Foundation
import ImageIO

public final class OpenCastJPEGEncoder: @unchecked Sendable {
    public static let minDimension = 16
    public static let maxDimension = 4096

    private let encodeLock = NSLock()
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false,
    ])

    public init() {}

    /// Unwraps `DisplayFrame.nativeBuffer` (`CVPixelBuffer`) zero-copy or converts `pixelData` (`.bgra32`/`.rgba32`)
    /// with overflow guards and strict `[UInt8](pixelData)` indexing.
    public static func extractPixelBuffer(from frame: DisplayFrame) -> CVPixelBuffer? {
        if let native = frame.nativeBuffer {
            let cfObject = native as CFTypeRef
            if CFGetTypeID(cfObject) == CVPixelBufferGetTypeID() {
                return unsafeBitCast(cfObject, to: CVPixelBuffer.self)
            }
        }

        guard let pixelData = frame.pixelData,
              frame.width > 0,
              frame.height > 0,
              frame.width <= maxDimension,
              frame.height <= maxDimension else {
            return nil
        }

        let (rowByteCount, rowOverflow) = frame.width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow, frame.bytesPerRow >= rowByteCount else {
            return nil
        }
        let (requiredBytes, totalOverflow) = frame.bytesPerRow.multipliedReportingOverflow(by: frame.height)
        guard !totalOverflow, pixelData.count >= requiredBytes else {
            return nil
        }

        let sourceBytes = [UInt8](pixelData)
        guard sourceBytes.count >= requiredBytes else { return nil }

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            frame.width,
            frame.height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let destBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let destPtr = baseAddress.assumingMemoryBound(to: UInt8.self)

        for row in 0..<frame.height {
            let srcRowStart = row * frame.bytesPerRow
            let dstRowPtr = destPtr.advanced(by: row * destBytesPerRow)
            switch frame.pixelFormat {
            case .bgra32:
                sourceBytes.withUnsafeBufferPointer { buf in
                    guard let srcBase = buf.baseAddress else { return }
                    dstRowPtr.update(from: srcBase.advanced(by: srcRowStart), count: min(rowByteCount, destBytesPerRow))
                }
            case .rgba32:
                for col in 0..<frame.width {
                    let s = srcRowStart + col * 4
                    let d = col * 4
                    dstRowPtr[d + 0] = sourceBytes[s + 2]
                    dstRowPtr[d + 1] = sourceBytes[s + 1]
                    dstRowPtr[d + 2] = sourceBytes[s + 0]
                    dstRowPtr[d + 3] = sourceBytes[s + 3]
                }
            }
        }
        return pixelBuffer
    }

    public func encodeJPEG(
        frame: DisplayFrame,
        targetWidth: Int,
        targetHeight: Int,
        quality: Double
    ) -> Data? {
        guard let pixelBuffer = Self.extractPixelBuffer(from: frame) else {
            return nil
        }
        let safeW = max(Self.minDimension, min(Self.maxDimension, targetWidth))
        let safeH = max(Self.minDimension, min(Self.maxDimension, targetHeight))
        let safeQuality = OpenCastDisplayConfig.sanitizeQuality(quality)
        let bounds = CGRect(x: 0, y: 0, width: safeW, height: safeH)

        return encodeLock.withLock {
            let scaled = fittedCanvas(pixelBuffer, in: bounds)
            return ciContext.jpegRepresentation(
                of: scaled,
                colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: [
                    kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: CGFloat(safeQuality)
                ]
            )
        }
    }

    private func fittedCanvas(_ image: CVPixelBuffer, in bounds: CGRect) -> CIImage {
        let source = CIImage(cvPixelBuffer: image)
        guard source.extent.width > 0, source.extent.height > 0 else {
            return CIImage(color: .black).cropped(to: bounds)
        }
        let scale = min(bounds.width / source.extent.width, bounds.height / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (bounds.width - scaled.extent.width) / 2
        let dy = (bounds.height - scaled.extent.height) / 2
        return scaled
            .transformed(by: CGAffineTransform(translationX: dx, y: dy))
            .composited(over: CIImage(color: .black))
            .cropped(to: bounds)
    }
}
