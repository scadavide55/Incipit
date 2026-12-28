import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
            HistorySidebar(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            WritingView(model: model)
                .inspector(isPresented: $model.showInspector) {
                    SettingsInspector(settings: model.settings)
                        .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
                }
                .toolbar { toolbar }
        }
        .navigationTitle("")
        .frame(minWidth: 640, minHeight: 440)
        .task { model.start() }
        .onChange(of: model.settings.contextLimit) { model.contextLimitChanged() }
        .sheet(isPresented: Bindable(model.setup).isPresented) {
            SetupView(model: model)
        }
        .importProblemAlert(model, host: .main)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Pushes these actions to the right; the sidebar button stays on the left.
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible)
        } else {
            ToolbarItem { Spacer() }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                openWindow(id: LibraryView.windowID)
            } label: {
                Label("Library", systemImage: "books.vertical")
            }
            .help("Get and manage models")

            Toggle(isOn: $model.showPreview.animation(reduceMotion ? nil : .spring(duration: 0.3))) {
                Label("Markdown Preview", systemImage: "eye")
            }
            .help("Show the text formatted as Markdown")

            Menu {
                Button("Export as Plain Text…") { model.export(markdown: false) }
                Button("Export as Markdown…") { model.export(markdown: true) }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .disabled(model.isTextEmpty)
            .help("Save the text to a file")

            Toggle(isOn: $model.showInspector.animation(reduceMotion ? nil : .spring(duration: 0.3))) {
                Label("Settings", systemImage: "slider.horizontal.3")
            }
            .help("Show generation and text settings")
        }
    }
}

/// The text box and the bar under it.
struct WritingView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                EditorView(controller: model.editor,
                           font: model.settings.font.font(size: CGFloat(model.settings.textSize)))
                    .opacity(model.showPreview ? 0 : 1)
                    .accessibilityHidden(model.showPreview)
                if model.showPreview {
                    MarkdownPreview(text: model.editor.text,
                                    font: model.settings.font, size: model.settings.textSize)
                        .transition(.opacity)
                } else if model.isTextEmpty {
                    ExampleOpenings { model.useOpening($0) }
                        .transition(.opacity)
                }
            }
            BottomBar(model: model)
        }
        .background(Theme.paper)
    }
}
