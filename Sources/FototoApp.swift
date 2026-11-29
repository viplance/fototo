import SwiftUI

@main
struct FototoApp: App {
    @StateObject private var editor = Editor()
    @State private var showsPrivacy = false
    private static let supportURL = URL(string: "https://e-notix.com/contact.html")!

    var body: some Scene {
        Window("Fototo", id: "editor") {
            EditorView(editor: editor)
                .environment(\.layoutDirection, L.rtl ? .rightToLeft : .leftToRight)
                .sheet(isPresented: $showsPrivacy) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L.text(.privacyPolicy)).font(.headline)
                        if let url = Bundle.main.url(forResource: "Fototo-Privacy", withExtension: "txt"),
                           let policy = try? String(contentsOf: url, encoding: .utf8) {
                            ScrollView {
                                Text(policy).frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }.environment(\.layoutDirection, .leftToRight)
                        }
                        HStack {
                            Link(L.text(.support), destination: Self.supportURL)
                            Spacer()
                            Button("OK") { showsPrivacy = false }.keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(22)
                    .frame(width: 550, height: 430)
                    .environment(\.layoutDirection, L.rtl ? .rightToLeft : .leftToRight)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .help) {
                Button(L.text(.privacyPolicy)) { showsPrivacy = true }
                    .disabled(editor.progress != nil)
                Link(L.text(.support), destination: Self.supportURL)
                    .disabled(editor.progress != nil)
            }
            CommandGroup(replacing: .newItem) {
                Button(L.text(.open)) { editor.openFolder() }.keyboardShortcut("o")
                    .disabled(editor.progress != nil)
            }
            CommandGroup(after: .pasteboard) {
                Button(L.text(.moveToTrash)) { editor.moveSelectionToTrash() }
                    .disabled(!editor.canMoveToTrash)
                Button(L.text(.selectAll)) { editor.all() }.keyboardShortcut("a")
                    .disabled(editor.photos.isEmpty || editor.progress != nil)
                Button(L.text(.clear)) { editor.clear() }.keyboardShortcut(.escape, modifiers: [])
                    .disabled(editor.selected.isEmpty || editor.progress != nil)
                Button(L.text(.previous)) { editor.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(editor.photos.isEmpty || editor.progress != nil)
                Button(L.text(.next)) { editor.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(editor.photos.isEmpty || editor.progress != nil)
            }
        }
    }
}
