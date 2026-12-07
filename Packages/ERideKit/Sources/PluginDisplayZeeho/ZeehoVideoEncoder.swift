// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room VideoToolbox H.264 Annex-B (Baseline, zero B-frames, AUD + SPS/PPS on IDR)
// and CoreImage/ImageIO JPEG fallback encoder for Zeeho PXC pull-driven projection.

import CoreImage
import CoreMedia
import CoreVideo
import ERideDomain
import Foundation
import ImageIO
import VideoToolbox

public struct ZeehoEncodedVideoFrame: Sendable {
    public let data: Data
    public let codec: ZeehoPXCMediaCodec
    public let isKeyframe: Bool

    public init(data: Data, codec: ZeehoPXCMediaCodec, isKeyframe: Bool) {
        self.data = data
        self.codec = codec
        self.isKeyframe = isKeyframe
    }
}

public enum ZeehoVideoEncoderError: LocalizedError, Sendable {
    case create(OSStatus)
    case property(String, OSStatus)
    case prepare(OSStatus)
    case encode(OSStatus)
    case compression(OSStatus)
    case blockCopy(OSStatus)
    case missingSampleBuffer
    case missingBlockBuffer
    case missingParameterSets
    case frameDropped
    case invalidated
    case incompleteAVCCLength
    case invalidAVCCPayload
    case pixelBufferCreationFailed

    public var errorDescription: String? {
        switch self {
        case .create(let code): return "无法创建 H.264 编码器 (\(code))"
        case .property(let key, let code): return "H.264 编码参数无效 \(key) (\(code))"
        case .prepare(let code): return "H.264 编码器准备失败 (\(code))"
        case .encode(let code): return "提交 H.264 帧失败 (\(code))"
        case .compression(let code): return "H.264 压缩失败 (\(code))"
        case .blockCopy(let code): return "读取 H.264 输出失败 (\(code))"
        case .missingSampleBuffer: return "编码器未返回样本缓冲区"
        case .missingBlockBuffer: return "编码器输出缺少数据块"
        case .missingParameterSets: return "H.264 关键帧缺少 SPS/PPS"
        case .frameDropped: return "编码器丢弃一帧"
        case .invalidated: return "H.264 编码器已释放"
        case .incompleteAVCCLength: return "AVCC 长度前缀不完整"
        case .invalidAVCCPayload: return "AVCC NAL 负载长度无效"
        case .pixelBufferCreationFailed: return "创建像素缓冲区失败"
        }
    }
}

/// Pure `[UInt8]` AVCC -> H.264 Annex-B converter with Access Unit Delimiter (NAL 9, `00 00 00 01 09 F0`).
public enum ZeehoH264AnnexB {
    public static let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
    public static let audNAL: [UInt8] = [0x00, 0x00, 0x00, 0x01, 0x09, 0xF0]

    public static func convertFromAVCC(_ data: Data, prependAUD: Bool = true) throws -> Data {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return Data() }

