import SwiftUI

/// Root view: a four-icon bar at the top, the selected page, and the playback dock for the Player and Study pages.
/// Pages read their state from objects owned by AppModel, so processing and playback keep going while you switch tabs.
struct ContentView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TopTabBar(selection: $app.tab, processing: app.processing, engine: app.engine)
            Rectangle().fill(Theme.separator).frame(height: 0.5)
            Group {
                switch app.tab {
                case .favourites:
                    FavouritesView(store: app.store, engine: app.engine, processing: app.processing)
                case .player:
                    PlayerView(engine: app.engine)
                case .study:
                    StudyView(engine: app.engine)
                case .settings:
                    SettingsView(store: app.store, processing: app.processing)
                }
            }
            .frame(maxWidth: app.tab == .study ? .infinity : 760)      // Favourites, Player, Settings stay phone-like on an iPad
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            DockHost(engine: app.engine, tab: app.tab)
                .frame(maxWidth: 760)                                  // the playback dock too
        }
        .foregroundStyle(Theme.cream)
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }
}

struct TopTabBar: View {
    @Binding var selection: AppTab
    @ObservedObject var processing: ProcessingQueue
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                Button {
                    selection = tab
                } label: {
                    VStack(spacing: 2) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 22))
                                .frame(height: 26)
                            if let color = badgeColor(for: tab) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 9, height: 9)
                                    .offset(x: 6, y: -2)
                            }
                        }
                        Text(tab.title)
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(selection == tab ? Theme.accent : Theme.chrome)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Theme.tabBar)
    }

    /// Dot on Favourites while something is being processed, green dot on Player while playing.
    private func badgeColor(for tab: AppTab) -> Color? {
        switch tab {
        case .favourites: return processing.runningID != nil ? Theme.brass : nil
        case .player: return engine.isPlaying ? .green : nil
        default: return nil
        }
    }
}
