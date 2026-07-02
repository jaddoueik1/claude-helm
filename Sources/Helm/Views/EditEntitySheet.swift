import SwiftUI

/// Reusable "Edit…" dialog for renaming and setting the description of a
/// Space or Project. Used from the sidebar context menu and from each
/// detail view's header edit button. Visual chrome matches `NewSpaceSheet`.
struct EditEntitySheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let onSave: (String, String?) -> Void

    @State private var name: String
    @State private var description: String

    init(title: String, name: String, description: String?, onSave: @escaping (String, String?) -> Void) {
        self.title = title
        self.onSave = onSave
        _name = State(initialValue: name)
        _description = State(initialValue: description ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.bold())

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)

            Text("Description").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $description)
                .font(.body)
                .frame(minHeight: 100, maxHeight: 200)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                .scrollContentBackground(.hidden)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    onSave(name, description.isEmpty ? nil : description)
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
