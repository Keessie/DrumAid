import SwiftUI
import UniformTypeIdentifiers

/// Page 1 (home): your songs. Pick audio with the big plus; unprocessed songs are greyed with a Process button.
/// Tap a title to practice it, tap the chevron for the deeper options (re-process, exports, rename, delete).
struct FavouritesView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var store: SongStore
    @ObservedObject var engine: PlayerEngine
    @ObservedObject var processing: ProcessingQueue

    @State private var showImporter = false
    @State private var options: SongRef?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Favourites")
                    .font(.largeTitle.bold())
                    .padding([.horizontal, .top])
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(Theme.chrome)
                    .padding(.horizontal)
                    .padding(.bottom, 6)

                if store.songs.isEmpty {
                    emptyState
                } else {
                    list
                }
            }

            plusButton
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.audio],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { app.importFiles(urls) }
        }
        .sheet(item: $options) { ref in
            SongOptionsView(store: store, processing: processing, songID: ref.id)
                .environmentObject(app)
        }
    }

    private var summary: String {
        let processed = store.songs.filter { $0.isProcessed }.count
        let waiting = store.songs.count - processed
        return waiting == 0 ? "\(processed) song\(processed == 1 ? "" : "s")"
                            : "\(processed) processed, \(waiting) waiting"
    }

    // MARK: List

    private var list: some View {
        List {
            ForEach(store.songs) { song in
                row(song)
                    .listRowBackground(Theme.background)
                    .listRowSeparatorTint(Theme.separator)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            app.delete(song)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: 96)          // room for the plus button
        }
    }

    private func row(_ song: Song) -> some View {
        let isLoaded = engine.song?.id == song.id
        let status = processing.status(of: song.id)
        return HStack(spacing: 10) {
            Button {
                app.open(song)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isLoaded ? (engine.isPlaying ? "speaker.wave.2.fill" : "music.note") : "music.note")
                        .foregroundStyle(isLoaded ? Theme.accent : Theme.chrome)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.body)
                            .lineLimit(1)
                        Text(subtitle(song))
                            .font(.caption)
                            .foregroundStyle(Theme.chrome)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .opacity(song.isProcessed ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!song.isProcessed)

            trailing(song, status)

            Button {
                options = SongRef(id: song.id)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.chrome)
                    .frame(width: 32, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func trailing(_ song: Song, _ status: ProcessingStatus) -> some View {
        switch status {
        case .running(let p):
            HStack(spacing: 6) {
                Text("\(Int(p * 100))%")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.accent)
                Button {
                    processing.cancel(song.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.chrome)
                }
                .buttonStyle(.plain)
            }
        case .queued:
            HStack(spacing: 6) {
                Text("Queued")
                    .font(.caption)
                    .foregroundStyle(Theme.chrome)
                Button {
                    processing.cancel(song.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.chrome)
                }
                .buttonStyle(.plain)
            }
        case .idle:
            if !song.isProcessed {
                Button("Process") {
                    app.process(song)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private func subtitle(_ song: Song) -> String {
        if !song.isProcessed {
            return "\(timeString(song.duration))  ·  not processed"
        }
        var parts = [timeString(song.duration)]
        parts.append(song.detectedBeats == nil ? "beats not analyzed" : "\(song.meterLabel)  ·  \(Int(song.bpm.rounded())) BPM")
        if let hits = song.hitCount { parts.append("\(hits) hits") }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Plus button + empty state

    private var plusButton: some View {
        Button {
            showImporter = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.85))
                .frame(width: 64, height: 64)
                .background(Circle().fill(Theme.bronze))
                .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
        }
        .padding(.bottom, 22)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 44))
                .foregroundStyle(Theme.chrome)
            Text("No songs yet")
                .font(.headline)
            Text("Tap the plus to add an mp3.")
                .font(.subheadline)
                .foregroundStyle(Theme.chrome)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

func timeString(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    return String(format: "%ld:%02ld", s / 60, s % 60)
}
