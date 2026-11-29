import SwiftUI

struct GeometryInspector: View {
    @ObservedObject var editor: Editor
    @State private var sourceSize: CGSize?

    var body: some View {
        let selection = editor.selected
        let photo = selection.count == 1 ? selection.first : nil
        let geometry = photo.map(editor.geometry(for:))
        let croppedSize = sourceSize.flatMap { size in geometry?.croppedPixelSize(size) }
        let resizedSize = sourceSize.flatMap { size in geometry?.resizedPixelSize(size) }
        let dimensions = selection.map { editor.geometry(for: $0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { editor.editGeometry { $0.rotate(clockwise: false) } } label: {
                    Image(systemName: "rotate.left")
                }.help(L.text(.rotateLeft)).accessibilityLabel(L.text(.rotateLeft))
                Button { editor.editGeometry { $0.rotate(clockwise: true) } } label: {
                    Image(systemName: "rotate.right")
                }.help(L.text(.rotateRight)).accessibilityLabel(L.text(.rotateRight))
            }
            PixelEntry(label: L.text(.widthPixels), value: common(dimensions.map(\.width)),
                       placeholder: dimension(resizedSize?.width), live: true) { value in
                guard editor.selected == selection else { return }
                editor.editGeometry { $0.setWidth(value) }
            }
            PixelEntry(label: L.text(.heightPixels), value: common(dimensions.map { $0.width == nil ? $0.height : nil }),
                       placeholder: dimension(resizedSize?.height), live: true) { value in
                guard editor.selected == selection else { return }
                editor.editGeometry { $0.setHeight(value) }
            }
            Toggle(L.text(.crop), isOn: Binding(get: { geometry?.crop != nil }, set: { enabled in
                editor.editGeometry { $0.crop = enabled ? ImageGeometry.centeredCrop : nil }
            })).toggleStyle(.checkbox)
                .disabled(photo == nil)

            if geometry?.crop != nil, let croppedSize, let resizedSize {
                PixelEntry(label: L.text(.cropWidth), value: Int(croppedSize.width), placeholder: "",
                           maximum: Int(resizedSize.width), allowsAutomatic: false) { value in
                    if editor.selected == selection, let value { setCropDimension(value, source: resizedSize, horizontal: true) }
                }
                PixelEntry(label: L.text(.cropHeight), value: Int(croppedSize.height), placeholder: "",
                           maximum: Int(resizedSize.height), allowsAutomatic: false) { value in
                    if editor.selected == selection, let value { setCropDimension(value, source: resizedSize, horizontal: false) }
                }
            }
        }
        .id(editor.selected)
        .task(id: SizeRequest(photo: photo, revision: photo.map(editor.photoRevision(for:)) ?? 0)) {
            sourceSize = nil
            guard let photo else { return }
            let source = editor.imageSource(for: photo)
            let size = await Task.detached { Imaging.pixelSize(source) }.value
            if !Task.isCancelled { sourceSize = size }
        }
    }

    private struct SizeRequest: Equatable {
        let photo: URL?
        let revision: Int
    }

    private func common(_ values: [Int?]) -> Int? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private func dimension(_ value: CGFloat?) -> String {
        value.map { Int($0).formatted() } ?? L.text(.automatic)
    }

    private func setCropDimension(_ value: Int, source: CGSize, horizontal: Bool) {
        editor.editGeometry { geometry in
            guard var crop = geometry.crop else { return }
            if horizontal {
                let width = CGFloat(value) / source.width
                crop.origin.x = min(max(crop.midX - width / 2, 0), 1 - width)
                crop.size.width = width
            } else {
                let height = CGFloat(value) / source.height
                crop.origin.y = min(max(crop.midY - height / 2, 0), 1 - height)
                crop.size.height = height
            }
            geometry.crop = crop
        }
    }
}

