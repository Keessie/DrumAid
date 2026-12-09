import SwiftUI

struct SongRef: Identifiable {
    let id: UUID
}

/// The deeper functions of a song (opened with the chevron in Favourites): re-processing, exports, rename, delete.
struct SongOptionsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var store: SongStore
    @ObservedObject var processing: ProcessingQueue
    let songID: UUID
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var midiURL: URL?
    @State private var confirmDelete = false

    private var song: Song? { store.songs.first(where: { $0.id == songID }) }

    var body: some View {
        NavigationStack {
            Group {
                if let song = song {
                    form(song)
                } else {
                    Text("This song no longer exists.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Song options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onAppear {
            if let song = song {
                title = song.title
                midiURL = app.makeMIDIFile(for: song)
            }
        }
    }

    private func form(_ song: Song) -> some View {
        let status = processing.status(of: song.id)
        let busyHere = status != .idle
        return Form {
            Section("Song") {
                TextField("Title", text: $title)
                    .onSubmit { app.rename(song, to: title) }
                LabeledContent("Length", value: timeString(song.duration))
                LabeledContent("Status", value: statusText(song, status))
                if song.isProcessed {
                    LabeledContent("Meter", value: song.detectedBeats == nil ? "manual grid" : "\(song.meterLabel), \(Int(song.bpm.rounded())) BPM")
                    LabeledContent("Drum hits", value: song.hitCount.map { "\($0)" } ?? "not transcribed")
                }
            }
            .listRowBackground(Theme.surface)

            Section {
                if !song.isProcessed {
                    Button("Process (stems, beats, transcription)") {
                        app.process(song)
                        dismiss()
                    }
                    .disabled(busyHere)
                } else {
                    Button(song.sourceFile == nil ? "Re-process (needs the source audio)" : "Re-process everything from the source audio") {
                        app.reprocess(song)
                        dismiss()
                    }
                    .disabled(busyHere || song.sourceFile == nil)
                    Button("Re-detect beats") { app.analyzeBeats(for: song) }
                        .disabled(busyHere || app.analyzingSongID != nil)
                    Button("Re-transcribe drums") { app.transcribe(song: song) }
                        .disabled(busyHere || app.transcribingSongID != nil)
                }
                if app.analyzingSongID == song.id { HStack { ProgressView(); Text("Analyzing beats...").font(.caption) } }
                if app.transcribingSongID == song.id {
                    HStack { ProgressView(value: app.transcriptionProgress); Text("\(Int(app.transcriptionProgress * 100))%").font(.caption) }
                }
                if let m = app.analysisMessage, app.analyzingSongID == nil { Text(m).font(.caption2).foregroundStyle(.secondary) }
                if let m = app.transcriptionMessage, app.transcribingSongID == nil { Text(m).font(.caption2).foregroundStyle(.secondary) }
            } header: {
                Text("Processing")
            } footer: {
                Text("Processing needs the app in the foreground. The original audio is deleted after processing (Settings > Keep source audio), so re-processing everything then needs the file to be imported again. Your notes stay in place.")
            }
            .listRowBackground(Theme.surface)

            if song.isProcessed {
                Section("Export") {
                    if let url = midiURL {
                        ShareLink(item: url) { Label("Drum MIDI (with tempo map)", systemImage: "music.note.list") }
                    } else {
                        Label("Drum MIDI (transcribe first)", systemImage: "music.note.list")
                            .foregroundStyle(.secondary)
                    }
                    ShareLink(item: app.notesText(for: song)) { Label("Practice notes (text)", systemImage: "flag") }
                    ForEach(song.stemFiles.keys.sorted(), id: \.self) { stem in
                        if let file = song.stemFiles[stem] {
                            ShareLink(item: store.folder(for: song.id).appendingPathComponent(file)) {
                                Label("Stem: \(stem)", systemImage: "waveform")
                            }
                        }
                    }
                }
                .listRowBackground(Theme.surface)
            }

            Section {
                Button("Delete song", role: .destructive) { confirmDelete = true }
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .confirmationDialog("Delete \"\(song.title)\" and all its files?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                app.delete(song)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func statusText(_ song: Song, _ status: ProcessingStatus) -> String {
        switch status {
        case .running(let p): return "processing \(Int(p * 100))%"
        case .queued: return "queued"
        case .idle: return song.isProcessed ? "processed" : "not processed"
        }
    }
}
