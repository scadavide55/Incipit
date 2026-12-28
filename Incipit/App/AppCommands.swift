import SwiftUI

struct AppCommands: Commands {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Text") { model.newText() }
                .keyboardShortcut("n")
            Button("Add Model from Disk…") { model.chooseModel() }
                .keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Export as Plain Text…") { model.export(markdown: false) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.isTextEmpty)
            Button("Export as Markdown…") { model.export(markdown: true) }
                .disabled(model.isTextEmpty)
        }
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            Toggle("Markdown Preview", isOn: $model.showPreview)
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Toggle("Settings Inspector", isOn: $model.showInspector)
                .keyboardShortcut("i", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .help) {
            Button("Setup Guide") {
                openWindow(id: "main")
                model.setup.present()
            }
        }
        CommandMenu("Writing") {
            Button("Continue") {
                model.showPreview = false
                model.continueText()
            }
            .keyboardShortcut(.return)
            .disabled(!model.canContinue)
            Button("Stop") { model.stop() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!model.isGenerating)
            Divider()
            Button("Undo Last Generation") { model.undoGeneration() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!model.canUndoGeneration || model.isGenerating)
            Button("Retry") { model.retry() }
                .keyboardShortcut("r")
                .disabled(!model.canUndoGeneration || model.isGenerating || !model.isReady)
        }
    }
}
