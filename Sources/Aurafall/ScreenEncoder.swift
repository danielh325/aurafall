import VideoToolbox

/// Turns pictures into HEVC, each one described by what changed since the last.
final class ScreenEncoder: @unchecked Sendable {
    /// Rough keeps a picture that is all new small: words are only just readable, but it is there at once. Sharp costs what it costs.
    enum Look { case rough, normal, sharp }
    struct Frame { let data: Data, isWhole: Bool }
    private let session: VTCompressionSession
    private var time = CMTime.zero
    private var isFirst = true

    init(width: Int, height: Int) throws {
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard let made else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        session = made
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000)   // nothing gets lost on the way, so one whole picture is enough
        VTCompressionSessionPrepareToEncodeFrames(session)
    }
    deinit { VTCompressionSessionInvalidate(session) }

    private func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }

    /// What a picture may cost: `bits` a second at `fps` pictures a second.
    func aim(bits: Double, fps: Double, _ look: Look) {
        set(kVTCompressionPropertyKey_MinAllowedFrameQP, 1)   // never above the highest, not even for a moment
        set(kVTCompressionPropertyKey_MaxAllowedFrameQP, look == .sharp ? 38 : 51)
        if look == .rough { set(kVTCompressionPropertyKey_MinAllowedFrameQP, 48) }
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        set(kVTCompressionPropertyKey_AverageBitRate, Int(bits))
        self.fps = fps
    }
    private var fps = 10.0

    /// Nil if the encoder left this one out.
    func encode(_ pixels: CVPixelBuffer) async throws -> Frame? {
        time = time + CMTime(seconds: 1 / fps, preferredTimescale: 90_000)   // even steps, whatever the clock says, so that every picture gets the same budget
        let options = isFirst ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        isFirst = false
        return try await withCheckedThrowingContinuation { done in
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: time, duration: .invalid, frameProperties: options, infoFlagsOut: nil) { status, _, buffer in
                if status != noErr { done.resume(throwing: NSError(domain: NSOSStatusErrorDomain, code: Int(status))) } else { done.resume(returning: buffer.flatMap(Self.frame)) }
            }
            if status != noErr { done.resume(throwing: NSError(domain: NSOSStatusErrorDomain, code: Int(status))) }
        }
    }

    /// Android wants start codes where Apple writes lengths, and the settings in front of a whole picture.
    private static func frame(_ buffer: CMSampleBuffer) -> Frame? {
        guard let block = buffer.dataBuffer, let format = buffer.formatDescription else { return nil }
        let about = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[CFString: Any]])?.first
        let isWhole = about?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        let start = Data([0, 0, 0, 1])
        var out = Data()
        if isWhole {
            var count = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for i in 0..<count {
                var bytes: UnsafePointer<UInt8>?, size = 0
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &bytes, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if let bytes { out += start + Data(bytes: bytes, count: size) }
            }
        }
        guard let raw = try? block.dataBytes() else { return nil }
        var at = 0
        while at + 4 <= raw.count {
            let size = raw[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard at + 4 + size <= raw.count else { return nil }
            out += start + raw[(at + 4)..<(at + 4 + size)]
            at += 4 + size
        }
        return Frame(data: out, isWhole: isWhole)
    }
}
