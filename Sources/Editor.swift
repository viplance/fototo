import AppKit
import SwiftUI

@MainActor
final class Editor: ObservableObject {
    let filmstripPreviews = PhotoPreviewCache()
    @Published var folder: URL?
    @Published var photos: [URL] = []
    @Published var selected: Set<URL> = [] {
        didSet {
            if selected != oldValue { zoom = 1 }
        }
    }
    @Published var zoom = 1.0
    nonisolated static let zoomRange = 1.0...8.0
    @Published private var photoEdits: [String: PhotoEdits] = [:]
    @Published private var photoRevisions: [URL: Int] = [:]
    @Published private var aiSources: Set<URL> = []
    @Published var roots: [URL] = []
    @Published var progress: ExportProgress?
    @Published var result: BatchResult?
    @Published var loading = false
    @Published private(set) var movingToTrash = false
    var canMoveToTrash: Bool {
        !selected.isEmpty && progress == nil && !movingToTrash && !aiRunning
    }
    @Published var aiProcessingPhoto: URL?
    var aiRunning: Bool { aiProcessingPhoto != nil }
    @Published var folderError: String?
    private var anchor: URL?
    private var folderGrants: [URL: FolderGrant] = [:]
    private var loadTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?

    private struct FolderStorage {
        var document = FolderEdits()
        var readError: String?
        var writeError: String?
        var hasUnsavedEdits = false
    }

    @Published private var folderStorage: [String: FolderStorage] = [:]
    private var autosaveTask: Task<Void, Never>?

    var folderEditsError: String? {
        guard let folder, let storage = folderStorage[folder.path] else { return nil }
        return storage.readError ?? storage.writeError
    }

    struct ExportItem: Sendable {
        let url: URL
        var aiSource: URL? = nil
        let adjustments: Adjustments
        var geometry = ImageGeometry()
    }

    struct ExportProgress {
        let total: Int
        var completed = 0
        var cancelling = false
    }

    struct BatchResult {
        var cancelled = false
        var saved = 0
        var errors: [String] = []
    }

    func openFolder() {
        guard progress == nil, !movingToTrash, !aiRunning else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = folder
        panel.prompt = L.text(.open)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if folderGrants[url] == nil {
            folderGrants[url] = FolderGrant(url: url)
            roots.append(url)
        }
        load(url)
    }

    func load(_ url: URL) {
        guard progress == nil, !movingToTrash, !aiRunning else { return }
        flushFolderEdits()
        loadTask?.cancel()
        let readEdits = folderStorage[url.path] == nil || folderStorage[url.path]?.readError != nil
        folder = url
        photos = []
        aiSources = []
        photoRevisions = [:]
        filmstripPreviews.removeAll()
        clear()
        folderError = nil
        loading = true
        loadTask = Task {
            let (result, sidecar) = await Task.detached(priority: .userInitiated) {
                let files = Result { try Imaging.photoCatalog(in: url) }
                let sidecar = readEdits ? Result { try FolderEdits.read(in: url) } : nil
                return (files, sidecar)
            }.value
            guard !Task.isCancelled else { return }
            loading = false
            switch result {
            case .success(let catalog):
                if let sidecar { restoreFolderEdits(sidecar, for: url, photos: catalog.photos) }
                aiSources = catalog.aiSources
                photos = catalog.photos
                if let first = catalog.photos.first { select(first, modifiers: []) }
            case .failure(let error):
                folderError = error.localizedDescription
            }
        }
    }

    private func restoreFolderEdits(_ result: Result<FolderEdits, Error>, for directory: URL, photos: [URL]) {
        switch result {
        case .success(let document):
            var restored = photoEdits
            for photo in photos where restored[photo.path] == nil {
                if let edits = document.photos[photo.lastPathComponent] { restored[photo.path] = edits }
            }
            if restored != photoEdits { photoEdits = restored }
            folderStorage[directory.path] = FolderStorage(document: document)
        case .failure(let error):
            folderStorage[directory.path] = FolderStorage(readError: "\(L.text(.readEditsError)) \(error.localizedDescription)")
        }
    }

