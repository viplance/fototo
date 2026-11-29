import Carbon.HIToolbox
import QuartzCore
import SwiftUI

struct EditorView: View {
    @ObservedObject var editor: Editor
    private enum InspectorSection { case adjustments, geometry, ai }
    @State private var section: InspectorSection? = .adjustments
    @StateObject private var ai: AIEditor
    @State private var showsExportOptions = false
    @State private var lastExportOptions = ExportOptions(overwriteExisting: true)
    @State private var pendingExportOptions: ExportOptions?
    @State private var selectionFromFilmstrip: Set<URL>?
    @StateObject private var clipboard = PhotoClipboard()
    private let fm = FileManager.default

    init(editor: Editor, ai: AIEditor? = nil) {
        self.editor = editor
        _ai = StateObject(wrappedValue: ai ?? AIEditor())
    }

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 176, idealWidth: 212, maxWidth: 320)
                .disabled(editor.movingToTrash || editor.progress != nil || editor.aiRunning)
            gallery.frame(minWidth: 360, maxWidth: .infinity)
                .disabled(editor.progress != nil)
            inspector.frame(minWidth: 220, idealWidth: 254, maxWidth: 340)
                .disabled(editor.progress != nil)
        }
        .frame(minWidth: 800, minHeight: 510)
        .background(GalleryShortcuts(editor: editor, copy: copySelection))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            editor.flushFolderEdits()
        }
        .onDisappear { editor.flushFolderEdits() }
        .sheet(isPresented: $showsExportOptions, onDismiss: beginExport) {
            ExportOptionsView(options: lastExportOptions, photos: editor.exportSelection()) { options in
                pendingExportOptions = options
                lastExportOptions = options
                lastExportOptions.overwriteExisting = true
                showsExportOptions = false
            }
        }
        .sheet(isPresented: exportStatusPresented) {
            ExportStatusView(editor: editor)
                .interactiveDismissDisabled(editor.progress != nil)
        }
        .sheet(isPresented: Binding(get: { clipboard.progress != nil }, set: { _ in })) {
            ClipboardProgressView(clipboard: clipboard)
                .interactiveDismissDisabled()
        }
    }

    private var exportStatusPresented: Binding<Bool> {
        Binding(
            get: { editor.progress != nil || editor.result != nil },
            set: { if !$0, editor.progress == nil { editor.result = nil } }
        )
    }

    private func copySelection() {
        clipboard.copy(editor.exportSelection(), options: lastExportOptions)
    }

    private func beginExport() {
        guard let options = pendingExportOptions else { return }
        pendingExportOptions = nil
        editor.process(options: options)
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.text(.folders)).font(.headline).padding(.horizontal, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    #if !APPSTORE
                    FolderRow(url: fm.homeDirectoryForCurrentUser, label: L.text(.home), icon: "house", editor: editor)
                    ForEach([Shortcut(directory: .picturesDirectory, label: .pictures, icon: "photo.on.rectangle"),
                             Shortcut(directory: .desktopDirectory, label: .desktop, icon: "desktopcomputer"),
                             Shortcut(directory: .downloadsDirectory, label: .downloads, icon: "arrow.down.circle")]) { shortcut in
                        if let url = fm.urls(for: shortcut.directory, in: .userDomainMask).first {
                            FolderRow(url: url, label: L.text(shortcut.label), icon: shortcut.icon, editor: editor)
                        }
                    }
                    #endif
                    ForEach(editor.roots, id: \.self) { url in
                        FolderRow(url: url, label: url.lastPathComponent, icon: "folder", editor: editor)
                    }
                }
            }
            if let error = editor.folderEditsError {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Button { editor.openFolder() } label: {
                Label(L.text(.open), systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.controlSize(.large)
        }
        .padding(12)
        .background(.regularMaterial)
    }

    struct Shortcut: Identifiable {
        let directory: FileManager.SearchPathDirectory
        let label: L
        let icon: String
        var id: L { label }
    }

    var gallery: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.90)
                if editor.loading {
                    ProgressView().colorScheme(.dark)
                } else if let error = editor.folderError {
                    Text(error).foregroundStyle(.white).padding()
                } else if editor.selected.count == 1, let url = editor.selected.first {
                    PhotoTile(url: editor.imageSource(for: url), size: 2400, settings: editor.adjustments(for: url),
                              geometry: editor.geometry(for: url), zoom: $editor.zoom, revision: editor.photoRevision(for: url),
                              comparisonURL: url, filmstripPreviews: editor.filmstripPreviews,
                              cropEditor: section == .geometry && editor.geometry(for: url).crop != nil
                                ? Binding(get: { editor.geometry(for: url).crop ?? ImageGeometry.centeredCrop },
                                          set: { rect in editor.editGeometry { $0.crop = rect } }) : nil)
                        .overlay { aiProcessingOverlay(for: url, size: 40) }
                        .id(url)
                } else if !editor.selected.isEmpty {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                            ForEach(editor.photos.filter { editor.selected.contains($0) }, id: \.self) { url in
                                Button { editor.select(url) } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        PhotoTile(url: editor.imageSource(for: url), size: 420, settings: editor.adjustments(for: url), geometry: editor.geometry(for: url), revision: editor.photoRevision(for: url))
                                            .frame(height: 126)
                                            .background(.white.opacity(0.06))
                                            .overlay { aiProcessingOverlay(for: url, size: 24) }
                                            .clipShape(.rect(cornerRadius: 6))
                                        Text(url.lastPathComponent).font(.caption).foregroundStyle(.white)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                }.buttonStyle(.plain)
                            }
                        }.padding(16)
                    }
                } else {
                    let message: L = editor.folder == nil ? .choose : editor.photos.isEmpty ? .noPhotos : .empty
                    VStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle.angled").font(.system(size: 36, weight: .light))
                        Text(L.text(message)).font(.title3)
                        if editor.folder == nil {
                            Button(L.text(.open)) { editor.openFolder() }.controlSize(.large)
                        }
                    }.foregroundStyle(.white.opacity(0.8)).colorScheme(.dark)
                }
            }
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            Divider()
            if !editor.photos.isEmpty {
                filmstrip
                Divider()
            }
            HStack(spacing: 8) {
                Text(String(format: L.text(.of), editor.selected.count, editor.photos.count))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(action: copySelection) {
                    Label(L.text(.copy), systemImage: "doc.on.doc").labelStyle(.iconOnly)
                }.help(L.text(.copy)).disabled(editor.selected.isEmpty)
                Button { editor.all() } label: {
                    Label(L.text(.selectAll), systemImage: "square.dashed").labelStyle(.iconOnly)
                }.help(L.text(.selectAll)).disabled(editor.photos.isEmpty)
                Button { editor.clear() } label: {
                    Label(L.text(.clear), systemImage: "xmark.circle").labelStyle(.iconOnly)
                }.help(L.text(.clear)).disabled(editor.selected.isEmpty)
            }
            .controlSize(.small)
            .padding(8)
        }.background(.background)
    }

    var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 7) {
                    ForEach(editor.photos, id: \.self) { url in
                        let selected = editor.selected.contains(url)
                        let source = editor.imageSource(for: url)
                        let hasAI = source != url
                        Button {
                            let previous = editor.selected
                            editor.select(url)
                            if editor.selected != previous {
                                selectionFromFilmstrip = editor.selected
                            }
                        } label: {
                            VStack(spacing: 3) {
                                PhotoTile(url: source, size: 240, settings: editor.adjustments(for: url), geometry: editor.geometry(for: url), cropLandscape: true, showsError: false, revision: editor.photoRevision(for: url),
                                          filmstripPreviews: editor.filmstripPreviews)
                                    .frame(width: 88, height: 60)
                                    .overlay { aiProcessingOverlay(for: url, size: 18) }
                                    .clipShape(.rect(cornerRadius: 4))
                                    .overlay(alignment: L.rtl ? .topLeading : .topTrailing) {
                                        if hasAI && editor.aiProcessingPhoto != url {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 8, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .shadow(color: .black.opacity(0.65), radius: 1)
                                                .padding(5)
                                                .accessibilityHidden(true)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                Text(url.lastPathComponent).font(.caption2).lineLimit(1).truncationMode(.middle)
                            }
                            .frame(width: 90).padding(4)
                            .background(selected ? Color.accentColor.opacity(0.20) : .clear, in: .rect(cornerRadius: 6))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
                            }
                        }.buttonStyle(.plain).help(url.lastPathComponent)
                            .accessibilityLabel(url.lastPathComponent)
                            .accessibilityValue(hasAI ? L.ai("AI edited", "Обработано AI") : "")
                            .accessibilityAddTraits(selected ? .isSelected : [])
#if GALLERY_PERFORMANCE_TEST
                            .background(GalleryProbeAnchor(id: .thumbnail(url)))
#endif
                    }
                }.padding(8)
            }.frame(height: 105)
                .onChange(of: editor.selected) { _, selection in
                    let clickedInFilmstrip = selection == selectionFromFilmstrip
                    selectionFromFilmstrip = nil
                    if !clickedInFilmstrip, selection.count == 1, let url = selection.first {
                        proxy.scrollTo(url)
                    }
                }
        }
    }

    @ViewBuilder
    private func aiProcessingOverlay(for url: URL, size: CGFloat) -> some View {
        if editor.aiProcessingPhoto == url {
            Color.black.opacity(0.45)
                .overlay {
                    AIProcessingSymbol(size: size)
                        .frame(width: size * 1.4, height: size * 1.4)
                }
                .accessibilityLabel(L.ai("AI processing", "Обработка AI"))
                .allowsHitTesting(false)
        }
    }

    var inspector: some View {
        let disabled = editor.selected.isEmpty || editor.progress != nil || editor.movingToTrash || editor.aiRunning
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    sectionHeader(editor.selected.count > 1 ? .groupEdits : .edit, for: .adjustments)
                    if editor.canResetSelectionEdits && !disabled {
                        Button { editor.resetSelectionEdits() } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }.help(L.text(.reset)).accessibilityLabel(L.text(.reset))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if section == .adjustments {
                    inspectorContent {
                        VStack(alignment: .leading, spacing: 17) {
                            HDRCheckbox(state: editor.selectionHDR) {
                                editor.setSelectionHDR(editor.selectionHDR != .on)
                            }.fixedSize()
                            Divider()
                            adjustment(.brightness, .brightness, "sun.max")
                            adjustment(.contrast, .contrast, "circle.lefthalf.filled")
                            adjustment(.saturation, .saturation, "drop")
                            adjustment(.warmth, .warmth, "thermometer.medium")
                            adjustment(.tint, .tint, "slider.horizontal.3")
                        }.disabled(disabled)
                    }
                }

                Divider()
                HStack {
                    sectionHeader(.cropAndResize, for: .geometry)
                    if editor.canResetGeometry && !disabled {
                        Button { editor.resetGeometry() } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }.help(L.text(.resetGeometry)).accessibilityLabel(L.text(.resetGeometry))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if section == .geometry {
                    inspectorContent {
                        GeometryInspector(editor: editor)
                            .disabled(disabled)
                    }
                }

                Divider()
                sectionHeader("AI", for: .ai)
                    .fixedSize(horizontal: false, vertical: true)
#if GALLERY_PERFORMANCE_TEST
                    .background(GalleryProbeAnchor(id: .aiSection))
#endif
                if section == .ai {
                    AIInspector(editor: editor, ai: ai)
                }

                if section == nil {
                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            Divider()
            Button { showsExportOptions = true } label: {
                Label(L.text(.process), systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(disabled)
                .padding(14)
        }
        .background(.regularMaterial)
    }

    private func inspectorContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func sectionHeader(_ label: L, for target: InspectorSection) -> some View {
        sectionHeader(L.text(label), for: target)
    }

    private func sectionHeader(_ label: String, for target: InspectorSection) -> some View {
        Button {
            section = section == target ? nil : target
        } label: {
            HStack(spacing: 6) {
                Image(systemName: section == target ? "chevron.down" : (L.rtl ? "chevron.left" : "chevron.right"))
                    .font(.caption.weight(.semibold))
                Text(label).font(.headline)
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    func adjustment(_ label: L, _ parameter: AdjustmentParameter, _ icon: String) -> some View {
        let binding = Binding(
            get: { editor.selectionValue(parameter) ?? 0 },
            set: { editor.setSelectionValue($0, for: parameter) }
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(L.text(label), systemImage: icon)
                Spacer()
                if let value = editor.selectionValue(parameter) {
                    Text(Int((value * 100).rounded()), format: .number)
                        .monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            ResettableSlider(value: binding, label: L.text(label))
        }
    }
}

private struct HDRCheckbox: NSViewRepresentable {
    let state: NSControl.StateValue
    let onToggle: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: L.text(.hdr), target: context.coordinator,
                              action: #selector(Coordinator.toggle))
        button.allowsMixedState = true
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.state = state
        button.isEnabled = isEnabled
        context.coordinator.onToggle = onToggle
    }

    final class Coordinator: NSObject {
        var onToggle: (() -> Void)?
        @objc func toggle() { onToggle?() }
    }
}

private struct ExportStatusView: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let progress = editor.progress {
                BatchProgressView(title: L.text(.savingFiles), progress: progress, cancel: editor.cancelExport)
            } else if let result = editor.result {
                if result.cancelled { Text(L.text(.exportCancelled)).font(.headline) }
                Text(String(format: L.text(.done), result.saved)).font(.headline)
                if !result.errors.isEmpty {
                    Text(String(format: L.text(.failed), result.errors.count)).font(.headline)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(result.errors.enumerated()), id: \.offset) { item in
                                Text(item.element).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 200)
                }
                Button("OK") { editor.result = nil }.keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.padding(22).frame(width: 420)
    }
}

private struct ClipboardProgressView: View {
    @ObservedObject var clipboard: PhotoClipboard

    var body: some View {
        if let progress = clipboard.progress {
            BatchProgressView(title: L.text(.copyingPhotos), progress: progress, cancel: clipboard.cancel)
                .padding(22)
                .frame(width: 420)
        }
    }
}

private struct BatchProgressView: View {
    let title: String
    let progress: Editor.ExportProgress
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
                Text(title).font(.headline)
            } currentValueLabel: {
                Text(progress.cancelling ? L.text(.cancelling) :
                     String(format: L.text(.processing), progress.completed, progress.total))
            }
            Button(L.text(.cancel), action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(progress.cancelling)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct ExportOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @State var options: ExportOptions
    let photos: [Editor.ExportItem]
    let onContinue: (ExportOptions) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.text(.exportOptions)).font(.headline)

            Form {
                Toggle(L.text(.overwriteFiles), isOn: $options.overwriteExisting)
                    .toggleStyle(.checkbox)
                Group {
                    TextField(L.text(.prefix), text: $options.prefix)
                    TextField(L.text(.suffix), text: $options.suffix)

                    Picker(L.text(.exportFormat), selection: $options.format) {
                        Text(L.text(.automatic)).tag(nil as ExportFormat?)
                        ForEach(ExportFormat.allCases, id: \.self) { format in
                            Text(format.rawValue.uppercased()).tag(Optional(format))
                        }
                    }
                    .pickerStyle(.menu)
                }
                .disabled(options.overwriteExisting)

                if !options.isValid {
                    Text(L.text(.invalidAffix)).foregroundStyle(.red).font(.caption)
                }

                HStack(spacing: 10) {
                    Slider(value: $options.quality, in: 0...1, step: 0.01) {
                        Text(L.text(.compressionQuality))
                    }
                    Text(options.quality, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(minWidth: 42, alignment: .trailing)
                }
                .disabled(!options.overwriteExisting && options.format == .png)
            }

            HStack {
                Spacer()
                Button(L.text(.cancel)) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L.text(options.overwriteExisting ? .save : .chooseDestination)) { onContinue(options) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!options.isValid)
                PhotoShareButton(photos: photos, options: options)
                    .fixedSize()
                    .disabled(photos.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 490)
    }
}

private struct PhotoShareButton: NSViewRepresentable {
    let photos: [Editor.ExportItem]
    let options: ExportOptions
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        NSButton(title: L.text(.share), target: context.coordinator, action: #selector(Coordinator.share(_:)))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.isEnabled = isEnabled
        context.coordinator.photos = photos
        context.coordinator.options = options
    }

    @MainActor
    final class Coordinator: NSObject {
        var photos: [Editor.ExportItem] = []
        var options = ExportOptions()
        private var picker: NSSharingServicePicker?

        @objc func share(_ sender: NSButton) {
            guard sender.isEnabled else { return }
            let items = PhotoSharing.providers(for: photos, options: options)
            guard !items.isEmpty else { return }
            let picker = NSSharingServicePicker(items: items)
            self.picker = picker
            picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}

private struct ResettableSlider: NSViewRepresentable {
    @Binding var value: Double
    let label: String
    @Environment(\.isEnabled) private var isEnabled

    func makeNSView(context: Context) -> SliderControl {
        let slider = SliderControl()
        slider.cell = ValueTrackCell()
        slider.minValue = -1
        slider.maxValue = 1
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(SliderControl.publishValue)
        return slider
    }

    func updateNSView(_ slider: SliderControl, context: Context) {
        slider.value = $value
        slider.syncValueFromBinding()
        slider.isEnabled = isEnabled
        slider.setAccessibilityLabel(label)
    }

    final class ValueTrackCell: NSSliderCell {
        override func drawBar(inside rect: NSRect, flipped: Bool) {
            guard maxValue > minValue else { return }
            let height = min(rect.height, 5)
            let track = NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
            let outline = NSBezierPath(roundedRect: track, xRadius: height / 2, yRadius: height / 2)
            NSColor.quaternaryLabelColor.setFill()
            outline.fill()

            let fraction = min(max((doubleValue - minValue) / (maxValue - minValue), 0), 1)
            let width = track.width * CGFloat(fraction)
            let rtl = controlView?.userInterfaceLayoutDirection == .rightToLeft
            let fill = NSRect(x: rtl ? track.maxX - width : track.minX, y: track.minY,
                              width: width, height: track.height)

            NSGraphicsContext.saveGraphicsState()
            outline.addClip()
            (isEnabled ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setFill()
            fill.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    final class SliderControl: NSSlider {
        var value: Binding<Double>?
        private var isTrackingMouse = false

        override func mouseDown(with event: NSEvent) {
            if isEnabled && event.clickCount >= 2 {
                doubleValue = 0
                value?.wrappedValue = 0
                // Redraw the entire track even when the bound value was already zero.
                needsDisplay = true
                return
            }

            // Let AppKit position the knob while it tracks a click or drag.
            isTrackingMouse = true
            super.mouseDown(with: event)
            isTrackingMouse = false
            syncValueFromBinding()
        }

        func syncValueFromBinding() {
            guard !isTrackingMouse, let value = value?.wrappedValue, doubleValue != value else { return }
            doubleValue = value
        }

        @objc func publishValue() {
            let rounded = (doubleValue * 100).rounded() / 100
            value?.wrappedValue = rounded
        }
    }
}

private struct AIProcessingSymbol: NSViewRepresentable {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let pulseKey = "aiOpacityPulse"

    final class SymbolView: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> SymbolView {
        let view = SymbolView()
        view.wantsLayer = true
        view.imageScaling = .scaleNone
        view.contentTintColor = .white
        view.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
        return view
    }

    func updateNSView(_ view: SymbolView, context: Context) {
        guard let layer = view.layer else { return }
        if reduceMotion {
            layer.removeAnimation(forKey: Self.pulseKey)
        } else if layer.animation(forKey: Self.pulseKey) == nil {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.65
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: Self.pulseKey)
        }
    }
}

struct PhotoTile: View {
    let url: URL
    let size: Int
    let settings: Adjustments
    var geometry = ImageGeometry()
    var cropLandscape = false
    var showsError = true
    var zoom: Binding<Double>?
    var revision = 0
    var comparisonURL: URL?
    var filmstripPreviews: PhotoPreviewCache?
    var cropEditor: Binding<CGRect>?
    @State private var photoOrigin: CGPoint?
    @State private var image: CGImage?
    @State private var original: Original?
    @State private var comparisonOriginal: Original?
    @State private var comparisonImage: CGImage?
    @State private var showsOriginal = false

    private struct Original {
        let url: URL
        let revision: Int
        let image: CGImage
    }
    @State private var failed = false

    private struct Request: Equatable {
        let url: URL
        let comparisonURL: URL?
        let settings: Adjustments
        let revision: Int
        let geometry: ImageGeometry
    }

    var body: some View {
        let seed = zoom != nil && cropEditor == nil && !failed
            ? filmstripPreviews?.image(for: url, revision: revision, adjustments: settings, geometry: geometry)
            : nil
        GeometryReader { geometry in
            if let cropEditor, let image {
                CropCanvas(image: image, crop: cropEditor, viewport: geometry.size)
            } else if let zoom, let displayed = image ?? seed {
                zoomableImage(showsOriginal ? comparisonImage ?? displayed : displayed, in: geometry.size, zoom: zoom)
            } else {
                ZStack {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: cropLandscape && image.width >= image.height ? .fill : .fit)
                    } else if failed {
                        if showsError {
                            Label(L.text(.unavailable), systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.white)
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
        }
        .onChange(of: geometry) { _, _ in
            photoOrigin = nil
            zoom?.wrappedValue = 1
        }
        .task(id: Request(url: url, comparisonURL: comparisonURL, settings: settings, revision: revision,
                          geometry: cropEditor == nil ? geometry : geometry.withoutCrop)) {
            if image != nil && settings != .init() {
                try? await Task.sleep(for: .milliseconds(85))
            }
            guard !Task.isCancelled else { return }
            let source = url
            let limit = size
            let adjustments = settings
            let cached = original.flatMap { $0.url == source && $0.revision == revision ? $0.image : nil }
            let transform = cropEditor == nil ? geometry : geometry.withoutCrop
            let compare = zoom != nil
            let comparisonSource = comparisonURL ?? source
            let cachedComparison = comparisonOriginal.flatMap {
                $0.url == comparisonSource && $0.revision == revision ? $0.image : nil
            }
            let worker = Task.detached(priority: compare ? .userInitiated : .utility) {
                let base = cached ?? Imaging.thumbnail(source, size: limit)
                try Task.checkCancellation()
                let edited = base.flatMap { Imaging.adjustedPreview($0, adjustments: adjustments, geometry: transform, limit: limit) }
                let comparisonBase: CGImage?
                if compare, source != comparisonSource {
                    comparisonBase = cachedComparison ?? Imaging.thumbnail(comparisonSource, size: limit)
                } else {
                    comparisonBase = compare ? base : nil
                }
                let comparison = comparisonBase.flatMap {
                    Imaging.adjustedPreview($0, adjustments: .init(), geometry: transform, limit: limit)
                }
                return (base, comparisonBase, edited, comparison)
            }
            let outcome = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let (base, comparisonBase, rendered, comparison) = outcome else { return }
            if zoom != nil, let base {
                original = Original(url: source, revision: revision, image: base)
            }
            if source != comparisonSource, let comparisonBase {
                comparisonOriginal = Original(url: comparisonSource, revision: revision, image: comparisonBase)
            } else {
                comparisonOriginal = nil
            }
            if !compare, let rendered {
                filmstripPreviews?.save(rendered, for: source, revision: revision, adjustments: adjustments, geometry: transform)
            }
            image = rendered
            comparisonImage = comparison
            failed = rendered == nil
        }
    }

    private func zoomableImage(_ image: CGImage, in viewport: CGSize, zoom: Binding<Double>) -> some View {
        let pixels = CGSize(width: image.width, height: image.height)
        let layout = PhotoViewport(size: viewport, imageSize: pixels, zoom: zoom.wrappedValue)
        let frame = layout.frame(at: photoOrigin)

        return ZStack {
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
#if GALLERY_PERFORMANCE_TEST
                .background(GalleryProbeAnchor(id: .preview(comparisonURL ?? url)))
                .background {
                    if self.image != nil { GalleryProbeAnchor(id: .fullPreview(comparisonURL ?? url)) }
                }
#endif
        }
        .frame(width: viewport.width, height: viewport.height)
        .clipped()
        .background {
            PhotoCanvasInput(imageSize: pixels, zoom: zoom, origin: $photoOrigin, showsOriginal: $showsOriginal)
                .allowsHitTesting(false)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct PhotoCanvasInput: NSViewRepresentable {
    let imageSize: CGSize
    @Binding var zoom: Double
    @Binding var origin: CGPoint?
    @Binding var showsOriginal: Bool

    func makeNSView(context: Context) -> InputView { InputView() }

    func updateNSView(_ view: InputView, context: Context) {
        view.imageSize = imageSize
        view.zoom = $zoom
        view.origin = $origin
        view.showsOriginal = $showsOriginal
    }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class InputView: NSView {
        override var isFlipped: Bool { true }
        var imageSize = CGSize.zero
        var zoom: Binding<Double>?
        var origin: Binding<CGPoint?>?
        var showsOriginal: Binding<Bool>?
        private var monitor: Any?
        private var mousePosition: CGPoint?
        private var isDragging = false
        private var spaceHeld = false
        private var pinchAnchor: CGPoint?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(endInteraction),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify, .keyDown, .keyUp]
            ) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        }

        func handle(_ event: NSEvent) -> NSEvent? {
            if event.type == .leftMouseUp, mousePosition != nil {
                mousePosition = nil
                isDragging = false
                publishComparison()
                return event
            }
            if event.type == .keyUp, event.keyCode == UInt16(kVK_Space), spaceHeld {
                spaceHeld = false
                publishComparison()
                return nil
            }
            guard let window, event.window === window,
                  window.attachedSheet == nil, NSApp.modalWindow == nil,
                  imageSize.width > 0, imageSize.height > 0,
                  bounds.width > 0, bounds.height > 0, let zoom else { return event }

            let layout = PhotoViewport(size: bounds.size, imageSize: imageSize, zoom: zoom.wrappedValue)
            let hitArea = bounds.intersection(visibleRect)
            let point = convert(event.locationInWindow, from: nil)
            let imageFrame = layout.frame(at: origin?.wrappedValue)
            switch event.type {
            case .leftMouseDown:
                if hitArea.contains(point), imageFrame.contains(point) {
                    mousePosition = point
                    publishComparison()
                }
            case .leftMouseDragged:
                guard let previous = mousePosition, layout.canPan else { return event }
                let delta = CGPoint(x: point.x - previous.x, y: point.y - previous.y)
                guard isDragging || hypot(delta.x, delta.y) >= 3 else { return event }
                isDragging = true
                mousePosition = point
                publishComparison()
                pan(by: delta, in: layout)
                return nil
            case .scrollWheel:
                guard hitArea.contains(point), layout.canPan else { return event }
                let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
                pan(by: CGPoint(x: event.scrollingDeltaX * multiplier, y: event.scrollingDeltaY * multiplier),
                    in: layout)
                return nil
            case .magnify:
                if !event.phase.intersection([.ended, .cancelled]).isEmpty {
                    let wasPinching = pinchAnchor != nil
                    pinchAnchor = nil
                    return wasPinching ? nil : event
                }
                if event.phase.contains(.began) { pinchAnchor = nil }
                if pinchAnchor == nil {
                    guard hitArea.contains(point) else { return event }
                    pinchAnchor = anchor(at: point, within: imageFrame, hitArea: hitArea)
                }
                if let pinchAnchor {
                    adjustZoom(to: zoom.wrappedValue + event.magnification, at: pinchAnchor, in: layout)
                }
                return nil
            case .keyDown:
                if handleKey(event, window: window, layout: layout, imageFrame: imageFrame, hitArea: hitArea) {
                    return nil
                }
            default:
                break
            }
            return event
        }

        private func handleKey(_ event: NSEvent, window: NSWindow, layout: PhotoViewport,
                               imageFrame: CGRect, hitArea: CGRect) -> Bool {
            guard !(window.firstResponder is NSTextView) else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.keyCode == UInt16(kVK_Space) {
                if spaceHeld { return true }
                guard modifiers.isEmpty, !event.isARepeat else { return false }
                spaceHeld = true
                publishComparison()
                return true
            }
            guard modifiers.subtracting([.command, .shift]).isEmpty else { return false }
            let factor: Double
            switch event.charactersIgnoringModifiers {
            case "+", "=": factor = 1.25
            case "-", "−": factor = 1 / 1.25
            default: return false
            }
            let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            adjustZoom(to: layout.zoom * factor, at: anchor(at: pointer, within: imageFrame, hitArea: hitArea),
                       in: layout)
            return true
        }

        private func anchor(at point: CGPoint, within imageFrame: CGRect, hitArea: CGRect) -> CGPoint {
            if hitArea.contains(point), imageFrame.contains(point) { return point }
            return CGPoint(x: bounds.midX, y: bounds.midY)
        }

        private func adjustZoom(to value: Double, at anchor: CGPoint, in layout: PhotoViewport) {
            guard let zoom else { return }
            let next = Editor.clampedZoom(value)
            guard next != layout.zoom else { return }
            origin?.wrappedValue = layout.zoomedOrigin(from: origin?.wrappedValue, at: anchor, to: next)
            zoom.wrappedValue = next
        }

        private func pan(by delta: CGPoint, in layout: PhotoViewport) {
            let previous = layout.frame(at: origin?.wrappedValue).origin
            let proposed = CGPoint(x: previous.x + delta.x, y: previous.y + delta.y)
            let next = layout.frame(at: proposed).origin
            if next != previous { origin?.wrappedValue = next }
        }

        @objc private func endInteraction() {
            mousePosition = nil
            isDragging = false
            spaceHeld = false
            pinchAnchor = nil
            publishComparison()
        }

        private func publishComparison() {
            let active = (mousePosition != nil && !isDragging) || spaceHeld
            if showsOriginal?.wrappedValue != active { showsOriginal?.wrappedValue = active }
        }
    }
}

struct FolderRow: View {
    let url: URL
    let label: String
    let icon: String
    @ObservedObject var editor: Editor
    var depth = 0
    @State private var expanded = false
    @State private var children: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                expanded.toggle()
                if editor.folder != url { editor.load(url) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : (L.rtl ? "chevron.left" : "chevron.right"))
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Label(label, systemImage: icon)
                        .lineLimit(1)
                }
                .padding(.leading, CGFloat(depth) * 12)
                .padding(.horizontal, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 26)
                .background(editor.folder == url ? Color.accentColor.opacity(0.22) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(editor.folder == url ? .isSelected : [])
            if expanded {
                ForEach(children, id: \.self) { child in
                    FolderRow(url: child, label: child.lastPathComponent, icon: "folder", editor: editor, depth: depth + 1)
                }
            }
        }
        .task(id: expanded) {
            guard expanded else { return }
            let directory = url
            let folders = await Task.detached {
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
                return ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                                       options: .skipsHiddenFiles)) ?? [])
                    .filter {
                        guard let values = try? $0.resourceValues(forKeys: keys) else { return false }
                        return values.isDirectory == true && values.isPackage != true && values.isSymbolicLink != true
                    }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }.value
            guard !Task.isCancelled else { return }
            children = folders
        }
    }
}

// Handle gallery shortcuts before AppKit routes keys to the focused control.
private struct GalleryShortcuts: NSViewRepresentable {
    let editor: Editor
    let copy: () -> Void

    func makeNSView(context: Context) -> ShortcutView {
        let view = ShortcutView()
        view.editor = editor
        view.copy = copy
        return view
    }

    func updateNSView(_ view: ShortcutView, context: Context) {
        view.editor = editor
        view.copy = copy
    }

    static func dismantleNSView(_ view: ShortcutView, coordinator: ()) {
        view.removeMonitor()
    }

    final class ShortcutView: NSView {
        weak var editor: Editor?
        var copy: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }

            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, NSApp.modalWindow == nil,
                      !(window.firstResponder is NSTextView),
                      let editor = self.editor,
                      let key = event.charactersIgnoringModifiers?.lowercased()
                else { return event }

                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if modifiers.isEmpty, event.keyCode == UInt16(kVK_Delete) {
                    guard editor.canMoveToTrash else { return event }
                    if !event.isARepeat { editor.moveSelectionToTrash() }
                } else if modifiers == .command, !editor.selected.isEmpty,
                          key == "c" || (event.keyCode == UInt16(kVK_ANSI_C) && key.unicodeScalars.contains { !$0.isASCII }) {
                    if !event.isARepeat { self.copy?() }
                } else if modifiers == .command,
                   !editor.photos.isEmpty,
                   key == "a" || (event.keyCode == UInt16(kVK_ANSI_A) && key.unicodeScalars.contains { !$0.isASCII }) {
                    if !event.isARepeat { editor.all() }
                } else {
                    return event
                }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
