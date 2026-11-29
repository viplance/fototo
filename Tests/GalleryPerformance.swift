import AppKit
import SwiftUI

@MainActor
struct GalleryProbeAnchor: NSViewRepresentable {
    enum ID: Hashable { case thumbnail(URL), preview(URL), fullPreview(URL), aiSection, runAI }
    let id: ID
    private static var views: [ID: WeakView] = [:]

    private final class WeakView {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    static func view(for id: ID) -> NSView? { views[id]?.view }

    func makeNSView(context: Context) -> NSView { AnchorView() }
    func updateNSView(_ view: NSView, context: Context) { Self.views[id] = WeakView(view) }

    private final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

@main
@MainActor
enum GalleryPerformance {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await run()
                exit(EXIT_SUCCESS)
            } catch {
                FileHandle.standardError.write(Data("Gallery performance: \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
        app.run()
    }

    private static func run() async throws {
        guard CommandLine.arguments.count == 2 else { throw Failure("Provide a folder containing real photos.") }
        let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.copyItem(at: source, to: folder)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LocalAIResponse.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let editor = Editor()
        let ai = AIEditor(session: session)
        ai.configureTestProvider(.gemini)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1210, height: 760),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Fototo gallery regression test"
        window.contentView = NSHostingView(rootView: EditorView(editor: editor, ai: ai))
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        editor.load(folder)
        try await until("folder load", timeout: 15) { !editor.loading }
        guard editor.photos.count >= 4, editor.folderError == nil else {
            throw Failure("At least four readable photos are required.")
        }
        let photos = Array(editor.photos.prefix(4))
        try await until("first preview") { hasView(.preview(photos[0])) }
        try click(.aiSection, in: window)
        try await Task.sleep(for: .milliseconds(300))
        print("Folder: \(editor.photos.count) photos")

        let cycle = Array(photos.dropFirst()) + photos.prefix(1)
        try await measureClicks(cycle, in: window, editor: editor, label: "idle")
        for provider in AIProvider.allCases {
            ai.configureTestProvider(provider)
            let original = photos[0]
            let variant = original.appendingPathExtension("ai")
            let startingRevision = editor.photoRevision(for: original)
            try await until("Run AI button") { hasView(.runAI) }
            try click(.runAI, in: window)
            var runButton: NSButton?
            try await until("Run AI confirmation") {
                runButton = button(named: L.ai("Run", "Запустить"), in: window.attachedSheet?.contentView ?? NSApp.modalWindow?.contentView)
                return runButton != nil
            }
            runButton?.performClick(nil)
            try await until("processing animation") { editor.aiRunning && hasAnimation(in: window.contentView) }
            try await measureClicks(cycle + cycle, in: window, editor: editor,
                                    label: provider.rawValue, duringAI: true)
            try await until("AI result", timeout: 15) { !editor.aiRunning }
            guard ai.errors.isEmpty, editor.photoRevision(for: original) > startingRevision, Imaging.isAIImage(variant) else {
                throw Failure("AI result was not saved.")
            }
        }
    }

    private static func measureClicks(_ photos: [URL], in window: NSWindow, editor: Editor,
                                      label: String, duringAI: Bool = false) async throws {
        var clicks: [Double] = []
        var previews: [Double] = []
        var detailed: [Double] = []
        for photo in photos {
            let start = ProcessInfo.processInfo.systemUptime
            try click(.thumbnail(photo), in: window)
            try await until("thumbnail click") { editor.selected == [photo] }
            clicks.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            try await until("selected preview") { hasView(.preview(photo)) }
            previews.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            try await until("detailed preview") { hasView(.fullPreview(photo)) }
            detailed.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            if duringAI && !editor.aiRunning { throw Failure("AI finished before the click measurement.") }
        }
        print("\(label): clicks \(clicks.map(Int.init)) ms, first previews \(previews.map(Int.init)) ms, detailed \(detailed.map(Int.init)) ms")
        guard clicks.allSatisfy({ $0 < 150 }), previews.allSatisfy({ $0 < 150 }),
              detailed.allSatisfy({ $0 < 500 }) else {
            throw Failure("\(label) exceeded 150 ms click/first preview or 500 ms detailed preview budget.")
        }
    }

    private static func button(named title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { button(named: title, in: $0) }.first
    }

    private static func hasView(_ id: GalleryProbeAnchor.ID) -> Bool {
        GalleryProbeAnchor.view(for: id)?.window != nil
    }

    private static func hasAnimation(in view: NSView?) -> Bool {
        guard let view else { return false }
        return view.layer?.animation(forKey: "aiOpacityPulse") != nil
            || view.subviews.contains { hasAnimation(in: $0) }
    }

    private static func click(_ id: GalleryProbeAnchor.ID, in window: NSWindow) throws {
        guard let view = GalleryProbeAnchor.view(for: id), view.window === window else {
            throw Failure("Click target is unavailable.")
        }
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw Failure("Could not create mouse event.")
            }
            NSApp.postEvent(event, atStart: false)
        }
    }

    private static func until(_ operation: String, timeout: Double = 8, _ predicate: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !predicate() {
            if ProcessInfo.processInfo.systemUptime >= deadline { throw Failure("Timed out waiting for \(operation).") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}


private final class LocalAIResponse: URLProtocol, @unchecked Sendable {
    private var reply: DispatchWorkItem?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let respond = DispatchWorkItem { [weak self] in self?.sendResponse() }
        reply = respond
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5, execute: respond)
    }

    override func stopLoading() { reply?.cancel() }

    private func sendResponse() {
        guard let url = request.url, request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aFioAAAAASUVORK5CYII="
        let body: String
        switch url.host {
        case "api.openai.com":
            body = "{\"data\":[{\"b64_json\":\"\(png)\"}]}"
        case "generativelanguage.googleapis.com":
            body = "{\"candidates\":[{\"content\":{\"parts\":[{\"inlineData\":{\"data\":\"\(png)\"}}]}}]}"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
