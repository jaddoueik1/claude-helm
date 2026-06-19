import SwiftUI
import HelmCore

struct NewSpaceSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var symbol = "folder"

    private let symbols = ["folder", "briefcase", "house", "flask", "hammer", "building.2", "star", "bolt", "person.2", "globe"]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Space").font(.title2.bold())

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)

            Text("Icon").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 10) {
                ForEach(symbols, id: \.self) { sym in
                    Image(systemName: sym)
                        .font(.title3)
                        .frame(width: 36, height: 36)
                        .background(symbol == sym ? Color.accentColor.opacity(0.25) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .onTapGesture { symbol = sym }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    guard !trimmed.isEmpty else { return }
                    app.workspace.addSpace(name: trimmed, symbol: symbol)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(Theme.bg)
    }
}