        var nals: [[UInt8]] = []
        var offset = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 4 else {
                throw ZeehoVideoEncoderError.incompleteAVCCLength
            }
            let size = (UInt32(bytes[offset]) << 24) |
                (UInt32(bytes[offset + 1]) << 16) |
                (UInt32(bytes[offset + 2]) << 8) |
                UInt32(bytes[offset + 3])
            offset += 4
            guard size > 0, Int(size) <= bytes.count - offset else {
                throw ZeehoVideoEncoderError.invalidAVCCPayload
            }
            let slice = Array(bytes[offset..<(offset + Int(size))])
            nals.append(slice)
            offset += Int(size)
        }

        var out = [UInt8]()
        out.reserveCapacity(bytes.count + 16)
        let firstNALType = nals.first.flatMap { $0.first.map { $0 & 0x1F } }
        if prependAUD && firstNALType != 9 {
            out.append(contentsOf: audNAL)
        }
        for nal in nals {
            out.append(contentsOf: startCode)
            out.append(contentsOf: nal)
        }
        return Data(out)
    }

    public static func assembleAccessUnit(
        avcc: Data,
        parameterSets: [UInt8],
        isKeyframe: Bool
    ) throws -> Data {
        let rawAnnexB = [UInt8](try convertFromAVCC(avcc, prependAUD: false))
        var out = [UInt8]()
        out.reserveCapacity(audNAL.count + parameterSets.count + rawAnnexB.count)

        let hasAUD = startsWithNAL(type: 9, in: rawAnnexB)
        if !hasAUD {
            out.append(contentsOf: audNAL)
        }

        if isKeyframe && !parameterSets.isEmpty {
            let hasSPS = containsNAL(type: 7, inBytes: rawAnnexB)
            let hasPPS = containsNAL(type: 8, inBytes: rawAnnexB)
            if !hasSPS || !hasPPS {
                if hasAUD {
                    // Preserve existing AUD at the front, insert SPS/PPS right after AUD.
                    let audEnd = findSecondStartCode(in: rawAnnexB) ?? rawAnnexB.count
                    out.append(contentsOf: rawAnnexB[0..<audEnd])
                    out.append(contentsOf: parameterSets)
                    if audEnd < rawAnnexB.count {
                        out.append(contentsOf: rawAnnexB[audEnd..<rawAnnexB.count])
                    }
                    return Data(out)
                } else {
                    out.append(contentsOf: parameterSets)
                }
            }
        }

        out.append(contentsOf: rawAnnexB)
        return Data(out)
    }

    public static func containsNAL(type: UInt8, in data: Data) -> Bool {
        containsNAL(type: type, inBytes: [UInt8](data))
    }

    public static func containsNAL(type: UInt8, inBytes bytes: [UInt8]) -> Bool {
        guard bytes.count >= 4 else { return false }
        for index in 0..<(bytes.count - 3) {
            let scLen = startCodeLength(in: bytes, at: index)
            if scLen > 0, index + scLen < bytes.count, (bytes[index + scLen] & 0x1F) == type {
                return true
            }
        }
        return false
    }

    private static func startsWithNAL(type: UInt8, in bytes: [UInt8]) -> Bool {
        let scLen = startCodeLength(in: bytes, at: 0)
        guard scLen > 0, scLen < bytes.count else { return false }
        return (bytes[scLen] & 0x1F) == type
    }

    private static func findSecondStartCode(in bytes: [UInt8]) -> Int? {
        let firstLen = startCodeLength(in: bytes, at: 0)
        guard firstLen > 0, firstLen + 3 < bytes.count else { return nil }
        for idx in (firstLen + 1)..<(bytes.count - 2) {
            if startCodeLength(in: bytes, at: idx) > 0 {
                return idx
            }
        }
        return nil
    }

    private static func startCodeLength(in bytes: [UInt8], at index: Int) -> Int {
        guard index + 2 < bytes.count, bytes[index] == 0, bytes[index + 1] == 0 else { return 0 }
        if bytes[index + 2] == 1 { return 3 }
        if index + 3 < bytes.count, bytes[index + 2] == 0, bytes[index + 3] == 1 { return 4 }
        return 0
    }
}

private final class ZeehoH264CallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: (@Sendable (Result<ZeehoEncodedVideoFrame, Error>) -> Void)?

    var handler: (@Sendable (Result<ZeehoEncodedVideoFrame, Error>) -> Void)? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    func emit(_ result: Result<ZeehoEncodedVideoFrame, Error>) {
        let cb = lock.withLock { _handler }
        cb?(result)
    }
}

private let zeehoH264CompressionCallback: VTCompressionOutputCallback = { reference, _, status, infoFlags, sampleBuffer in
    guard let reference else { return }
    let box = Unmanaged<ZeehoH264CallbackBox>.fromOpaque(reference).takeUnretainedValue()
    guard status == noErr else {
        box.emit(.failure(ZeehoVideoEncoderError.compression(status)))
        return
    }
    if infoFlags.contains(.frameDropped) || sampleBuffer == nil {
        box.emit(.failure(ZeehoVideoEncoderError.frameDropped))
        return
    }
    guard let sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else {
        box.emit(.failure(ZeehoVideoEncoderError.missingSampleBuffer))
        return
    }

    do {
        var notSync = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]],
           let first = attachments.first {
            notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        }
        let isKeyframe = !notSync

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw ZeehoVideoEncoderError.missingBlockBuffer
        }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        var avccBytes = [UInt8](repeating: 0, count: length)
        let copyStatus = avccBytes.withUnsafeMutableBytes { rawBuf -> OSStatus in
            guard let destination = rawBuf.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: destination)
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            throw ZeehoVideoEncoderError.blockCopy(copyStatus)
        }

        var parameterSets: [UInt8] = []
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var parameterSetCount = 0
            var nalHeaderLength: Int32 = 0
            for index in 0..<2 {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let paramStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: &parameterSetCount,
                    nalUnitHeaderLengthOut: &nalHeaderLength
                )
                if paramStatus == noErr, let pointer, size > 0 {
                    parameterSets.append(contentsOf: ZeehoH264AnnexB.startCode)
                    let buffer = UnsafeBufferPointer(start: pointer, count: size)
                    parameterSets.append(contentsOf: buffer)
                }
            }
        }

        let annexB = try ZeehoH264AnnexB.assembleAccessUnit(
            avcc: Data(avccBytes),
            parameterSets: parameterSets,
            isKeyframe: isKeyframe
        )
        if isKeyframe {
            let annexBytes = [UInt8](annexB)
            guard ZeehoH264AnnexB.containsNAL(type: 7, inBytes: annexBytes),
                  ZeehoH264AnnexB.containsNAL(type: 8, inBytes: annexBytes) else {
                throw ZeehoVideoEncoderError.missingParameterSets
            }
        }

        box.emit(.success(ZeehoEncodedVideoFrame(data: annexB, codec: .h264AnnexB, isKeyframe: isKeyframe)))
    } catch {
        box.emit(.failure(error))
    }
}

