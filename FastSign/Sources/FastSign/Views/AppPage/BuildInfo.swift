import SwiftUI

/// What the app page knows about a build beyond the card's facts: its tweaks and extras, pre-flight warnings, and
/// the about text. Worked out once so the sections below the build card read the same thing.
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
    /// `-FSInfoMock` states under the build card, replacing whatever the build carried so each state reads the
    /// same on every app:
    ///   1 heavy: four named tweaks, every extra, a warning and the about text
    ///   2 empty: nothing below the card
    ///   3 four named tweaks
    ///   4 one named tweak, full width
    ///   5 long tweak names
    ///   6 name-only tweaks, including a long name
    ///   7 extras only
    ///   8 warning only
    private mutating func applyMock(_ mock: Int) {
        guard (1...8).contains(mock) else { return }
        // Start clean so an app's own facts cannot make one mock state differ from another.
        tweaks.shown = []
        tweaks.fixes = 0
        tweaks.premium = false
        tweaks.blocksAds = false
        tweaks.uploaderPopup = false
        attention = []
        about = AppDescription()

        switch mock {
        case 1:
            tweaks.shown = BuildInfoMock.entries(["rocket", "bhtwitter", "ytlite", "youtubedislikesreturn"])
            tweaks.premium = true
            tweaks.blocksAds = true
            tweaks.uploaderPopup = true
            tweaks.fixes = 3
            attention = [BuildInfoMock.warning]
            about = AppDescription(about: BuildInfoMock.about, aboutSource: "From the App Store",
                                   note: BuildInfoMock.note)
        case 2:
            break
        case 3:
            tweaks.shown = BuildInfoMock.entries(["rocket", "bhtwitter", "ytlite", "youtubedislikesreturn"])
        case 4:
            tweaks.shown = BuildInfoMock.entries(["rocket"])
        case 5:
            tweaks.shown = BuildInfoMock.entries(["return-youtube-music-dislike", "kleinanzeigenshareurlonly",
                                                  "spotifyequalizerenhancer", "youtubedislikesreturn"])
        case 6:
            tweaks.shown = BuildInfoMock.entries(["miyou", "networkblocker", "twitternoads",
                                                  "deerhunteriosgodscomjailed"])
        case 7:
            tweaks.premium = true
            tweaks.blocksAds = true
            tweaks.uploaderPopup = true
            tweaks.fixes = 3
        case 8:
            attention = [BuildInfoMock.warning]
        default:
            break
        }
    }

    private enum BuildInfoMock {
        static func entries(_ ids: [String]) -> [TweakInfo] {
            ids.compactMap { id in TweakLibrary.entries.first { $0.id == id } }
        }

        static let warning = PreflightCheck(id: "mock.cert", label: "Certificate", value: "6 days", level: .warning,
                                            detail: "Your certificate expires in 6 days.")
        static let about = "Bringing you closer to the people and things you love. Share photos, videos and reels, message friends and follow the creators you care about."
        static let note = "RyukGram 2.1.0 on Instagram 459.1.0. Sign in with your normal account. Tweak settings are under the gear on your profile."
    }
    #endif
}
