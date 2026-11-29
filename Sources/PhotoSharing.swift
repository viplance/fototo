import Foundation

enum PhotoSharing {
    static func providers(for photos: [Editor.ExportItem], options requested: ExportOptions) -> [NSItemProvider] {
        let options: ExportOptions
        if requested.overwriteExisting || !requested.isValid {
            options = ExportOptions(format: requested.overwriteExisting ? nil : requested.format, quality: requested.quality)
        } else {
            options = requested
        }
        let queue = DispatchQueue(label: "Fototo.PhotoSharing", qos: .userInitiated)
        var usedNames: Set<String> = []

        return photos.map { photo in
            let format = options.outputFormat(for: photo.url, hdr: photo.adjustments.hdr)
            let type = format.fileType
            var copy = 1
            var name = options.filename(for: photo.url, format: format, copy: copy)
            while !usedNames.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                copy += 1
                name = options.filename(for: photo.url, format: format, copy: copy)
            }

            let provider = NSItemProvider()
            provider.suggestedName = name
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                let progress = Progress(totalUnitCount: 1)
                queue.async {
                    do {
                        if progress.isCancelled { throw CancellationError() }
                        let data = try Imaging.exportData(photo.aiSource ?? photo.url, adjustments: photo.adjustments,
                                                          type: type, quality: options.quality, geometry: photo.geometry)
                        if progress.isCancelled { throw CancellationError() }
                        progress.completedUnitCount = 1
                        completion(data, nil)
                    } catch {
                        completion(nil, error)
                    }
                }
                return progress
            }
            return provider
        }
    }
}