private struct PixelEntry: View {
    let label: String
    let value: Int?
    let placeholder: String
    var maximum = ImageGeometry.pixelLimit
    var allowsAutomatic = true
    var live = false
    let onCommit: (Int?) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(label).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            TextField(label, text: $text, prompt: Text(placeholder))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 74)
                .focused($focused)
                .onSubmit { commit() }
        }
        .onAppear { text = value.map(String.init) ?? "" }
        .onChange(of: value) { _, value in
            if !focused { text = value.map(String.init) ?? "" }
        }
        .onChange(of: focused) { _, active in
            if !active { commit() }
        }
        .onChange(of: text) { _, input in
            guard live, focused else { return }
            if input.isEmpty { onCommit(nil) }
            else if let number = parse(input) { onCommit(number) }
        }
    }

    private func parse(_ input: String) -> Int? {
        let digits = input.compactMap(\.wholeNumberValue)
        guard digits.count == input.count, digits.allSatisfy({ (0...9).contains($0) }),
              let number = Int(digits.map(String.init).joined()), (1...maximum).contains(number) else { return nil }
        return number
    }

    private func commit() {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty && allowsAutomatic {
            onCommit(nil)
        } else if let number = parse(input) {
            text = String(number)
            onCommit(number)
        } else {
            text = value.map(String.init) ?? ""
        }
    }
}

struct CropCanvas: View {
    let image: CGImage
    @Binding var crop: CGRect
    let viewport: CGSize
    @State private var draft: CGRect?
    @State private var start: CGRect?

    var body: some View {
        let pixels = CGSize(width: image.width, height: image.height)
        let photo = PhotoViewport(size: viewport, imageSize: pixels, zoom: 1).frame(at: nil)
        let value = draft ?? crop
        let frame = CGRect(x: photo.minX + value.minX * photo.width, y: photo.minY + value.minY * photo.height,
                           width: value.width * photo.width, height: value.height * photo.height)
        ZStack {
            Image(decorative: image, scale: 1)
                .resizable().frame(width: photo.width, height: photo.height)
                .position(x: photo.midX, y: photo.midY)
            Path { path in
                path.addRect(photo)
                path.addRect(frame)
            }.fill(.black.opacity(0.62), style: FillStyle(eoFill: true)).allowsHitTesting(false)
            Rectangle().fill(.clear).contentShape(Rectangle())
                .overlay(Rectangle().strokeBorder(.white, lineWidth: 1.5))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .gesture(drag(x: 0, y: 0, photo: photo, pixels: pixels))
            ForEach(0..<9) { index in
                let x = index % 3 - 1
                let y = index / 3 - 1
                if x != 0 || y != 0 {
                    Rectangle().fill(.white)
                        .frame(width: x == 0 ? 24 : 7, height: y == 0 ? 24 : 7)
                        .frame(width: x == 0 ? max(28, frame.width - 28) : 28,
                               height: y == 0 ? max(28, frame.height - 28) : 28)
                        .contentShape(Rectangle())
                        .position(x: frame.midX + CGFloat(x) * frame.width / 2,
                                  y: frame.midY + CGFloat(y) * frame.height / 2)
                        .gesture(drag(x: x, y: y, photo: photo, pixels: pixels))
                }
            }
        }
        .frame(width: viewport.width, height: viewport.height)
        .clipped()
        .coordinateSpace(name: "cropCanvas")
        .environment(\.layoutDirection, .leftToRight)
    }

    private func drag(x: Int, y: Int, photo: CGRect, pixels: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("cropCanvas"))
            .onChanged { value in
                guard photo.width > 0, photo.height > 0 else { return }
                let origin = start ?? crop
                start = origin
                let delta = CGSize(width: value.translation.width / photo.width,
                                   height: value.translation.height / photo.height)
                let minimum = CGSize(width: min(origin.width, max(1 / pixels.width, 12 / photo.width)),
                                     height: min(origin.height, max(1 / pixels.height, 12 / photo.height)))
                draft = ImageGeometry.dragCrop(origin, by: delta, x: x, y: y, minimum: minimum)
            }
            .onEnded { _ in
                if let draft { crop = draft }
                draft = nil
                start = nil
            }
    }
}