    private func recordFolderEdits(for changed: Set<URL>) {
        guard !changed.isEmpty, let folder, var storage = folderStorage[folder.path], storage.readError == nil else { return }
        for photo in changed {
            storage.document.photos[photo.lastPathComponent] = photoEdits[photo.path]
        }
        storage.hasUnsavedEdits = true
        folderStorage[folder.path] = storage

        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.flushFolderEdits()
        }
    }

    func flushFolderEdits() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard let folder, var storage = folderStorage[folder.path], storage.hasUnsavedEdits else { return }
        do {
            try storage.document.write(in: folder)
            storage.hasUnsavedEdits = false
            storage.writeError = nil
        } catch {
            storage.writeError = "\(L.text(.saveEditsError)) \(error.localizedDescription)"
        }
        folderStorage[folder.path] = storage
    }

    func select(_ url: URL, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard progress == nil else { return }
        if modifiers.contains(.shift), let anchor,
           let start = photos.firstIndex(of: anchor), let end = photos.firstIndex(of: url) {
            let range = photos[min(start, end)...max(start, end)]
            if modifiers.contains(.command) { selected.formUnion(range) } else { selected = Set(range) }
        } else if modifiers.contains(.command) {
            if selected.remove(url) == nil { selected.insert(url) }
            anchor = url
        } else {
            selected = [url]
            anchor = url
        }
    }

    func all() {
        guard progress == nil else { return }
        selected = Set(photos)
        if anchor == nil { anchor = photos.first }
    }

    func clear() {
        guard progress == nil else { return }
        selected = []
        anchor = nil
    }

    func step(_ offset: Int) {
        guard progress == nil else { return }
        guard !photos.isEmpty else { return }
        let index = anchor.flatMap { photos.firstIndex(of: $0) } ?? (offset > 0 ? -1 : photos.count)
        select(photos[max(0, min(photos.count - 1, index + offset))])
    }

    nonisolated static func clampedZoom(_ value: Double) -> Double {
        min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
    }

    func adjustments(for url: URL) -> Adjustments {
        photoEdits[url.path]?.effective ?? .init()
    }

    func selectionValue(_ parameter: AdjustmentParameter) -> Double? {
        guard let first = selected.first else { return 0 }
        if selected.count == 1 { return adjustments(for: first)[keyPath: parameter.keyPath] }

        let value: Double = photoEdits[first.path]?.group[keyPath: parameter.keyPath] ?? 0
        return selected.allSatisfy { (photoEdits[$0.path]?.group[keyPath: parameter.keyPath] ?? 0) == value } ? value : nil
    }

    func setSelectionValue(_ value: Double, for parameter: AdjustmentParameter) {
        let value = PhotoEdits.clamp(value)
        guard selectionValue(parameter) != value else { return }
        let singlePhoto = selected.count == 1
        editSelection { edits in
            if singlePhoto {
                let offset = value - edits.group[keyPath: parameter.keyPath]
                edits.offsets[parameter.rawValue] = offset == 0 ? nil : offset
            } else {
                edits.group[keyPath: parameter.keyPath] = value
            }
        }
    }

    var selectionHDR: NSControl.StateValue {
        guard let first = selected.first else { return .off }
        let enabled = photoEdits[first.path]?.effectiveHDR ?? false
        guard selected.allSatisfy({ (photoEdits[$0.path]?.effectiveHDR ?? false) == enabled }) else { return .mixed }
        return enabled ? .on : .off
    }

    func setSelectionHDR(_ enabled: Bool) {
        let singlePhoto = selected.count == 1
        editSelection { edits in
            if singlePhoto {
                edits.hdrOverride = enabled == edits.group.hdr ? nil : enabled
            } else {
                edits.group.hdr = enabled
                edits.hdrOverride = nil
            }
        }
    }

    var canResetSelectionEdits: Bool {
        selected.contains { url in
            guard let edits = photoEdits[url.path] else { return false }
            return edits.group != .init() || !edits.offsets.isEmpty || edits.hdrOverride != nil
        }
    }

    func resetSelectionEdits() {
        editSelection { edits in edits = PhotoEdits(geometry: edits.geometry) }
    }

    var canResetGeometry: Bool {
        selected.contains { photoEdits[$0.path]?.geometry != nil }
    }

    func resetGeometry() {
        editSelection { $0.geometry = nil }
    }

    private func editSelection(_ update: (inout PhotoEdits) -> Void) {
        guard progress == nil else { return }
        var updated = photoEdits
        var changed: Set<URL> = []
        for url in selected {
            let previous = updated[url.path] ?? .init()
            var edits = previous
            update(&edits)
            if edits != previous {
                updated[url.path] = edits == .init() ? nil : edits
                changed.insert(url)
            }
        }
        if !changed.isEmpty {
            photoEdits = updated
            recordFolderEdits(for: changed)
        }
    }

    private func forgetEdits(for photos: Set<URL>) {
        guard !photos.isEmpty else { return }
        var updated = photoEdits
        for photo in photos { updated[photo.path] = nil }
        if updated != photoEdits { photoEdits = updated }
        recordFolderEdits(for: photos)
        flushFolderEdits()
    }

    func geometry(for url: URL) -> ImageGeometry {
        photoEdits[url.path]?.geometry ?? .init()
    }

    func editGeometry(_ update: (inout ImageGeometry) -> Void) {
        editSelection { edits in
            var geometry = edits.geometry ?? .init()
            update(&geometry)
            if geometry.isValid { edits.geometry = geometry == .init() ? nil : geometry }
        }
    }

    func imageSource(for original: URL) -> URL {
        aiSources.contains(original) ? original.appendingPathExtension("ai") : original
    }

    func photoRevision(for original: URL) -> Int {
        photoRevisions[original, default: 0]
    }

    func setAIImage(for original: URL, available: Bool) {
        if available {
            if !aiSources.contains(original) { aiSources.insert(original) }
        } else {
            aiSources.remove(original)
        }
        photoRevisions[original, default: 0] += 1
    }

    func exportSelection() -> [ExportItem] {
        photos.compactMap { url in
            guard selected.contains(url) else { return nil }
            let source = imageSource(for: url)
            return ExportItem(url: url, aiSource: source == url ? nil : source, adjustments: adjustments(for: url), geometry: geometry(for: url))
        }
    }

    func moveSelectionToTrash() {
        guard canMoveToTrash else { return }
        let batch = photos.filter { selected.contains($0) }
        guard !batch.isEmpty else { return }

        movingToTrash = true
        Task {
            let (trashed, errors) = await Task.detached(priority: .userInitiated) {
                var trashed: Set<URL> = []
                var errors: [String] = []
                for url in batch {
                    do {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        trashed.insert(url)
                    } catch {
                        errors.append("\(url.lastPathComponent) — \(error.localizedDescription)")
                    }
                }
                return (trashed, errors)
            }.value

            photos.removeAll { trashed.contains($0) }
            selected.subtract(trashed)
            aiSources.subtract(trashed)
            for url in trashed { photoRevisions[url] = nil }
            forgetEdits(for: trashed)
            if let anchor, trashed.contains(anchor) { self.anchor = photos.first(where: selected.contains) }
            movingToTrash = false

            if !errors.isEmpty {
                let failure = NSAlert()
                failure.alertStyle = .warning
                failure.messageText = L.text(.trashError)
                failure.informativeText = errors.prefix(5).joined(separator: "\n")
                if errors.count > 5 {
                    failure.informativeText += "\n… " + String(format: L.text(.failed), errors.count)
                }
                failure.runModal()
            }
        }
    }

    func process(options: ExportOptions) {
        guard !selected.isEmpty, progress == nil, !movingToTrash, !aiRunning, options.isValid else { return }
        let batch = exportSelection()
        guard !batch.isEmpty else { return }
        if options.overwriteExisting {
            guard let folder else { return }
            let confirmation = NSAlert()
            confirmation.alertStyle = .warning
            confirmation.messageText = L.text(.overwriteQuestion)
            confirmation.informativeText = L.text(.overwriteMessage)
            let cancel = confirmation.addButton(withTitle: L.text(.cancel))
            cancel.keyEquivalent = "\u{1b}"
            confirmation.addButton(withTitle: L.text(.overwriteFiles)).hasDestructiveAction = true
            guard confirmation.runModal() == .alertSecondButtonReturn else { return }
            startExport(batch, to: folder, options: options)
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = L.text(.output)
        panel.prompt = L.text(.process)
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        startExport(batch, to: destination, options: options)
    }

    func cancelExport() {
        guard let exportTask, progress?.cancelling == false else { return }
        progress?.cancelling = true
        exportTask.cancel()
    }

    func startExport(_ batch: [ExportItem], to destination: URL, options: ExportOptions) {
        guard progress == nil, !batch.isEmpty, !movingToTrash, !aiRunning else { return }
        let destinationGrant = FolderGrant(url: destination)
        result = nil
        progress = ExportProgress(total: batch.count)
        exportTask = Task {
            defer { withExtendedLifetime(destinationGrant) {} }
            let sources = options.overwriteExisting
                ? await Task.detached { Set(batch.map { Imaging.pathKey($0.url) }) }.value
                : []
            var written: Set<String> = []
            var replacedSources: Set<URL> = []
            var summary = BatchResult()

            export: for (index, item) in batch.enumerated() {
                if Task.isCancelled { break }
                let worker = Task.detached(priority: .userInitiated) { [written] in
                    Result {
                        let output = try Imaging.export(item.url, to: destination, adjustments: item.adjustments,
                                                        options: options, geometry: item.geometry, sourcePaths: sources, writtenPaths: written,
                                                        imageSource: item.aiSource)
                        let path = Imaging.pathKey(output)
                        return (path, options.overwriteExisting && path == Imaging.pathKey(item.url))
                    }
                }
                let outcome = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                switch outcome {
                case .success(let (output, replacedSource)):
                    written.insert(output)
                    if replacedSource { replacedSources.insert(item.url) }
                    summary.saved += 1
                case .failure(let error) where error is CancellationError:
                    break export
                case .failure(let error):
                    summary.errors.append("\(item.url.lastPathComponent) — \(error.localizedDescription)")
                }
                progress?.completed = index + 1
            }
            summary.cancelled = Task.isCancelled && (progress?.completed ?? 0) < batch.count
            // An in-place export has already applied these edits to the new source pixels.
            forgetEdits(for: replacedSources)
            if let current = folder, Imaging.pathKey(current) == Imaging.pathKey(destination) {
                let catalog = await Task.detached { try? Imaging.photoCatalog(in: current) }.value
                if folder == current, !loading, let catalog {
                    aiSources = catalog.aiSources
                    photos = catalog.photos
                    selected.formIntersection(catalog.photos)
                    for url in replacedSources { photoRevisions[url, default: 0] += 1 }
                }
            }
            result = summary
            progress = nil
            exportTask = nil
        }
    }
}

// Keep the security scope alive for descendant previews and background file operations.
private final class FolderGrant {
    private let url: URL
    private let hasScope: Bool

    init(url: URL) {
        self.url = url
        hasScope = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if hasScope { url.stopAccessingSecurityScopedResource() }
    }
}
