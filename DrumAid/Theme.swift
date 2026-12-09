import SwiftUI

/// Look of the app: dark charcoal with the colors you find around a drum kit.
///   maple wood (kick shell), bronze (cymbals), brass, chrome (hardware, hi-hat), creme drumheads (snare head).
enum Theme {
    // surfaces
    static let background = Color(red: 0.086, green: 0.090, blue: 0.098)      // charcoal
    static let surface    = Color(red: 0.137, green: 0.141, blue: 0.157)      // cards
    static let surface2   = Color(red: 0.180, green: 0.188, blue: 0.208)      // controls, empty cells
    static let separator  = Color(red: 0.235, green: 0.243, blue: 0.263)
    static let tabBar     = Color(red: 0.063, green: 0.066, blue: 0.075)

    // text
    static let cream  = Color(red: 0.945, green: 0.922, blue: 0.863)          // drumhead
    static let chrome = Color(red: 0.690, green: 0.710, blue: 0.745)          // secondary text, hardware

    // highlights
    static let bronze = Color(red: 0.820, green: 0.545, blue: 0.250)          // primary accent
    static let maple  = Color(red: 0.851, green: 0.627, blue: 0.396)          // lighter wood
    static let brass  = Color(red: 0.949, green: 0.761 , blue: 0.188)         // default flag color
    static let copper = Color(red: 0.722, green: 0.396, blue: 0.231)

    static var accent: Color { bronze }

    // drum lanes (Study grid)
    static func drumColor(_ cls: Int) -> Color {
        switch cls {
        case 0: return maple                                                    // kick: maple shell
        case 1: return cream                                                    // snare: creme head
        case 2: return copper                                                   // toms
        case 3: return chrome                                                   // hi-hat: chrome
        default: return brass                                                   // cymbals: brass
        }
    }
}

extension View {
    /// Card background used throughout the app.
    func themedCard() -> some View {
        self
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.separator, lineWidth: 0.5))
    }
}
