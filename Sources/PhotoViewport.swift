import Foundation

struct PhotoViewport {
    let size: CGSize
    let imageSize: CGSize
    let zoom: Double

    var imageSizeAtZoom: CGSize {
        let fit = min(size.width / imageSize.width, size.height / imageSize.height)
        let scale = fit * zoom
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    var canPan: Bool {
        let image = imageSizeAtZoom
        return image.width - size.width > 0.5 || image.height - size.height > 0.5
    }

    func frame(at origin: CGPoint?) -> CGRect {
        let image = imageSizeAtZoom
        let centered = CGPoint(x: (size.width - image.width) / 2, y: (size.height - image.height) / 2)
        let proposed = origin ?? centered
        func position(_ proposed: CGFloat, _ centered: CGFloat) -> CGFloat {
            centered >= 0 ? centered : min(max(proposed, centered * 2), 0)
        }
        return CGRect(origin: CGPoint(x: position(proposed.x, centered.x), y: position(proposed.y, centered.y)),
                      size: image)
    }

    func zoomedOrigin(from origin: CGPoint?, at anchor: CGPoint, to newZoom: Double) -> CGPoint {
        let previous = frame(at: origin).origin
        let ratio = newZoom / zoom
        let proposed = CGPoint(x: anchor.x - (anchor.x - previous.x) * ratio,
                               y: anchor.y - (anchor.y - previous.y) * ratio)
        return PhotoViewport(size: size, imageSize: imageSize, zoom: newZoom).frame(at: proposed).origin
    }
}
