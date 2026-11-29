import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct Adjustments: Codable, Equatable, Sendable {
    var hdr = false
    var brightness = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var warmth = 0.0
    var tint = 0.0

    func apply(to input: CIImage) -> CIImage {
        var image = input
        if hdr {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 0.72, "inputShadowAmount": 0.23
            ]).applyingFilter("CIVibrance", parameters: [kCIInputAmountKey: 0.8])
        }
        if warmth != 0 || tint != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + warmth * 2500, y: tint * 100),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)
            ])
        }
        return image.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: brightness * 0.35,
            kCIInputContrastKey: 1 + contrast * 0.65,
            kCIInputSaturationKey: 1 + saturation
        ])
    }
}

enum ExportFormat: String, CaseIterable, Sendable {
    case jpeg = "jpg"
    case png
    case heic

    var fileType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        }
    }

    static func automatic(for source: URL, hdr: Bool) -> Self {
        if hdr { return .heic }
        let pngExtensions = ["png", "tif", "tiff", "webp", "gif", "heic", "heif", "bmp"]
        return pngExtensions.contains(source.pathExtension.lowercased()) ? .png : .jpeg
    }
}

struct ExportOptions: Sendable {
    var overwriteExisting = false
    var prefix = ""
    var suffix = ""
    var format: ExportFormat?
    var quality = 0.95

    var isValid: Bool {
        if overwriteExisting { return true }
        let forbidden = CharacterSet(charactersIn: "/:\0")
        return prefix.rangeOfCharacter(from: forbidden) == nil &&
            suffix.rangeOfCharacter(from: forbidden) == nil
    }

    func outputFormat(for source: URL, hdr: Bool) -> ExportFormat {
        format ?? .automatic(for: source, hdr: hdr)
    }

    func filename(for source: URL, format: ExportFormat, copy: Int) -> String {
        let stem = prefix + source.deletingPathExtension().lastPathComponent + suffix
        let index = copy == 1 ? "" : " \(copy)"
        return "\(stem)\(index).\(format.rawValue)"
    }
}

@MainActor
final class PhotoPreviewCache {
    private final class Entry {
        let revision: Int
        let adjustments: Adjustments
        let geometry: ImageGeometry
        let image: CGImage

        init(revision: Int, adjustments: Adjustments, geometry: ImageGeometry, image: CGImage) {
            self.revision = revision
            self.adjustments = adjustments
            self.geometry = geometry
            self.image = image
        }
    }

    private let entries = NSCache<NSURL, Entry>()

    init() { entries.totalCostLimit = 20 * 1024 * 1024 }

    func image(for url: URL, revision: Int, adjustments: Adjustments, geometry: ImageGeometry) -> CGImage? {
        guard let entry = entries.object(forKey: url as NSURL),
              entry.revision == revision, entry.adjustments == adjustments, entry.geometry == geometry else { return nil }
        return entry.image
    }

    func save(_ image: CGImage, for url: URL, revision: Int, adjustments: Adjustments, geometry: ImageGeometry) {
        entries.setObject(Entry(revision: revision, adjustments: adjustments, geometry: geometry, image: image),
                          forKey: url as NSURL, cost: image.bytesPerRow * image.height)
    }

    func removeAll() { entries.removeAllObjects() }
}

enum Imaging {
    static let context = CIContext()
    private static let writableTypes = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

