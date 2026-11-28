import CoreImage
import Foundation

struct ImageGeometry: Codable, Equatable, Sendable {
    private struct OutputTooLarge: LocalizedError {
        var errorDescription: String? { L.text(.resizeTooLarge) }
    }

    static let pixelLimit = 20_000
    static let centeredCrop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
    var turns = 0
    var crop: CGRect?
    var width: Int?
    var height: Int?

    var withoutCrop: Self { Self(turns: turns, width: width, height: height) }

    var isValid: Bool {
        (0...3).contains(turns) &&
            [width, height].compactMap { $0 }.allSatisfy { (1...Self.pixelLimit).contains($0) } &&
            (crop.map { $0.width > 0 && $0.height > 0 && $0.minX >= 0 && $0.minY >= 0 &&
                $0.maxX <= 1.000001 && $0.maxY <= 1.000001 } ?? true)
    }

    mutating func rotate(clockwise: Bool) {
        turns = (turns + (clockwise ? 1 : 3)) % 4
        if let crop {
            self.crop = CGRect(x: max(0, clockwise ? 1 - crop.maxY : crop.minY),
                               y: max(0, clockwise ? crop.minX : 1 - crop.maxX),
                               width: crop.height, height: crop.width)
        }
    }

    func resizedPixelSize(_ source: CGSize) -> CGSize {
        let oriented = turns.isMultiple(of: 2) ? source : CGSize(width: source.height, height: source.width)
        return resizeTarget(for: oriented)
    }

    func croppedPixelSize(_ source: CGSize) -> CGSize {
        let resized = resizedPixelSize(source)
        return crop.map { Self.pixelCrop($0, in: resized).size } ?? resized
    }

    mutating func setWidth(_ value: Int?) {
        width = value
        if value != nil { height = nil }
    }

    mutating func setHeight(_ value: Int?) {
        height = value
        if value != nil { width = nil }
    }

    private func resizeTarget(for input: CGSize) -> CGSize {
        // Older sidecars can contain both dimensions. Use width as their reference.
        if let width {
            return CGSize(width: CGFloat(width), height: max(1, (CGFloat(width) * input.height / input.width).rounded()))
        }
        if let height {
            return CGSize(width: max(1, (CGFloat(height) * input.width / input.height).rounded()), height: CGFloat(height))
        }
        return input
    }

    private static func pixelCrop(_ crop: CGRect, in size: CGSize) -> CGRect {
        let width = min(size.width, max(1, (crop.width * size.width).rounded()))
        let height = min(size.height, max(1, (crop.height * size.height).rounded()))
        let x = min(size.width - width, max(0, (crop.minX * size.width).rounded()))
        let y = min(size.height - height, max(0, ((1 - crop.maxY) * size.height).rounded()))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func dragCrop(_ crop: CGRect, by delta: CGSize, x: Int, y: Int, minimum: CGSize) -> CGRect {
        if x == 0 && y == 0 {
            return CGRect(x: min(max(crop.minX + delta.width, 0), max(0, 1 - crop.width)),
                          y: min(max(crop.minY + delta.height, 0), max(0, 1 - crop.height)),
                          width: crop.width, height: crop.height)
        }
        let left = x < 0 ? min(max(crop.minX + delta.width, 0), crop.maxX - minimum.width) : crop.minX
        let right = x > 0 ? max(min(crop.maxX + delta.width, 1), crop.minX + minimum.width) : crop.maxX
        let top = y < 0 ? min(max(crop.minY + delta.height, 0), crop.maxY - minimum.height) : crop.minY
        let bottom = y > 0 ? max(min(crop.maxY + delta.height, 1), crop.minY + minimum.height) : crop.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    func apply(to input: CIImage, previewLimit: Int? = nil) throws -> CIImage {
        if self == .init() { return input }
        let orientation: CGImagePropertyOrientation = [.up, .right, .down, .left][turns]
        var image = input.oriented(orientation)
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if width != nil || height != nil {
            var target = resizeTarget(for: image.extent.size)
            if let previewLimit {
                let scale = min(1, CGFloat(previewLimit) / max(target.width, target.height))
                target = CGSize(width: max(1, (target.width * scale).rounded()),
                                height: max(1, (target.height * scale).rounded()))
            } else {
                guard target.width <= CGFloat(Self.pixelLimit), target.height <= CGFloat(Self.pixelLimit),
                      target.width * target.height <= 100_000_000 else { throw OutputTooLarge() }
            }
            let scale = max(target.width / image.extent.width, target.height / image.extent.height)
            let scaled = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
            let center = CGAffineTransform(translationX: (target.width - scaled.extent.width) / 2,
                                           y: (target.height - scaled.extent.height) / 2)
            image = scaled.transformed(by: center).cropped(to: CGRect(origin: .zero, size: target))
        }

        if let crop {
            let rect = Self.pixelCrop(crop, in: image.extent.size)
            image = image.cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        }
        return image
    }
}
