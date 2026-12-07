// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from xmz28/CarWithin & xmz28/ninebot_pro (GPL-3.0-or-later).
import AVFoundation
import Foundation
import VideoToolbox

public struct H264EncodedFrame: Sendable {
    public let data: Data
    public let isKeyframe: Bool
    public let presentationTime: CMTime

    public init(data: Data, isKeyframe: Bool, presentationTime: CMTime) {
        self.data = data
        self.isKeyframe = isKeyframe
        self.presentationTime = presentationTime
    }
}

private final class H264CallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: (@Sendable (Result<H264EncodedFrame, Error>) -> Void)?

    var handler: (@Sendable (Result<H264EncodedFrame, Error>) -> Void)? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    func emit(_ result: Result<H264EncodedFrame, Error>) {
        let cb = lock.withLock { _handler }
        cb?(result)
    }
}

private let h264CompressionCallback: VTCompressionOutputCallback = { reference, _, status, infoFlags, sampleBuffer in
    guard let reference else { return }
    let box = Unmanaged<H264CallbackBox>.fromOpaque(reference).takeUnretainedValue()
    guard status == noErr else {
        box.emit(.failure(H264EncoderError.compression(status)))
        return
    }
    if infoFlags.contains(.frameDropped) || sampleBuffer == nil {
        box.emit(.failure(H264EncoderError.frameDropped))
        return
    }
    guard let sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else {
        box.emit(.failure(H264EncoderError.missingSampleBuffer))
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
            throw H264EncoderError.missingBlockBuffer
        }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        var avcc = Data(count: length)
        let copyStatus = avcc.withUnsafeMutableBytes { bytes in
            guard let destination = bytes.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: length,
                destination: destination
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { throw H264EncoderError.blockCopy(copyStatus) }
        var annexB = try H264AnnexB.convertFromAVCC(avcc)

        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var parameterSets = Data()
            var parameterSetCount = 0
            var nalHeaderLength: Int32 = 0
            for index in 0..<2 {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let parameterStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: &parameterSetCount,
                    nalUnitHeaderLengthOut: &nalHeaderLength
                )
                if parameterStatus == noErr, let pointer, size > 0 {
                    parameterSets.append(contentsOf: [0, 0, 0, 1])
                    parameterSets.append(pointer, count: size)
                }
            }
            if !H264AnnexB.containsNAL(type: 7, in: annexB) || !H264AnnexB.containsNAL(type: 8, in: annexB) {
                annexB = parameterSets + annexB
            }
        }

        guard !isKeyframe || (
            H264AnnexB.containsNAL(type: 7, in: annexB) &&
            H264AnnexB.containsNAL(type: 8, in: annexB)
        ) else {
            throw H264EncoderError.missingParameterSets
        }
        box.emit(.success(H264EncodedFrame(
            data: annexB,
            isKeyframe: isKeyframe,
            presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        )))
    } catch {
        box.emit(.failure(error))
    }
}

public final class NinebotH264Encoder: @unchecked Sendable {
    private var session: VTCompressionSession?
    private let callbackBox = H264CallbackBox()
    private let fps: Int

    public init(
        width: Int,
        height: Int,
        fps: Int,
        bitrate: Int,
        profileLevel: CFString = kVTProfileLevel_H264_Baseline_AutoLevel,
        output: @escaping @Sendable (Result<H264EncodedFrame, Error>) -> Void
    ) throws {
        self.fps = max(1, fps)
        callbackBox.handler = output

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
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
            outputCallback: h264CompressionCallback,
            refcon: Unmanaged.passUnretained(callbackBox).toOpaque(),
            compressionSessionOut: &created
        )
        guard status == noErr, let created else { throw H264EncoderError.create(status) }
        session = created
        do {
            try configure(created, bitrate: bitrate, profileLevel: profileLevel)
        } catch {
            VTCompressionSessionInvalidate(created)
            session = nil
            throw error
        }
    }

    private func configure(_ created: VTCompressionSession, bitrate: Int, profileLevel: CFString) throws {
        try set(kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        try set(kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        try set(kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)
        try set(kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        try set(kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        try set(kVTCompressionPropertyKey_MaxKeyFrameInterval, value: max(fps, 15) as CFNumber)
        try set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1 as CFNumber)
        let byteLimit = max(1, bitrate * 3 / 2 / 8)
        try set(kVTCompressionPropertyKey_DataRateLimits, value: [byteLimit, 1] as CFArray)
        try? set(kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        try? set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        let prepareStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepareStatus == noErr else { throw H264EncoderError.prepare(prepareStatus) }
    }

    deinit { invalidate() }

    public func encode(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime, forceKeyframe: Bool) throws {
        guard let session else { throw H264EncoderError.invalidated }
        var flags = VTEncodeInfoFlags()
        let properties: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: properties,
            sourceFrameRefcon: nil,
            infoFlagsOut: &flags
        )
        guard status == noErr else { throw H264EncoderError.encode(status) }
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
        guard let session else { throw H264EncoderError.invalidated }
        let status = VTSessionSetProperty(session, key: key, value: value)
        guard status == noErr else { throw H264EncoderError.property(key as String, status) }
    }
}

public enum H264EncoderError: LocalizedError, Sendable {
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

    public var errorDescription: String? {
        switch self {
        case .frameDropped: return "编码器丢弃了一帧"
        case .create(let code): return "无法创建 H.264 编码器（\(code)）"
        case .property(let key, let code): return "编码器不接受参数 \(key)（\(code)）"
        case .prepare(let code): return "H.264 编码器准备失败（\(code)）"
        case .encode(let code): return "提交 H.264 帧失败（\(code)）"
        case .compression(let code): return "H.264 压缩失败（\(code)）"
        case .blockCopy(let code): return "读取 H.264 输出失败（\(code)）"
        case .missingSampleBuffer: return "编码器没有返回有效帧"
        case .missingBlockBuffer: return "编码器输出缺少数据块"
        case .missingParameterSets: return "H.264 关键帧缺少 SPS/PPS"
        case .invalidated: return "H.264 编码器已停止"
        }
    }
}
