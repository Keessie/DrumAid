import SwiftUI

@main
struct DrumAidApp: App {
    @StateObject private var model = AppModel()

    init() {
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
