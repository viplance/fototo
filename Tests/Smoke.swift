import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

@main
struct Smoke {
    @MainActor
    static func main() async throws {
        checkSelection()
        checkViewport()
        checkHDRColor()
        let nanoBanana = "gemini-nano-banana-2.1"
        let flash = "gemini-3.1-flash-image-preview"
        precondition(AIProvider.geminiImageModel(named: "models/" + nanoBanana, methods: ["generateContent"]) == nanoBanana)
        precondition(AIProvider.geminiImageModel(named: "models/" + nanoBanana, methods: []) == nil)
        precondition(AIProvider.gemini.recommended(from: [flash, nanoBanana]) == nanoBanana)
        precondition(AIProvider.gemini.recommended(from: [flash]) == flash)
        for strings in L.translations.values {
            precondition(strings.count == L.allCases.count)
            for key in [L.done, .failed, .of, .processing] {
                let index = L.allCases.firstIndex(of: key)!
                precondition(strings[index].components(separatedBy: "%d").count ==
                             L.translations["en"]![index].components(separatedBy: "%d").count)
            }
        }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }

        let url = folder.appendingPathComponent("Test.png")
        let extent = CGRect(x: 0, y: 0, width: 96, height: 64)
        let input = CIImage(color: CIColor(red: 0.25, green: 0.50, blue: 0.75)).cropped(to: extent)
        try Imaging.context.writePNGRepresentation(of: input, to: url, format: .RGBA8,
                                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let original = try Data(contentsOf: url)
        let settings = Adjustments(brightness: 0.3, contrast: 0.2, saturation: -0.2, warmth: 0.2, tint: -0.1)
        let preview = Imaging.preview(url, size: 48, adjustments: settings)
        precondition(preview?.width == 48 && preview?.height == 32)
        try Imaging.export(url, to: folder, adjustments: settings)
        let stem = "Test"
        let output = folder.appendingPathComponent(stem + " 2.png")
        let exported = try Data(contentsOf: output)
        precondition(exported != original)

        try Imaging.export(url, to: folder, adjustments: .init())
        let duplicate = folder.appendingPathComponent(stem + " 3.png")
        precondition(fm.fileExists(atPath: duplicate.path))
        let retained = try Data(contentsOf: output)
        precondition(retained == exported)

        try Imaging.export(url, to: folder, adjustments: .init(hdr: true))
        let hdrURL = folder.appendingPathComponent(stem + ".heic")
        let hdr = CGImageSourceCreateWithURL(hdrURL as CFURL, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(hdr, 0, nil) as? [CFString: Any]
        precondition(properties?[kCGImagePropertyPixelWidth] as? Int == 96)
        precondition(properties?[kCGImagePropertyPixelHeight] as? Int == 64)
        if #available(macOS 15, *) {
            let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(hdr, 0, kCGImageAuxiliaryDataTypeISOGainMap)
            precondition(gainMap != nil, "The HEIC must include an adaptive HDR gain map")
        } else {
            precondition(properties?[kCGImagePropertyDepth] as? Int == 10)
        }
        let explicit = folder.appendingPathComponent("explicit", isDirectory: true)
        try fm.createDirectory(at: explicit, withIntermediateDirectories: false)
        for format in ExportFormat.allCases {
            let settings = Adjustments(hdr: format == .jpeg)
            try Imaging.export(url, to: explicit, adjustments: settings, options: ExportOptions(format: format))
            let exported = explicit.appendingPathComponent(stem + "." + format.rawValue)
            let image = CGImageSourceCreateWithURL(exported as CFURL, nil)!
            precondition(CGImageSourceGetType(image) as String? == format.fileType.identifier)
            let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
            precondition(properties?[kCGImagePropertyPixelWidth] as? Int == 96)
            precondition(properties?[kCGImagePropertyDepth] as? Int == 8)
        }

        try checkExportOptions(source: url, folder: explicit)
        try checkGeometry(source: url, folder: explicit)
        try await checkAIVersion(in: folder)
        try checkPhotoAdjustments(source: url, folder: explicit)
        try checkHDRDisplay(folder: explicit)
        try await checkExportCancellation(source: url, folder: explicit)
        try await checkFolderEdits(source: url, temporary: explicit)
        try await checkSharing(source: url)
        let source = try Data(contentsOf: url)
        precondition(source == original)
        print("Selection, localization, preview, JPG, PNG, SDR HEIC, adaptive HDR, HDR color, per-photo adjustments, naming, compression, overwrite, collision handling, export cancellation, portable folder edits, and native share representations, anchored zoom, crop, rotation, and resize passed.")
    }

