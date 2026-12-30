import UIKit
import VideoToolbox

/// The Mac sends Annex B HEVC. VideoToolbox wants length-prefixed NAL units and a separate format description.
final class ScreenDecoder {
    private var format: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?
    private let context = CIContext()
    private let invalid = URLError(.cannotDecodeContentData)

    func decode(_ frame: Data) throws -> UIImage {
        let marker = Data([0, 0, 0, 1])
        guard frame.starts(with: marker) else { throw invalid }
        var start = 4, data = Data(), parameters = [Data]()
        while start < frame.count {
            let end = frame.range(of: marker, in: start..<frame.count)?.lowerBound ?? frame.count
            guard end - start >= 2 else { throw invalid }
            let type = (frame[start] >> 1) & 63
            if (32...34).contains(type) {
                parameters.append(Data(frame[start..<end]))
            } else {
                withUnsafeBytes(of: UInt32(end - start).bigEndian) { data.append(contentsOf: $0) }
                data.append(frame[start..<end])
            }
            start = end + 4
        }
        if !parameters.isEmpty {
            guard parameters.count == 3 else { throw invalid }
            let next = try CMVideoFormatDescription(hevcParameterSets: parameters)
            if let decoder { VTDecompressionSessionInvalidate(decoder) }
            let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: next, decoderSpecification: nil,
                imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder)
            guard status == noErr else { throw invalid }
            format = next
        }
        guard let decoder, let format, !data.isEmpty else { throw invalid }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block) == noErr, let block else { throw invalid }
        try data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        let sample = try CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1, sampleTimings: [], sampleSizes: [data.count])
        // Without asynchronous or delayed output flags the callback runs before DecodeFrame returns.
        nonisolated(unsafe) var result: CVImageBuffer?
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { code, _, image, _, _ in
            if code == noErr { result = image }
        }
        guard status == noErr, let result else { throw invalid }
        let image = CIImage(cvPixelBuffer: result)
        guard let rendered = context.createCGImage(image, from: image.extent) else { throw invalid }
        return UIImage(cgImage: rendered)
    }
}
