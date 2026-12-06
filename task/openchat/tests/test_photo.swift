import AppKit
import Vision

@main struct PhotoOCRTest {
    static func sample(text: String?) -> CGImage {
        let size = CGSize(width: 850, height: 180)
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
        // Avoid dependence on the physical screen, the current app, or any personal media.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if let text {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48, weight: .medium),
                                                        .foregroundColor: NSColor.black]
            (text as NSString).draw(at: NSPoint(x: 28, y: 57), withAttributes: attrs)
        } else {
            ctx.setFillColor(NSColor.systemBlue.cgColor); ctx.fillEllipse(in: CGRect(x: 140, y: 35, width: 120, height: 85))
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }
    static func main() throws {
        let text = try RoomPhotoOCR.recognize(sample(text: "서울 공항   FLIGHT 2026"))
        let folded = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "").uppercased()
        guard folded.contains("서울공항"), folded.contains("FLIGHT2026") else { throw CocoaError(.validationMissingMandatoryProperty) }
        let empty = try RoomPhotoOCR.recognize(sample(text: nil))
        guard empty.isEmpty else { throw CocoaError(.validationMultipleErrors) }
        let supported = Set(try VNClassifyImageRequest().supportedIdentifiers())
        guard Set(RoomPhotoHints.names.keys).isSubset(of: supported) else { throw CocoaError(.featureUnsupported) }
        let hints = RoomPhotoHints.select([("airport", 0.92), ("train_real", 0.92), ("ticket", 0.91),
                                          ("airplane", 0.99), ("aircraft", 0.98), ("map", 0.84),
                                          ("person", 1), ("unknown-classifier-label", 1)])
        guard hints == ["항공기", "공항", "열차"],
              RoomPhotoHints.select([("map", 0.85), ("map", 0.849), ("warship", 0.99)]) == ["지도"],
              RoomPhotoHints.select([("suitcase", 0.6), ("person", 1)]).isEmpty else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let shapeHints = try RoomPhotoHints.classify(sample(text: nil))
        guard shapeHints.isEmpty else { throw CocoaError(.validationMultipleErrors) }
        print("photo_test_passed_ko_en_empty_ocr_and_classification_filter")
    }
}
