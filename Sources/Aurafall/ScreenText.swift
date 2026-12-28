import CoreGraphics
import Vision

/// Reads the words in a picture of a window on this Mac, for windows that don't say what is in them.
enum ScreenText {
    struct Words: Equatable {
        var text: String
        /// From 0 to 1, from the top left.
        var frame: CGRect
    }

    /// Letters further apart than this share of their height belong to two buttons next to each other.
    private static let gap = 0.8

    // shortcut: the light reader is ready at once but knows only Latin letters; the accurate one if other languages matter and its 9 s of loading don't.
    static func read(_ image: CGImage, enlarged: CGFloat = 1) -> [Words] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: enlarged == 1 ? image : enlarge(image, enlarged) ?? image).perform([request])
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return (request.results ?? []).flatMap { line -> [Words] in
            guard let best = line.topCandidates(1).first else { return [] }
            var found: [Words] = []
            for word in best.string.split(separator: " ") {
                guard let box = try? best.boundingBox(for: word.startIndex..<word.endIndex)?.boundingBox else { continue }
                let frame = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                if let last = found.last, (frame.minX - last.frame.maxX) * width < frame.height * height * gap {
                    found[found.count - 1] = Words(text: last.text + " " + word, frame: last.frame.union(frame))
                } else {
                    found.append(Words(text: String(word), frame: frame))
                }
            }
            return found
        }
    }

    private static func enlarge(_ image: CGImage, _ times: CGFloat) -> CGImage? {
        let width = Int(CGFloat(image.width) * times), height = Int(CGFloat(image.height) * times)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }
}
