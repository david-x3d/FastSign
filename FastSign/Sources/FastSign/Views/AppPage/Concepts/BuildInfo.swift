import SwiftUI

/// What the app page knows about a build beyond the card's facts: its tweaks and extras, pre-flight warnings, and
/// the about text. Worked out once so every design below the build card reads the same thing.
struct BuildInfo {
    var tweaks: BuildTweaks
    var attention: [PreflightCheck]
    var about: AppDescription

    init(ctx: AppPageContext) {
        tweaks = ctx.tweaks(of: ctx.build)
        attention = ctx.attention
        about = ctx.about
        #if DEBUG
        applyMock(UserDefaults.standard.integer(forKey: "FSInfoMock"))
        #endif
    }

    #if DEBUG
    /// `-FSInfoMock 1` a heavy build (every slot filled), `2` a plain build (nothing at all).
    private mutating func applyMock(_ mock: Int) {
        switch mock {
        case 1:
            tweaks.premium = true
            tweaks.blocksAds = true
            tweaks.uploaderPopup = true
            tweaks.fixes = max(tweaks.fixes, 3)
            if attention.isEmpty {
                attention = [PreflightCheck(id: "mock.cert", label: "Certificate", value: "6 days", level: .warning,
                                            detail: "Your certificate expires in 6 days.")]
            }
            if (about.about ?? "").isEmpty {
                about.about = "Bringing you closer to the people and things you love. Share photos, videos and reels, message friends and follow the creators you care about."
                about.aboutSource = "From the App Store"
            }
            if (about.note ?? "").isEmpty {
                about.note = "RyukGram 2.1.0 on Instagram 459.1.0. Sign in with your normal account. Tweak settings are under the gear on your profile."
            }
        case 2:
            tweaks.shown = []
            tweaks.fixes = 0
            tweaks.premium = false
            tweaks.blocksAds = false
            tweaks.uploaderPopup = false
            attention = []
            about = AppDescription()
        default:
            break
        }
    }
    #endif
}

/// DEBUG `-FSInfoDesign 1|2|3`: three candidate designs for the space under the build card. Without the switch, and
/// in release, the page keeps the tweak fold.
enum BuildInfoDesign: Int {
    case one = 1, two, three

    static var chosen: BuildInfoDesign? {
        #if DEBUG
        return BuildInfoDesign(rawValue: UserDefaults.standard.integer(forKey: "FSInfoDesign"))
        #else
        return nil
        #endif
    }

    /// Designs that show the pre-flight warning themselves; the dock then leaves it out.
    var showsAttention: Bool {
        switch self {
        case .one: return BuildInfoOne.showsAttention
        case .two: return BuildInfoTwo.showsAttention
        case .three: return BuildInfoThree.showsAttention
        }
    }
}
