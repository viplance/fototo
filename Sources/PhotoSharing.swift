import AppKit
import UniformTypeIdentifiers

enum PhotoSharing {
    struct Item: Sendable {
        let photo: Editor.ExportItem
        let type: UTType
        let name: String
        let quality: Double

        func render() throws -> Data {
            try Imaging.exportData(photo.aiSource ?? photo.url, adjustments: photo.adjustments,
                                   type: type, quality: quality, geometry: photo.geometry)
        }
    }

    static func items(for photos: [Editor.ExportItem], options requested: ExportOptions) -> [Item] {
        let options: ExportOptions
        if requested.overwriteExisting || !requested.isValid {
            options = ExportOptions(format: requested.overwriteExisting ? nil : requested.format, quality: requested.quality)
        } else {
            options = requested
        }
        var usedNames: Set<String> = []
        return photos.map { photo in
            let format = options.outputFormat(for: photo.url, hdr: photo.adjustments.hdr)
            var copy = 1
            var name = options.filename(for: photo.url, format: format, copy: copy)
            while !usedNames.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                copy += 1
                name = options.filename(for: photo.url, format: format, copy: copy)
            }
            return Item(photo: photo, type: format.fileType, name: name, quality: options.quality)
        }
    }

    static func providers(for photos: [Editor.ExportItem], options: ExportOptions) -> [NSItemProvider] {
        let queue = DispatchQueue(label: "Fototo.PhotoSharing", qos: .userInitiated)
        return items(for: photos, options: options).map { item in
            let provider = NSItemProvider()
            provider.suggestedName = item.name
            provider.registerDataRepresentation(forTypeIdentifier: item.type.identifier, visibility: .all) { completion in
                let progress = Progress(totalUnitCount: 1)
                queue.async {
                    do {
                        if progress.isCancelled { throw CancellationError() }
                        let data = try item.render()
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

@MainActor
final class PhotoClipboard: ObservableObject {
    @Published private(set) var progress: Editor.ExportProgress?
    private var task: Task<Void, Never>?
    private var copyID: UUID?

    func copy(_ photos: [Editor.ExportItem], options: ExportOptions) {
        let items = PhotoSharing.items(for: photos, options: options)
        guard !items.isEmpty, task == nil else { return }
        progress = Editor.ExportProgress(total: items.count)
        let id = UUID()
        copyID = id
        let report: @Sendable (Int) -> Void = { [weak self] completed in
            Task { @MainActor [weak self] in self?.updateProgress(completed, copyID: id) }
        }
        let pasteboard = NSPasteboard.general
        let previousChange = pasteboard.changeCount
        task = Task {
            defer {
                copyID = nil
                progress = nil
                task = nil
            }
            let worker = Task.detached(priority: .userInitiated) { try Self.prepare(items, onProgress: report) }
            do {
                let prepared = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, pasteboard.changeCount == previousChange else {
                    try? FileManager.default.removeItem(at: prepared.directory)
                    return
                }
                try prepared.write(to: pasteboard)
            } catch is CancellationError {
                // Preparation was cancelled before publishing to the pasteboard.
            } catch {
                if !Task.isCancelled { NSApp.presentError(error) }
            }
        }
    }

    func cancel() {
        guard let task, progress?.cancelling == false else { return }
        progress?.cancelling = true
        task.cancel()
    }

    private func updateProgress(_ completed: Int, copyID: UUID) {
        guard self.copyID == copyID, let progress, !progress.cancelling, completed > progress.completed else { return }
        self.progress?.completed = completed
    }

    struct Prepared: Sendable {
        let directory: URL
        let files: [URL]
        let image: Data?
        let imageType: String

        @MainActor
        func write(to pasteboard: NSPasteboard) throws {
            let objects: [NSPasteboardWriting]
            if let image, let url = files.first {
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                item.setData(image, forType: NSPasteboard.PasteboardType(imageType))
                objects = [item]
            } else {
                objects = files.map { $0 as NSURL }
            }
            pasteboard.clearContents()
            guard pasteboard.writeObjects(objects) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    nonisolated static func prepare(_ items: [PhotoSharing.Item], in parent: URL? = nil,
                                    onProgress: @Sendable (Int) -> Void = { _ in }) throws -> Prepared {
        guard let first = items.first else { throw CocoaError(.fileWriteUnknown) }
        let files = FileManager.default
        let staging = parent ?? files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fototo/Clipboard", isDirectory: true)
        let directory = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        do {
            var urls: [URL] = []
            var image: Data?
            for item in items {
                try Task.checkCancellation()
                let data = try item.render()
                try Task.checkCancellation()
                let url = directory.appendingPathComponent(item.name)
                try data.write(to: url, options: .withoutOverwriting)
                urls.append(url)
                if items.count == 1 { image = data }
                onProgress(urls.count)
            }
            try Task.checkCancellation()
            if parent == nil { removeExpiredExports(in: staging) }
            return Prepared(directory: directory, files: urls, image: image, imageType: first.type.identifier)
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    nonisolated private static func removeExpiredExports(in directory: URL) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
        let cutoff = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
        guard let exports = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        for export in exports where UUID(uuidString: export.lastPathComponent) != nil {
            guard let values = try? export.resourceValues(forKeys: keys),
                  values.isDirectory == true, let modified = values.contentModificationDate, modified < cutoff else { continue }
            try? fm.removeItem(at: export)
        }
    }
}