    @MainActor
    static func checkAIVersion(in folder: URL) async throws {
        let directory = folder.appendingPathComponent("ai-test", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let original = directory.appendingPathComponent("photo.png")
        let variant = original.appendingPathExtension("ai")
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        func write(_ url: URL, width: Int) throws {
            let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: width, height: 12))
            try Imaging.context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: colorSpace)
        }

        try write(original, width: 20)
        try write(variant, width: 40)
        let editor = Editor()
        editor.load(directory)
        while editor.loading { try await Task.sleep(for: .milliseconds(10)) }
        precondition(editor.photos.map(\.lastPathComponent) == ["photo.png"])
        let selected = editor.photos[0]
        let item = editor.exportSelection()[0]
        precondition(item.aiSource?.lastPathComponent == "photo.png.ai")
        precondition(Imaging.thumbnail(variant, size: 100)?.width == 40)

        let output = try Imaging.export(item.url, to: directory, adjustments: .init(),
                                        geometry: .init(width: 30), imageSource: item.aiSource)
        precondition(output.lastPathComponent == "photo 2.png")
        precondition(Imaging.pixelSize(output) == CGSize(width: 30, height: 9))

        editor.aiProcessingPhoto = selected
        let other = directory.appendingPathComponent("other.png")
        editor.select(other, modifiers: [])
        precondition(editor.selected == [other])
        editor.select(selected, modifiers: [])
        try write(variant, width: 32)
        let revision = editor.photoRevision(for: selected)
        editor.setAIImage(for: selected, available: true)
        precondition(editor.photoRevision(for: selected) == revision + 1)
        precondition(editor.photoRevision(for: other) == 0)
        precondition(Imaging.pixelSize(editor.imageSource(for: selected))?.width == 32)
        try FileManager.default.removeItem(at: variant)
        editor.setAIImage(for: selected, available: false)
        editor.aiProcessingPhoto = nil
        precondition(editor.exportSelection()[0].aiSource == nil)
        precondition(Imaging.pixelSize(original)?.width == 20)
    }

    static func checkExportOptions(source: URL, folder: URL) throws {
        let options = ExportOptions(prefix: "Web-", suffix: "-Small", format: .jpeg, quality: 0.25)
        let named = try Imaging.export(source, to: folder, adjustments: .init(), options: options)
        precondition(named.lastPathComponent == "Web-Test-Small.jpg")
        let fm = FileManager.default
        let jpeg = folder.appendingPathComponent("Original.JPEG")
        try fm.copyItem(at: named, to: jpeg)
        let lowQuality = try Data(contentsOf: jpeg)

        let overwrite = ExportOptions(overwriteExisting: true, prefix: "../", suffix: "-Ignored",
                                      format: .png, quality: 1.0)
        precondition(overwrite.isValid)
        let replaced = try Imaging.export(jpeg, to: folder, adjustments: .init(), options: overwrite)
        precondition(replaced == jpeg && replaced.lastPathComponent == "Original.JPEG")
        let highQuality = try Data(contentsOf: replaced)
        precondition(highQuality != lowQuality)
        let replacedImage = CGImageSourceCreateWithURL(replaced as CFURL, nil)!
        precondition(CGImageSourceGetType(replacedImage) as String? == UTType.jpeg.identifier)

        let png = folder.appendingPathComponent(source.lastPathComponent)
        let original = try Data(contentsOf: png)
        let inPlace = try Imaging.export(png, to: folder, adjustments: .init(hdr: true, brightness: 0.2),
                                         options: overwrite, sourcePaths: [Imaging.pathKey(png)])
        let inPlaceData = try Data(contentsOf: inPlace)
        precondition(inPlace == png && original != inPlaceData)
        let inPlaceImage = CGImageSourceCreateWithURL(inPlace as CFURL, nil)!
        precondition(CGImageSourceGetType(inPlaceImage) as String? == UTType.png.identifier)

        do {
            try Imaging.export(jpeg, to: folder, adjustments: .init(), options: overwrite,
                               writtenPaths: [Imaging.pathKey(jpeg)])
            preconditionFailure("Overwrite must not rename or replace a previous batch output")
        } catch let error as CocoaError {
            precondition(error.code == .fileWriteFileExists)
        }

        do {
            try Imaging.export(source, to: folder, adjustments: .init(), options: ExportOptions(prefix: "../"))
            preconditionFailure("Path separators should be rejected")
        } catch let error as CocoaError {
            precondition(error.code == .fileWriteInvalidFileName)
        }
    }

    @MainActor
    static func checkPhotoAdjustments(source: URL, folder: URL) throws {
        let inputs = folder.appendingPathComponent("inputs", isDirectory: true)
        let output = folder.appendingPathComponent("edited", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: inputs, withIntermediateDirectories: false)
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        let photos = ["First.png", "Second.png", "Outside.png"].map(inputs.appendingPathComponent)
        for photo in photos { try fm.copyItem(at: source, to: photo) }

        let editor = Editor()
        editor.photos = photos
        let first = photos[0]
        let second = photos[1]
        let outside = photos[2]

        editor.select(first, modifiers: [])
        editor.setSelectionValue(-0.01, for: .brightness)
        editor.select(second, modifiers: .command)
        editor.setSelectionValue(0.05, for: .brightness)
        editor.setSelectionHDR(true)
        precondition(editor.selectionValue(.brightness) == 0.05 && editor.selectionHDR == .on)
        precondition(editor.adjustments(for: outside) == .init())

        editor.select(first, modifiers: [])
        precondition(abs(editor.selectionValue(.brightness)! - 0.04) < 0.0001)
        editor.setSelectionHDR(false)
        precondition(editor.selectionHDR == .off && editor.adjustments(for: second).hdr)
        editor.select(second, modifiers: .command)
        precondition(editor.selectionHDR == .mixed)

        let batch = editor.exportSelection()
        precondition(batch.map(\.url) == [first, second])
        editor.setSelectionValue(0.15, for: .brightness)
        precondition(abs(editor.adjustments(for: first).brightness - 0.14) < 0.0001)
        precondition(editor.selectionHDR == .mixed)
        precondition(abs(batch[0].adjustments.brightness - 0.04) < 0.0001)
        precondition(batch[1].adjustments.brightness == 0.05)
        for item in batch {
            let exported = try Imaging.export(item.url, to: output, adjustments: item.adjustments)
            precondition(exported.pathExtension == (item.url == first ? "png" : "heic"))
        }

        editor.select(first, modifiers: [])
        editor.setSelectionValue(0.20, for: .brightness)
        editor.select(second, modifiers: .command)
        editor.setSelectionValue(0.10, for: .brightness)
        precondition(abs(editor.adjustments(for: first).brightness - 0.15) < 0.0001)
        editor.select(outside, modifiers: .command)
        precondition(editor.selectionValue(.brightness) == nil)
        editor.setSelectionValue(0, for: .brightness)
        precondition(editor.selectionValue(.brightness) == 0)
        editor.setSelectionValue(0.10, for: .brightness)

        editor.select(second, modifiers: [])
        precondition(editor.canResetSelectionEdits, "Reset must be available for inherited edits")
        editor.resetSelectionEdits()
        precondition(editor.adjustments(for: second) == .init() && !editor.canResetSelectionEdits)
        precondition(abs(editor.adjustments(for: first).brightness - 0.15) < 0.0001)
        precondition(editor.adjustments(for: outside).brightness == 0.10)

        editor.select(first, modifiers: [])
        precondition(editor.canResetSelectionEdits)
        editor.resetSelectionEdits()
        precondition(editor.adjustments(for: first) == .init() && !editor.canResetSelectionEdits)

        editor.setSelectionValue(-0.01, for: .brightness)
        editor.select(second, modifiers: .command)
        precondition(editor.canResetSelectionEdits, "One individual edit should enable Reset for a group")
        editor.resetSelectionEdits()
        precondition(editor.adjustments(for: first) == .init() && !editor.canResetSelectionEdits)
        precondition(editor.adjustments(for: outside).brightness == 0.10)

        editor.select(outside, modifiers: .command)
        precondition(editor.canResetSelectionEdits)
        editor.resetSelectionEdits()
        precondition(editor.adjustments(for: outside) == .init() && !editor.canResetSelectionEdits)
    }

    static func checkHDRDisplay(folder: URL) throws {
        guard #available(macOS 15, *) else { return }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let extent = CGRect(x: 0, y: 0, width: 96, height: 64)
        let base = CIImage(color: CIColor(red: 0.36, green: 0.52, blue: 0.72, colorSpace: srgb)!).cropped(to: extent)
        let highlights = CIImage(color: CIColor(red: 0.98, green: 0.98, blue: 0.98, colorSpace: srgb)!)
            .cropped(to: CGRect(x: 48, y: 0, width: 48, height: 64))
        let source = folder.appendingPathComponent("HDR sample.png")
        try Imaging.context.writePNGRepresentation(of: highlights.composited(over: base), to: source, format: .RGBA8,
                                                   colorSpace: srgb)

        let adjustments = Adjustments(hdr: true)
        let jpg = try Imaging.export(source, to: folder, adjustments: adjustments, options: .init(format: .jpeg))
        let heic = try Imaging.export(source, to: folder, adjustments: adjustments, options: .init(format: .heic))
        let heicSource = CGImageSourceCreateWithURL(heic as CFURL, nil)!
        let primary = CGImageSourceCreateImageAtIndex(heicSource, 0, [kCGImageSourceDecodeToSDR: true] as CFDictionary)!
        let adaptiveSDR = CIImage(cgImage: primary)
        let jpegSDR = CIImage(contentsOf: jpg)!
        for x in [24, 72] {
            let reference = sampleRGB(jpegSDR, x: x, y: 32, colorSpace: srgb)
            let decoded = sampleRGB(adaptiveSDR, x: x, y: 32, colorSpace: srgb)
            precondition(zip(reference, decoded).allSatisfy { abs($0 - $1) < 0.06 },
                         "HEIC SDR colors should match the JPEG reference")
        }

        let expanded = CIImage(contentsOf: heic, options: [.expandToHDR: true])!
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let white = sampleRGB(expanded, x: 72, y: 32, colorSpace: linear)
        precondition(white.min()! > 1, "HDR highlights should retain values above SDR white: \(white)")
    }

    static func sampleRGB(_ image: CIImage, x: Int, y: Int, colorSpace: CGColorSpace) -> [Float] {
        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            Imaging.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                                   bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf,
                                   colorSpace: colorSpace)
        }
        return Array(pixel.prefix(3))
    }

    @MainActor
    static func checkExportCancellation(source: URL, folder: URL) async throws {
        let output = folder.appendingPathComponent("cancelled", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        let editor = Editor()
        editor.photos = [source]
        editor.all()
        editor.startExport(editor.exportSelection(), to: output, options: .init())
        precondition(editor.progress?.total == 1)
        editor.clear()
        precondition(editor.selected == [source], "The editor must stay locked during export")
        editor.cancelExport()
        precondition(editor.progress?.cancelling == true)
        for _ in 0..<100 where editor.progress != nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(editor.progress == nil && editor.result?.cancelled == true && editor.result?.saved == 0)
        let files = try fm.contentsOfDirectory(atPath: output.path)
        precondition(files.isEmpty)
    }

    @MainActor
    static func checkFolderEdits(source: URL, temporary: URL) async throws {
        let fm = FileManager.default
        let album = temporary.appendingPathComponent("Album", isDirectory: true)
        let relocated = temporary.appendingPathComponent("Renamed album", isDirectory: true)
        try fm.createDirectory(at: album, withIntermediateDirectories: false)
        let first = album.appendingPathComponent("First.png")
        let second = album.appendingPathComponent("Second.png")
        try fm.copyItem(at: source, to: first)
        try fm.copyItem(at: source, to: second)
        let sidecar = album.appendingPathComponent(".fototo.json")
        let editor = Editor()

        func open(_ folder: URL, in editor: Editor) async throws {
            editor.load(folder)
            for _ in 0..<100 where editor.loading { try await Task.sleep(for: .milliseconds(20)) }
            precondition(editor.folder == folder && !editor.loading && editor.folderError == nil)
        }

        try await open(album, in: editor)
        editor.select(editor.photos.first { $0.lastPathComponent == "First.png" }!, modifiers: [])
        editor.setSelectionValue(-0.01, for: .brightness)
        editor.all()
        editor.setSelectionValue(0.05, for: .brightness)
        editor.setSelectionHDR(true)
        editor.select(editor.photos.first { $0.lastPathComponent == "First.png" }!, modifiers: [])
        editor.setSelectionHDR(false)

        editor.setSelectionValue(0.04, for: .contrast)
        for _ in 0..<100 {
            if try FolderEdits.read(in: album).photos["First.png"]?.effective.contrast == 0.04 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let saved = try FolderEdits.read(in: album)
        precondition(saved.photos["First.png"]?.effective.contrast == 0.04)
        precondition(saved.photos["First.png"]?.offsets["brightness"] == -0.01)

        try fm.copyItem(at: album, to: relocated)
        let oldSidecar = relocated.appendingPathComponent(".fototo.json")
        var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: oldSidecar)) as! [String: Any]
        legacy["autosave"] = false
        try JSONSerialization.data(withJSONObject: legacy).write(to: oldSidecar)
        let restored = Editor()
        try await open(relocated, in: restored)
        let firstCopy = restored.photos.first { $0.lastPathComponent == "First.png" }!
        let secondCopy = restored.photos.first { $0.lastPathComponent == "Second.png" }!
        precondition(abs(restored.adjustments(for: firstCopy).brightness - 0.04) < 0.0001)
        precondition(!restored.adjustments(for: firstCopy).hdr && restored.adjustments(for: secondCopy).hdr)
        restored.select(firstCopy, modifiers: [])
        restored.resetSelectionEdits()
        restored.flushFolderEdits()
        let reset = try FolderEdits.read(in: relocated)
        precondition(reset.photos["First.png"] == nil && reset.photos["Second.png"]?.effective.hdr == true)
        restored.select(secondCopy, modifiers: [])
        restored.setSelectionValue(0.21, for: .warmth)
        try await open(album, in: restored)
        let leftFolder = try FolderEdits.read(in: relocated)
        precondition(leftFolder.photos["Second.png"]?.effective.warmth == 0.21)

        editor.setSelectionValue(0.5, for: .contrast)
        editor.flushFolderEdits()

        let latest = try FolderEdits.read(in: album)
        precondition(latest.photos["First.png"]?.effective.contrast == 0.5)

        let corrupt = Data("not json".utf8)
        try corrupt.write(to: sidecar, options: .atomic)
        let invalid = Editor()
        try await open(album, in: invalid)
        precondition(invalid.folderEditsError != nil)
        invalid.setSelectionValue(0.25, for: .brightness)
        invalid.flushFolderEdits()
        let unchanged = try Data(contentsOf: sidecar)
        precondition(unchanged == corrupt)
    }

    @MainActor
    static func checkSharing(source: URL) async throws {
        let photos = [Editor.ExportItem(url: source, adjustments: .init(hdr: true, brightness: 0.15))]
        let options = ExportOptions(prefix: "Shared-", suffix: "-Edited", format: .heic, quality: 0.8)
        let providers = PhotoSharing.providers(for: photos + photos, options: options)
        precondition(providers.map(\.suggestedName) == ["Shared-Test-Edited.heic", "Shared-Test-Edited 2.heic"])
        let overwrite = ExportOptions(overwriteExisting: true, prefix: "../", format: .jpeg)
        precondition(PhotoSharing.providers(for: photos, options: overwrite).first?.suggestedName == "Test.heic")
        let invalidName = ExportOptions(prefix: "../", format: .jpeg)
        precondition(PhotoSharing.providers(for: photos, options: invalidName).first?.suggestedName == "Test.jpg")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let parent = source.deletingLastPathComponent()
        let single = try PhotoClipboard.prepare(PhotoSharing.items(for: photos, options: options), in: parent)
        defer { try? FileManager.default.removeItem(at: single.directory) }
        try single.write(to: pasteboard)
        let copiedImage = pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.heic.identifier))
        precondition(copiedImage == single.image)
        precondition(pasteboard.pasteboardItems?.first?.string(forType: .fileURL) == single.files[0].absoluteString)
        let multiple = try PhotoClipboard.prepare(PhotoSharing.items(for: photos + photos, options: options), in: parent)
        defer { try? FileManager.default.removeItem(at: multiple.directory) }
        try multiple.write(to: pasteboard)
        precondition(pasteboard.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }
                     == multiple.files.map(\.absoluteString))
        precondition(multiple.files.map(\.lastPathComponent) == providers.compactMap(\.suggestedName))

        let cancelledFolder = parent.appendingPathComponent("cancelled-clipboard", isDirectory: true)
        let change = pasteboard.changeCount
        let pendingItems = PhotoSharing.items(for: photos + photos, options: options)
        let cancelled = Task.detached {
            try PhotoClipboard.prepare(pendingItems, in: cancelledFolder) { count in
                if count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("A cancelled copy must stop preparing the remaining pictures")
        } catch is CancellationError {
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: cancelledFolder.path)
            precondition(leftovers.isEmpty && pasteboard.changeCount == change)
        }

        let type = UTType.heic.identifier
        let provider = providers[0]
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        let image = CGImageSourceCreateWithData(data as CFData, nil)!
        precondition(CGImageSourceGetType(image) as String? == type)
        if #available(macOS 15, *) {
            precondition(CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil)
        }

        let file: (Data, URL) = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    continuation.resume(returning: (try Data(contentsOf: url), url))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        precondition(file.1.lastPathComponent == "Shared-Test-Edited.heic")
        let sharedImage = CGImageSourceCreateWithData(file.0 as CFData, nil)!
        precondition(CGImageSourceGetType(sharedImage) as String? == type)
        for _ in 0..<50 where FileManager.default.fileExists(atPath: file.1.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(!FileManager.default.fileExists(atPath: file.1.path))
    }

    @MainActor
    static func checkGeometry(source: URL, folder: URL) throws {
        let size = CGSize(width: 96, height: 64)
        let start = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let minimum = CGSize(width: 0.125, height: 0.125)
        precondition(ImageGeometry.dragCrop(start, by: .init(width: 0.9, height: -0.9),
                                           x: 0, y: 0, minimum: minimum) == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        precondition(ImageGeometry.dragCrop(start, by: .init(width: 1, height: -1),
                                           x: -1, y: 1, minimum: minimum) == CGRect(x: 0.625, y: 0.25, width: 0.125, height: 0.125))
        var geometry = ImageGeometry(crop: CGRect(x: 0.25, y: 0, width: 0.5, height: 0.75))
        geometry.rotate(clockwise: true)
        precondition(geometry.turns == 1 && geometry.crop == CGRect(x: 0.25, y: 0.25, width: 0.75, height: 0.5))
        precondition(geometry.croppedPixelSize(size) == CGSize(width: 48, height: 48))
        geometry.setWidth(32)
        precondition(geometry.resizedPixelSize(size) == CGSize(width: 32, height: 48))
        let thumbnail = Imaging.thumbnail(source, size: 96)!
        let proportional = Imaging.adjustedPreview(thumbnail, adjustments: .init(), geometry: geometry.withoutCrop, limit: 96)!
        precondition(proportional.width == 32 && proportional.height == 48)
        var legacy = geometry
        legacy.height = 20
        precondition(legacy.resizedPixelSize(size) == CGSize(width: 32, height: 48))
        geometry.setHeight(30)
        precondition(geometry.width == nil && geometry.resizedPixelSize(size) == CGSize(width: 20, height: 30))
        precondition(geometry.croppedPixelSize(size) == CGSize(width: 15, height: 15))
        let resized = Imaging.adjustedPreview(thumbnail, adjustments: .init(), geometry: geometry.withoutCrop, limit: 96)!
        precondition(resized.width == 20 && resized.height == 30)

        let editor = Editor()
        editor.photos = [source]
        editor.all()
        editor.setSelectionHDR(true)
        editor.editGeometry { $0 = geometry }
        precondition(editor.canResetGeometry && editor.canResetSelectionEdits)
        editor.resetGeometry()
        precondition(editor.geometry(for: source) == .init() && editor.adjustments(for: source).hdr)
        editor.editGeometry { $0 = geometry }
        editor.resetSelectionEdits()
        precondition(editor.geometry(for: source) == geometry && !editor.adjustments(for: source).hdr)

        let output = try Imaging.export(source, to: folder, adjustments: .init(),
                                        options: .init(prefix: "Geometry-", format: .png), geometry: geometry)
        precondition(Imaging.pixelSize(output) == CGSize(width: 15, height: 15))
        let rendered = CIImage(contentsOf: output)!
        let rgb = sampleRGB(rendered, x: 13, y: 13, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        precondition(rgb[2] > 0.35, "A proportional resize must fill the full output frame")
        let data = try JSONEncoder().encode(PhotoEdits(geometry: geometry))
        let saved = try JSONDecoder().decode(PhotoEdits.self, from: data)
        precondition(saved.geometry == geometry)
    }

    static func checkHDRColor() {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let extent = CGRect(x: 0, y: 0, width: 32, height: 32)

        func sample(_ color: CIColor, hdr: Bool) -> [Int] {
            let input = CIImage(color: color).cropped(to: extent)
            let image = Adjustments(hdr: hdr).apply(to: input)
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { buffer in
                Imaging.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4,
                                       bounds: CGRect(x: 16, y: 16, width: 1, height: 1),
                                       format: .RGBA8, colorSpace: colorSpace)
            }
            return pixel.prefix(3).map(Int.init)
        }

        let paleBlue = CIColor(red: 0.70, green: 0.78, blue: 0.84, colorSpace: colorSpace)!
        let before = sample(paleBlue, hdr: false)
        let after = sample(paleBlue, hdr: true)
        precondition(after[2] - after[0] > before[2] - before[0], "HDR should increase pale blue color separation")
        let white = sample(CIColor(red: 0.95, green: 0.95, blue: 0.95, colorSpace: colorSpace)!, hdr: true)
        precondition(white.max()! - white.min()! <= 1, "HDR should preserve neutral highlights")
    }

    static func checkViewport() {
        let viewport = CGSize(width: 400, height: 300)
        let image = CGSize(width: 800, height: 600)
        let fit = PhotoViewport(size: viewport, imageSize: image, zoom: 1)
        precondition(fit.frame(at: nil) == CGRect(origin: .zero, size: viewport) && !fit.canPan)

        let anchor = CGPoint(x: 320, y: 210)
        let origin = fit.zoomedOrigin(from: nil, at: anchor, to: 2)
        precondition(origin == CGPoint(x: -320, y: -210))
        let enlarged = PhotoViewport(size: viewport, imageSize: image, zoom: 2)
        precondition(enlarged.canPan)
        precondition(enlarged.frame(at: CGPoint(x: -900, y: 70)).origin == CGPoint(x: -400, y: 0))
        precondition(enlarged.zoomedOrigin(from: origin, at: anchor, to: 1) == .zero)

        let portrait = PhotoViewport(size: viewport, imageSize: CGSize(width: 200, height: 400), zoom: 2)
        let panned = portrait.frame(at: CGPoint(x: -100, y: -500))
        precondition(portrait.canPan && panned.origin == CGPoint(x: 50, y: -300))
        precondition(panned.size == CGSize(width: 300, height: 600))
    }

    @MainActor
    static func checkSelection() {
        let editor = Editor()
        let urls = (1...5).map { URL(fileURLWithPath: "/photo-\($0).jpg") }
        editor.photos = urls
        editor.select(urls[1], modifiers: [])
        editor.select(urls[3], modifiers: .shift)
        precondition(editor.selected == Set(urls[1...3]))
        editor.select(urls[3], modifiers: .command)
        editor.select(urls[0], modifiers: .command)
        precondition(editor.selected == Set(urls[0...2]))
        editor.all()
        precondition(editor.canMoveToTrash)
        editor.progress = .init(total: 1)
        precondition(!editor.canMoveToTrash)
        editor.progress = nil
        precondition(editor.selected == Set(urls))
        editor.select(urls[0], modifiers: [])
        editor.zoom = 1.25
        precondition(Editor.clampedZoom(100) == 8 && Editor.clampedZoom(0.25) == 1)
        editor.select(urls[1], modifiers: [])
        precondition(editor.zoom == 1)
        editor.clear()
        precondition(editor.selected.isEmpty && !editor.canMoveToTrash)
    }
}
