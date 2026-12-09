import SwiftUI

/// What the note editor is editing: a bar for a new note, or an existing note.
struct NoteTarget: Identifiable, Equatable {
    let id = UUID()
    let barIndex: Int
    let noteID: UUID?
}

/// Inline editor for practice notes (shown in the Player and the Study tab, driven by AppModel.noteTarget).
/// Pick a preset for a one-tap coloured note, or type your own text and choose any of the flag colors.
struct NoteEditorPanel: View {
    @ObservedObject var engine: PlayerEngine
    let target: NoteTarget
    let onClose: () -> Void

    @State private var text = ""
    @State private var barIndex = 0
    @State private var colorName = FlagColor.yellow.rawValue
    @FocusState private var focused: Bool

    private var color: Color { FlagColor.color(named: colorName) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "flag.fill")
                    .foregroundStyle(color)
                Text(target.noteID == nil ? "New note" : "Edit note")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Stepper(value: $barIndex, in: 0...max(engine.bars.count - 1, 0)) {
                    Text("Bar \(engine.barNumber(forIndex: barIndex))")
                        .font(.subheadline.monospacedDigit())
                }
                .fixedSize()
            }

            TextField("Fill, break, accent ...", text: $text, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
                .focused($focused)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(NotePreset.all) { preset in
                        Button {
                            text = text.isEmpty ? preset.text : text + ", " + preset.text
                            colorName = preset.color.rawValue
                        } label: {
                            Text(preset.text)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.black.opacity(0.85))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(preset.color.color))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("Color")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(FlagColor.allCases) { option in
                    Button {
                        colorName = option.rawValue
                    } label: {
                        Circle()
                            .fill(option.color)
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .stroke(Theme.cream, lineWidth: colorName == option.rawValue ? 2.5 : 0)
                                    .padding(-3)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            HStack {
                if let id = target.noteID {
                    Button("Delete", role: .destructive) {
                        engine.deleteNote(id)
                        onClose()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Button("Cancel") { onClose() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Save") {
                    if let id = target.noteID {
                        engine.updateNote(id, text: text, barIndex: barIndex, colorName: colorName)
                    } else {
                        engine.addNote(text, atBarIndex: barIndex, colorName: colorName)
                    }
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .tint(color)
                .foregroundStyle(Color.black.opacity(0.85))
                .controlSize(.small)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(0.5), lineWidth: 1))
        .onAppear {
            barIndex = target.barIndex
            if let id = target.noteID, let note = engine.notes.first(where: { $0.id == id }) {
                text = note.text
                colorName = note.colorName ?? UserDefaults.standard.string(forKey: AppSettings.flagColorKey) ?? "yellow"
            } else {
                colorName = UserDefaults.standard.string(forKey: AppSettings.flagColorKey) ?? "yellow"
            }
            focused = true
        }
    }
}