    private struct UnsupportedOverwrite: LocalizedError {
        var errorDescription: String? { L.text(.overwriteUnsupported) }
    }
    static let supported: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "bmp", "gif",
        "dng", "arw", "cr2", "cr3", "nef", "orf", "raf", "rw2"
    ]

    static func photos(in folder: URL) throws -> [URL] {
        try photoCatalog(in: folder, includeAI: false).photos
    }

    static func photoCatalog(in folder: URL, includeAI: Bool = true) throws -> (photos: [URL], aiSources: Set<URL>) {
        let entries = try FileManager.default.contentsOfDirectory(at: folder,
                                                                  includingPropertiesForKeys: [.isRegularFileKey],
                                                                  options: .skipsHiddenFiles)
        let photos = entries.filter {
            supported.contains($0.pathExtension.lowercased()) &&
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard includeAI else { return (photos, []) }

        let sidecars = Set(entries.lazy.filter { $0.pathExtension == "ai" }.map(\.lastPathComponent))
        let aiSources = photos.filter { photo in
            let candidate = photo.appendingPathExtension("ai")
            return sidecars.contains(candidate.lastPathComponent) && isAIImage(candidate)
        }
        return (photos, Set(aiSources))
    }

    static func preview(_ url: URL, size: Int, adjustments: Adjustments = .init()) -> CGImage? {
        guard let original = thumbnail(url, size: size) else { return nil }
        return adjustedPreview(original, adjustments: adjustments)
    }

    static func isAIImage(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as String? else { return false }
        return [UTType.png.identifier, UTType.jpeg.identifier, UTType.webP.identifier].contains(type)
    }

    private static func photoSource(_ url: URL) -> CGImageSource? {
        if url.pathExtension == "ai" {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return CGImageSourceCreateWithData(data as CFData, nil)
        }
        return CGImageSourceCreateWithURL(url as CFURL, nil)
    }

    static func pixelSize(_ url: URL) -> CGSize? {
        guard let source = photoSource(url),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    static func thumbnail(_ url: URL, size: Int) -> CGImage? {
        guard let source = photoSource(url) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary)
    }

    static func adjustedPreview(_ thumbnail: CGImage, adjustments: Adjustments,
                                geometry: ImageGeometry = .init(), limit: Int? = nil) -> CGImage? {
        if adjustments == .init() && geometry == .init() { return thumbnail }
        guard let image = try? geometry.apply(to: adjustments.apply(to: CIImage(cgImage: thumbnail)), previewLimit: limit)
        else { return nil }
        return context.createCGImage(image, from: image.extent)
    }

    static func pathKey(_ url: URL) -> String {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let directory = resolved.deletingLastPathComponent()
        let volume = try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        if volume?.volumeSupportsCaseSensitiveNames == true { return resolved.path }
        return resolved.path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    private static func liftingHDRHighlights(_ image: CIImage) -> CIImage {
        // Use the cube of the brightest channel to confine the gain to highlights.
        let cubic = CIVector(x: 0, y: 0, z: 0, w: 1)
        let mask = image.applyingFilter("CIMaximumComponent")
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
            ])
            .applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": cubic, "inputGreenCoefficients": cubic, "inputBlueCoefficients": cubic
            ])
        let brighter = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(1.35)])
        return brighter.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask
        ]).cropped(to: image.extent)
    }

    private static func hdrHEIC(source: URL, sdr: CIImage, adjustments: Adjustments,
                                quality: Double, colorSpace: CGColorSpace, geometry: ImageGeometry) throws -> Data {
        let expanded = CIImage(contentsOf: source, options: [.applyOrientationProperty: true, .expandToHDR: true])
        let compression = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let lifted = liftingHDRHighlights(sdr)

        if #available(macOS 15, *) {
            let hdr: CIImage
            if let expanded, expanded.contentHeadroom > 1 {
                hdr = try geometry.apply(to: adjustments.apply(to: expanded))
            } else if #available(macOS 26, *) {
                hdr = lifted.settingContentHeadroom(1.35)
            } else {
                guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
                      let rendered = context.createCGImage(lifted, from: lifted.extent, format: .RGBAh,
                                                           colorSpace: linear, deferred: true),
                      let tagged = CGImageCreateCopyWithContentHeadroom(1.35, rendered)
                else { throw CocoaError(.fileWriteUnknown) }
                hdr = CIImage(cgImage: tagged).transformed(
                    by: CGAffineTransform(translationX: sdr.extent.minX, y: sdr.extent.minY)
                )
            }

            // The primary image matches the SDR edit. The auxiliary map carries the HDR highlights.
            guard let data = context.heifRepresentation(of: sdr, format: .RGBA8, colorSpace: colorSpace,
                                                        options: [compression: quality, .hdrImage: hdr])
            else { throw CocoaError(.fileWriteUnknown) }
            return data
        }

        // macOS 14 supports single-layer HDR output, including the PQ transfer function.
        guard let pq = CGColorSpace(name: CGColorSpace.itur_2100_PQ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let hdr = try expanded.map { liftingHDRHighlights(try geometry.apply(to: adjustments.apply(to: $0))) } ?? lifted
        return try context.heif10Representation(of: hdr, colorSpace: pq, options: [compression: quality])
    }

    static func exportData(_ source: URL, adjustments: Adjustments, type: UTType, quality: Double,
                           geometry: ImageGeometry = .init()) throws -> Data {
        try Task.checkCancellation()
        let hdrOutput = adjustments.hdr && type == .heic
        let inputOptions: [CIImageOption: Any] = [.applyOrientationProperty: true, .toneMapHDRtoSDR: true]
        let decoded = source.pathExtension == "ai"
            ? CIImage(data: try Data(contentsOf: source), options: inputOptions)
            : CIImage(contentsOf: source, options: inputOptions)
        guard let input = decoded else { throw CocoaError(.fileReadCorruptFile) }

        let adjusted = try geometry.apply(to: adjustments.apply(to: input))
        let quality = min(max(quality, 0), 1)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let data: Data
        if hdrOutput {
            data = try hdrHEIC(source: source, sdr: adjusted, adjustments: adjustments,
                               quality: quality, colorSpace: colorSpace, geometry: geometry)
        } else {
            guard let rendered = context.createCGImage(adjusted, from: adjusted.extent,
                                                       format: .RGBA8, colorSpace: colorSpace)
            else { throw CocoaError(.fileReadCorruptFile) }
            let buffer = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            let supportsQuality = type == .jpeg || type == .heic || type == .webP
            let compression: [CFString: Any] = supportsQuality ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
            CGImageDestinationAddImage(writer, rendered, compression as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
            data = buffer as Data
        }

        return data
    }

    @discardableResult
    static func export(_ source: URL, to folder: URL, adjustments: Adjustments,
                       options: ExportOptions = .init(), geometry: ImageGeometry = .init(), sourcePaths: Set<String> = [],
                       writtenPaths: Set<String> = [], imageSource: URL? = nil) throws -> URL {
        try Task.checkCancellation()
        guard options.isValid else { throw CocoaError(.fileWriteInvalidFileName) }
        let output = options.outputFormat(for: source, hdr: adjustments.hdr)
        let type: UTType
        if options.overwriteExisting {
            guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
                  let identifier = CGImageSourceGetType(imageSource) as String?,
                  writableTypes.contains(identifier),
                  let originalType = UTType(identifier),
                  CGImageSourceGetCount(imageSource) == 1 else { throw UnsupportedOverwrite() }
            type = originalType
        } else {
            type = output.fileType
        }
        let data = try exportData(imageSource ?? source, adjustments: adjustments, type: type, quality: options.quality, geometry: geometry)

        if options.overwriteExisting {
            let destination = folder.appendingPathComponent(source.lastPathComponent)
            let target = pathKey(destination)
            // A replacement must keep its exact name and cannot replace a different input or output.
            guard !writtenPaths.contains(target), !sourcePaths.contains(target) || target == pathKey(source)
            else { throw CocoaError(.fileWriteFileExists) }
            try Task.checkCancellation()
            try data.write(to: destination, options: .atomic)
            return destination
        }

        for number in 1...10000 {
            let filename = options.filename(for: source, format: output, copy: number)
            let destination = folder.appendingPathComponent(filename)
            do {
                try Task.checkCancellation()
                try data.write(to: destination, options: .withoutOverwriting)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