public final class ZeehoH264Encoder: @unchecked Sendable {
    private var session: VTCompressionSession?
    private let callbackBox = ZeehoH264CallbackBox()
    public let width: Int
    public let height: Int
    public let fps: Int
    public let bitrate: Int

    public init(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        output: @escaping @Sendable (Result<ZeehoEncodedVideoFrame, Error>) -> Void
    ) throws {
        self.width = width
        self.height = height
        self.fps = max(1, min(60, fps))
        self.bitrate = max(ZeehoDisplayConfig.minBitrateBps, min(ZeehoDisplayConfig.maxBitrateBps, bitrate))
        callbackBox.handler = output

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: zeehoH264CompressionCallback,
            refcon: Unmanaged.passUnretained(callbackBox).toOpaque(),
            compressionSessionOut: &created
        )
        guard status == noErr, let created else {
            throw ZeehoVideoEncoderError.create(status)
        }
        self.session = created
        do {
            try configure(created)
        } catch {
            VTCompressionSessionInvalidate(created)
            self.session = nil
            throw error
        }
    }

    deinit { invalidate() }

    private func configure(_ created: VTCompressionSession) throws {
        try set(kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        try set(kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        try set(kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        try set(kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        try set(kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        try set(kVTCompressionPropertyKey_MaxKeyFrameInterval, value: max(1, min(fps, 2)) as CFNumber)
        try set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1 as CFNumber)
        let byteLimit = max(1, bitrate * 3 / 2 / 8)
        try set(kVTCompressionPropertyKey_DataRateLimits, value: [byteLimit, 1] as CFArray)
        try? set(kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        try? set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        let prepStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepStatus == noErr else {
            throw ZeehoVideoEncoderError.prepare(prepStatus)
        }
    }

    public func encode(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime, forceKeyframe: Bool) throws {
        guard let session else { throw ZeehoVideoEncoderError.invalidated }
        var flags = VTEncodeInfoFlags()
        let props: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: props,
            sourceFrameRefcon: nil,
            infoFlagsOut: &flags
        )
        guard status == noErr else { throw ZeehoVideoEncoderError.encode(status) }
    }

    public func complete() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    public func invalidate() {
        guard let session else { return }
        VTCompressionSessionInvalidate(session)
        self.session = nil
        callbackBox.handler = nil
    }

    private func set(_ key: CFString, value: CFTypeRef) throws {
        guard let session else { throw ZeehoVideoEncoderError.invalidated }
        let status = VTSessionSetProperty(session, key: key, value: value)
        guard status == noErr else {
            throw ZeehoVideoEncoderError.property(key as String, status)
        }
    }
}

/// Manages `DisplayFrame` -> `CVPixelBuffer` extraction, scaling, H.264 Annex-B encoding, and JPEG fallback.
public final class ZeehoVideoEncoder: @unchecked Sendable {
    private let encodeLock = NSLock()
    private let resultLock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
    private var h264Encoder: ZeehoH264Encoder?
    private var latestH264Result: Result<ZeehoEncodedVideoFrame, Error>?
    private var h264DisabledUntilUptime: TimeInterval = -Double.infinity

    public init() {}

    deinit {
        invalidate()
    }

    public func invalidate() {
        encodeLock.withLock {
            let encoderToInvalidate = resultLock.withLock { () -> ZeehoH264Encoder? in
                let existing = h264Encoder
                h264Encoder = nil
                latestH264Result = nil
                return existing
            }
            encoderToInvalidate?.invalidate()
        }
    }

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
              frame.width <= ZeehoPXCProtocol.maxDimension,
              frame.height <= ZeehoPXCProtocol.maxDimension else {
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
                    dstRowPtr[d + 0] = sourceBytes[s + 2] // B
                    dstRowPtr[d + 1] = sourceBytes[s + 1] // G
                    dstRowPtr[d + 2] = sourceBytes[s + 0] // R
                    dstRowPtr[d + 3] = sourceBytes[s + 3] // A
                }
            }
        }
        return pixelBuffer
    }

    public func encode(
        frame: DisplayFrame,
        targetWidth: Int,
        targetHeight: Int,
        fps: Int,
        bitrateBps: Int,
        preferJPEG: Bool,
        forceKeyframe: Bool,
        nowUptime: TimeInterval
    ) -> ZeehoEncodedVideoFrame? {
        guard let pixelBuffer = Self.extractPixelBuffer(from: frame) else {
            return nil
        }
        let safeW = max(ZeehoPXCProtocol.minDimension, min(ZeehoPXCProtocol.maxDimension, targetWidth))
        let safeH = max(ZeehoPXCProtocol.minDimension, min(ZeehoPXCProtocol.maxDimension, targetHeight))
        let evenW = safeW & ~1
        let evenH = safeH & ~1

        return encodeLock.withLock {
            if !preferJPEG, nowUptime >= resultLock.withLock({ h264DisabledUntilUptime }) {
                if let h264 = encodeH264Unlocked(
                    pixelBuffer: pixelBuffer,
                    width: evenW,
                    height: evenH,
                    fps: fps,
                    bitrateBps: bitrateBps,
                    forceKeyframe: forceKeyframe,
                    nowUptime: nowUptime
                ) {
                    return h264
                }
            }

            guard let jpegData = encodeJPEGUnlocked(pixelBuffer: pixelBuffer, width: evenW, height: evenH, quality: 0.78) else {
                return nil
            }
            return ZeehoEncodedVideoFrame(data: jpegData, codec: .jpeg, isKeyframe: true)
        }
    }

    public func encodeJPEG(pixelBuffer: CVPixelBuffer, width: Int, height: Int, quality: CGFloat = 0.78) -> Data? {
        encodeLock.withLock {
            encodeJPEGUnlocked(pixelBuffer: pixelBuffer, width: width, height: height, quality: quality)
        }
    }

    private func encodeJPEGUnlocked(pixelBuffer: CVPixelBuffer, width: Int, height: Int, quality: CGFloat) -> Data? {
        let bounds = CGRect(x: 0, y: 0, width: max(2, width), height: max(2, height))
        let scaled = fittedCanvas(pixelBuffer, in: bounds)
        return ciContext.jpegRepresentation(
            of: scaled,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
        )
    }

    private func encodeH264Unlocked(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        forceKeyframe: Bool,
        nowUptime: TimeInterval
    ) -> ZeehoEncodedVideoFrame? {
        let clampedFPS = max(1, min(60, fps))
        let clampedBitrate = max(ZeehoDisplayConfig.minBitrateBps, min(ZeehoDisplayConfig.maxBitrateBps, bitrateBps))
        do {
            let previousToInvalidate: ZeehoH264Encoder? = resultLock.withLock {
                if let existing = h264Encoder,
                   existing.width == width,
                   existing.height == height,
                   existing.fps == clampedFPS,
                   existing.bitrate == clampedBitrate {
                    return nil
                }
                let stale = h264Encoder
                h264Encoder = nil
                latestH264Result = nil
                return stale
            }
            previousToInvalidate?.invalidate()

            let encoder: ZeehoH264Encoder
            if let current = resultLock.withLock({ h264Encoder }) {
                encoder = current
            } else {
                let created = try ZeehoH264Encoder(
                    width: width,
                    height: height,
                    fps: clampedFPS,
                    bitrate: clampedBitrate
                ) { [weak self] result in
                    self?.resultLock.withLock { self?.latestH264Result = result }
                }
                resultLock.withLock { h264Encoder = created }
                encoder = created
            }

            let prepared = try scaleIfNeeded(pixelBuffer, width: width, height: height)
            let ptsSeconds = nowUptime.isFinite && nowUptime >= 0 ? nowUptime : ProcessInfo.processInfo.systemUptime
            resultLock.withLock { latestH264Result = nil }
            try encoder.encode(
                prepared,
                presentationTime: CMTime(seconds: ptsSeconds, preferredTimescale: 1_000_000),
                forceKeyframe: forceKeyframe
            )
            encoder.complete()
            let result = resultLock.withLock { () -> Result<ZeehoEncodedVideoFrame, Error>? in
                defer { latestH264Result = nil }
                return latestH264Result
            }
            return try result?.get()
        } catch {
            let failed = resultLock.withLock { () -> ZeehoH264Encoder? in
                let stale = h264Encoder
                h264Encoder = nil
                latestH264Result = nil
                h264DisabledUntilUptime = nowUptime + 1.0
                return stale
            }
            failed?.invalidate()
            return nil
        }
    }

    private func scaleIfNeeded(_ image: CVPixelBuffer, width: Int, height: Int) throws -> CVPixelBuffer {
        if CVPixelBufferGetWidth(image) == width && CVPixelBufferGetHeight(image) == height {
            return image
        }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw ZeehoVideoEncoderError.pixelBufferCreationFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        ciContext.render(fittedCanvas(image, in: bounds), to: buffer, bounds: bounds, colorSpace: CGColorSpaceCreateDeviceRGB())
        return buffer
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
