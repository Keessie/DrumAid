import SwiftUI

/// Selectable color for note flags. Raw values are stored in notes.json and settings, so they must not change.
enum FlagColor: String, CaseIterable, Identifiable {
    case yellow, orange, red, pink, purple, blue, green

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .yellow: return Theme.brass
        case .orange: return Color(red: 0.93, green: 0.55, blue: 0.20)
        case .red: return Color(red: 0.85, green: 0.30, blue: 0.27)
        case .pink: return Color(red: 0.90, green: 0.45, blue: 0.62)
        case .purple: return Color(red: 0.65, green: 0.46, blue: 0.85)
        case .blue: return Color(red: 0.36, green: 0.60, blue: 0.90)
        case .green: return Color(red: 0.36, green: 0.75, blue: 0.52)
        }
    }

    static func color(named name: String?) -> Color {
        (name.flatMap { FlagColor(rawValue: $0) } ?? .yellow).color
    }
}

/// Quick notes: a tap on a preset adds a flag at the current bar with its own color.
struct NotePreset: Identifiable {
    let id: String
    let text: String
    let color: FlagColor

    static let all: [NotePreset] = [
        NotePreset(id: "fill", text: "Fill", color: .red),
        NotePreset(id: "break", text: "Break", color: .purple),
        NotePreset(id: "stop", text: "Stop", color: .pink),
        NotePreset(id: "crash", text: "Crash", color: .orange),
        NotePreset(id: "half", text: "Half-time", color: .blue),
        NotePreset(id: "tempo", text: "Tempo change", color: .green),
        NotePreset(id: "section", text: "Section", color: .yellow)
    ]
}
