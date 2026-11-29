import AppKit
import SwiftUI

@MainActor
final class AIEditor: ObservableObject {
    @AppStorage("aiProvider") var provider: AIProvider = .gemini
    @AppStorage("aiModels") private var savedModels = Data()
    @AppStorage("aiPrompts") private var savedPrompts = Data()
    @Published var model = ""
    @Published var prompt = ""
    @Published var status = ""
    @Published var errors: [String] = []
    @Published var hasKey = false
    @Published private(set) var keyNeedsPermission = false
    @Published var loadingModels = false
    private(set) var checkedCredentials = false
    private var sessionKeys: [AIProvider: String] = [:]
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

#if GALLERY_PERFORMANCE_TEST
    func configureTestProvider(_ provider: AIProvider) {
        self.provider = provider
        sessionKeys[provider] = "synthetic-test-key"
        model = provider == .gemini ? "gemini-nano-banana-2.1" : "gpt-image-2.6-flare"
        hasKey = true
        checkedCredentials = true
        prompt = L.aiExamplePrompt
    }
#endif

    var history: [String] {
        (try? JSONDecoder().decode([String].self, from: savedPrompts)) ?? []
    }

    private func chooseModel(_ model: String) {
        self.model = model
        var preferences = modelPreferences
        preferences[provider.rawValue] = model
        savedModels = (try? JSONEncoder().encode(preferences)) ?? Data()
    }

    private var modelPreferences: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: savedModels)) ?? [:]
    }

    func storedKey(for provider: AIProvider, allowInteraction: Bool = false) throws -> String? {
        if let key = sessionKeys[provider] { return key }
        let key = try provider.key(allowInteraction: allowInteraction)
        sessionKeys[provider] = key
        return key
    }

    func preferredModel(for provider: AIProvider, in available: [String]) -> String {
        let preferred = modelPreferences[provider.rawValue]
        return preferred.flatMap { available.contains($0) ? $0 : nil }
            ?? provider.recommended(from: available) ?? ""
    }

    func applySettings(provider: AIProvider, key: String, previousKey: String, models: [String],
                       chosenModel: String?) throws {
        if key != previousKey { try saveKey(key, for: provider) }
        self.provider = provider
        hasKey = !key.isEmpty
        keyNeedsPermission = false
        model = preferredModel(for: provider, in: models)
        if let chosenModel, models.contains(chosenModel) { chooseModel(chosenModel) }
        checkedCredentials = true
        errors = []
        status = hasKey && models.isEmpty
            ? L.ai("No image editing models available.", "Нет доступных моделей редактирования фото.") : ""
    }

    private func saveKey(_ key: String, for provider: AIProvider) throws {
        try provider.saveKey(key)
        sessionKeys[provider] = key.isEmpty ? nil : key
    }

    func refreshModels() async {
        guard !loadingModels else { return }
        model = ""
        status = ""
        errors = []
        hasKey = false
        keyNeedsPermission = false
        loadingModels = true
        defer {
            loadingModels = false
            checkedCredentials = !Task.isCancelled
        }
        do {
            let provider = provider
            guard let key = try storedKey(for: provider) else { return }
            hasKey = true
            let available = try await AIService(provider: provider, key: key, session: session).models()
            model = preferredModel(for: provider, in: available)
            if available.isEmpty {
                status = L.ai("No image editing models available.", "Нет доступных моделей редактирования фото.")
            }
        } catch AIError.keychainPermission {
            keyNeedsPermission = true
        } catch {
            guard !Task.isCancelled else { return }
            status = L.ai("Could not load models.", "Не удалось загрузить модели.")
            errors = [error.localizedDescription]
        }
    }

    func run(in editor: Editor, photos: [URL], prompt: String) {
        guard let firstPhoto = photos.first, !prompt.isEmpty, !model.isEmpty,
              !editor.aiRunning, editor.progress == nil, !editor.movingToTrash,
              let key = sessionKeys[provider] else { return }
        let service = AIService(provider: provider, key: key, session: session)
        let model = model
        let prompts = [prompt] + history.filter { $0 != prompt }
        savedPrompts = (try? JSONEncoder().encode(Array(prompts.prefix(100)))) ?? Data()
        status = ""
        errors = []
        editor.aiProcessingPhoto = firstPhoto
        Task(priority: .utility) {
            defer { editor.aiProcessingPhoto = nil }
            for original in photos {
                if editor.aiProcessingPhoto != original { editor.aiProcessingPhoto = original }
                let source = editor.imageSource(for: original)
                let target = original.appendingPathExtension("ai")
                do {
                    try await Task.detached(priority: .utility) {
                        let input = source != original && !Imaging.isAIImage(source) ? original : source
                        let result = try await service.edit(input, model: model, prompt: prompt)
                        if FileManager.default.fileExists(atPath: target.path) {
                            guard Imaging.isAIImage(target) else { throw CocoaError(.fileWriteFileExists) }
                            try result.write(to: target, options: .atomic)
                        } else {
                            try result.write(to: target, options: .withoutOverwriting)
                        }
                    }.value
                    editor.setAIImage(for: original, available: true)
                } catch {
                    errors.append("\(original.lastPathComponent) — \(error.localizedDescription)")
                }
            }
        }
    }

    func reset(in editor: Editor, photos: [URL]) {
        guard !editor.aiRunning, editor.progress == nil, !editor.movingToTrash else { return }
        errors = []
        var removed = 0
        for original in photos {
            let target = editor.imageSource(for: original)
            guard target != original else { continue }
            do {
                guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { throw CocoaError(.fileWriteInvalidFileName) }
                try FileManager.default.removeItem(at: target)
                editor.setAIImage(for: original, available: false)
                removed += 1
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                editor.setAIImage(for: original, available: false)
            } catch {
                errors.append("\(original.lastPathComponent) — \(error.localizedDescription)")
            }
        }
        status = String(format: L.ai("AI versions removed: %d", "Удалено AI-версий: %d"), removed)
    }
}

