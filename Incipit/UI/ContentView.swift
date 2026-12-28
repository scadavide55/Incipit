import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            TextEditor(text: $model.text)
                .font(.system(size: 18, design: .serif))
            HStack {
                Button("Choose Model…") { model.chooseModel() }
                Text(model.status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.isGenerating {
                    Button("Stop") { model.stop() }.keyboardShortcut(.escape, modifiers: [])
                } else {
                    Button("Continue") { model.continueText() }.keyboardShortcut(.return)
                }
            }
        }
        .padding()
        .task { model.loadSavedModel() }
    }
}