struct AIInspector: View {
    @ObservedObject var editor: Editor
    @ObservedObject var ai: AIEditor
    @State private var settings = false
    @State private var pending: [URL] = []
    @State private var pendingPrompt = ""
    @State private var confirm = false
    @State private var confirmReset = false

    private enum ScrollTarget { case latestMessage }

    private var busy: Bool { editor.aiRunning || editor.movingToTrash }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(ai.provider.rawValue).font(.subheadline.weight(.medium))
                Spacer()
                Button { settings = true } label: { Image(systemName: "gearshape") }
                    .help(L.ai("AI settings", "Настройки AI"))
                    .accessibilityLabel(L.ai("AI settings", "Настройки AI"))
                    .disabled(busy || ai.loadingModels)
                if !busy, editor.progress == nil,
                   editor.selected.contains(where: { editor.imageSource(for: $0) != $0 }) {
                    Button {
                        pending = selection
                        confirmReset = true
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }.help(L.text(.reset)).accessibilityLabel(L.text(.reset))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            GeometryReader { geometry in
                VStack(alignment: .leading, spacing: 10) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            history {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo(ScrollTarget.latestMessage, anchor: .bottom)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    if ai.hasKey {
                        composer(compact: geometry.size.height < 330)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .task { if !ai.checkedCredentials && !ai.loadingModels && !editor.aiRunning { await ai.refreshModels() } }
        .sheet(isPresented: $settings) {
            AISettings(ai: ai) { settings = false }
        }
        .alert(String(format: L.ai("Process %d photos?", "Запустить обработку %d фото?"), pending.count), isPresented: $confirm) {
            Button(L.ai("Run", "Запустить")) { ai.run(in: editor, photos: pending, prompt: pendingPrompt) }
            Button(L.text(.cancel), role: .cancel) {}
        } message: {
            Text(String(format: L.ai("Selected photos will be sent to %@ for processing.", "Выбранные фото будут отправлены в %@ для обработки."), ai.provider.rawValue))
        }
        .alert(L.ai("Remove AI versions for selected photos?", "Удалить AI-версии выбранных фото?"), isPresented: $confirmReset) {
            Button(L.text(.reset), role: .destructive) { ai.reset(in: editor, photos: pending) }
            Button(L.text(.cancel), role: .cancel) {}
        }
    }

    @ViewBuilder
    private func history(scrollToLatest: @escaping () -> Void) -> some View {
        let example = L.aiExamplePrompt
        let messages = [example] + ai.history.reversed().filter { $0 != example }
        VStack(alignment: .leading, spacing: 10) {
            if ai.hasKey {
                LazyVStack(alignment: .trailing, spacing: 8) {
                    ForEach(messages, id: \.self) { text in
                        AIPromptMessage(text: text) {
                            ai.prompt = text
                            scrollToLatest()
                        }
                        .disabled(busy)
                    }
                }
            } else if !ai.loadingModels {
                Text(ai.keyNeedsPermission
                     ? L.ai("Open AI settings to unlock the saved key.", "Откройте настройки AI, чтобы получить доступ к сохранённому ключу.")
                     : L.ai("Add an API key in AI settings.", "Добавьте ключ API в настройках AI."))
                    .foregroundStyle(.secondary)
            }
            if ai.loadingModels { ProgressView().controlSize(.small) }
            if !ai.status.isEmpty { Text(ai.status).font(.caption) }
            if !ai.errors.isEmpty {
                DisclosureGroup(String(format: L.text(.failed), ai.errors.count)) {
                    ForEach(Array(ai.errors.enumerated()), id: \.offset) { _, error in
                        Text(error).font(.caption).textSelection(.enabled)
                    }
                }
            }
            Color.clear.frame(height: 0).id(ScrollTarget.latestMessage)
        }
    }

    private func composer(compact: Bool) -> some View {
        let prompt = ai.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            TextField(L.ai("How should the photos be edited?", "Как обработать фото?"), text: $ai.prompt, axis: .vertical)
                .lineLimit(compact ? 2...5 : 3...7)
                .disabled(busy)
            Button {
                pending = selection
                pendingPrompt = prompt
                confirm = true
            } label: {
                Label(L.ai("Run AI", "Запустить AI"), systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
                .disabled(busy || ai.loadingModels || ai.model.isEmpty || prompt.isEmpty || editor.selected.isEmpty)
#if GALLERY_PERFORMANCE_TEST
                .background(GalleryProbeAnchor(id: .runAI))
#endif
        }
    }

    private var selection: [URL] { editor.photos.filter(editor.selected.contains) }
}

private struct AIPromptMessage: View {
    let text: String
    let reuse: () -> Void
    @State private var hovering = false
    @State private var showsHint = false

    var body: some View {
        Button {
            hovering = false
            showsHint = false
            reuse()
        } label: {
            Text(text)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityHint(L.ai("Reuse prompt", "Повторить запрос"))
        .onHover { inside in
            hovering = inside
            if !inside { showsHint = false }
        }
        .task(id: hovering) {
            guard hovering else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            if hovering && !Task.isCancelled { showsHint = true }
        }
        .background(AIPromptHint(text: text, visible: showsHint).allowsHitTesting(false))
    }
}

private struct AIPromptHint: NSViewRepresentable {
    let text: String
    let visible: Bool

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        if visible { view.showHint(text) } else { view.hideHint() }
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.hideHint()
    }

    final class AnchorView: NSView {
        private var panel: NSPanel?

        func showHint(_ text: String) {
            guard panel == nil, let window, let screen = window.screen else { return }
            let content = NSHostingView(rootView:
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 300, alignment: .leading)
                    .padding(12)
                    .background(.regularMaterial, in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)
            )
            let size = content.fittingSize
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            let available = screen.visibleFrame
            let x = anchor.minX - size.width - 8
            let origin = CGPoint(
                x: min(max(x, available.minX), available.maxX - size.width),
                y: min(max(anchor.midY - size.height / 2, available.minY), available.maxY - size.height)
            )
            let hint = NSPanel(contentRect: CGRect(origin: origin, size: size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            hint.contentView = content
            hint.backgroundColor = .clear
            hint.isOpaque = false
            hint.hasShadow = true
            hint.ignoresMouseEvents = true
            hint.hidesOnDeactivate = true
            hint.setFrameOrigin(origin)
            window.addChildWindow(hint, ordered: .above)
            panel = hint
        }

        func hideHint() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { hideHint() }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}

private struct AISettings: View {
    @ObservedObject var ai: AIEditor
    let dismiss: () -> Void
    @State private var provider: AIProvider = .gemini
    @State private var key = ""
    @State private var savedKey = ""
    @State private var removeRequested = false
    @State private var validation: Validation?
    @State private var chosenModel: String?
    @State private var storageError = ""
    @State private var loaded = false
    @State private var keyNeedsPermission = false

    private struct Credentials: Equatable {
        let provider: AIProvider
        let key: String
    }

    private struct Validation {
        let credentials: Credentials
        let result: Result<[String], Error>
    }

    private var credentials: Credentials {
        Credentials(provider: provider, key: key.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        let input = credentials
        let result = validation?.credentials == input ? validation?.result : nil
        let models = result.flatMap { try? $0.get() }
        let canRemove = models != nil && !savedKey.isEmpty && input.key == savedKey
        let canApply = loaded && (models != nil || (input.key.isEmpty && (removeRequested || savedKey.isEmpty)))
        VStack(alignment: .leading, spacing: 14) {
            Text(L.ai("AI settings", "Настройки AI")).font(.headline)
            Picker(L.ai("Provider", "Провайдер"), selection: Binding(get: { provider }, set: { loadProvider($0) })) {
                ForEach(AIProvider.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if keyNeedsPermission {
                Button(L.ai("Unlock Saved Key", "Разрешить доступ к ключу")) {
                    loadProvider(provider, allowInteraction: true)
                }
            }
            TextField("API key", text: Binding(get: { key }, set: {
                key = $0
                removeRequested = false
                chosenModel = nil
                storageError = ""
            }))
            .font(.system(.body, design: .monospaced))
            if let models {
                if models.isEmpty {
                    Text(L.ai("No image editing models available.", "Нет доступных моделей редактирования фото."))
                        .foregroundStyle(.secondary)
                } else {
                    Picker(L.ai("Model", "Модель"), selection: Binding(
                        get: { chosenModel ?? ai.preferredModel(for: input.provider, in: models) },
                        set: { chosenModel = $0 }
                    )) {
                        ForEach(models, id: \.self) { Text($0).tag($0) }
                    }
                }
            } else if case .failure(let error)? = result {
                Text(L.ai("Could not verify the API key.", "Не удалось проверить ключ API.") + " " + error.localizedDescription)
                    .foregroundStyle(.red)
            } else if !input.key.isEmpty {
                ProgressView(L.ai("Checking key and loading models…", "Проверка ключа и загрузка моделей…"))
                    .controlSize(.small)
            }
            if !storageError.isEmpty { Text(storageError).foregroundStyle(.red) }
            HStack {
                if canRemove {
                    Button(L.ai("Remove key", "Удалить ключ"), role: .destructive) {
                        removeRequested = true
                        key = ""
                        chosenModel = nil
                    }
                }
                Spacer()
                Button(L.text(.cancel), role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button(L.ai("Done", "Готово")) {
                    do {
                        try ai.applySettings(provider: input.provider, key: input.key, previousKey: savedKey,
                                             models: models ?? [], chosenModel: chosenModel)
                        dismiss()
                    } catch {
                        storageError = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply)
            }
        }
        .padding(20)
        .frame(width: 430)
        .onAppear { loadProvider(ai.provider) }
        .task(id: input) {
            guard !input.key.isEmpty, validation?.credentials != input else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                let models = try await AIService(provider: input.provider, key: input.key).models()
                guard !Task.isCancelled, input == credentials else { return }
                validation = Validation(credentials: input, result: .success(models))
            } catch {
                guard !Task.isCancelled, input == credentials else { return }
                validation = Validation(credentials: input, result: .failure(error))
            }
        }
    }

    private func loadProvider(_ provider: AIProvider, allowInteraction: Bool = false) {
        self.provider = provider
        chosenModel = nil
        removeRequested = false
        validation = nil
        storageError = ""
        keyNeedsPermission = false
        savedKey = ""
        key = ""
        loaded = false
        do {
            savedKey = try ai.storedKey(for: provider, allowInteraction: allowInteraction) ?? ""
            key = savedKey
            loaded = true
        } catch AIError.keychainPermission {
            keyNeedsPermission = true
            storageError = AIError.keychainPermission.localizedDescription
        } catch {
            storageError = error.localizedDescription
        }
    }
}
