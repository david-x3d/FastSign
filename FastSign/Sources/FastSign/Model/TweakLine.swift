import Foundation

/// Which tweak a build is about. Goes by the files inside, because the titles are wrong all the time.
enum TweakLine {
    /// The main tweaks, or "" if there aren't any. Small add-ons don't count, "YTVideoOverlay" is in nearly every
    /// YouTube build. Unless there's nothing else.
    ///
    /// This runs for every build, so it has its own quick way to look up names instead of asking TweakLibrary.
    static func of(tweaks: [String]? = nil, injected: [String]?, tweakIds: [String: String]? = nil, title: String? = nil) -> String {
        var main: [String] = [], addOn: TweakInfo?
        func add(_ name: String, isFile: Bool) {
            let key = Self.key(name)
            if let forks = TweakLibrary.forkIDsByFilename[key] {
                // Some forks have the same file name. The store knows which one it is. If it doesn't say, check the
                // title.
                let fork = tweakIds?[key].flatMap { forks.contains($0) ? $0 : nil } ?? named(in: title, of: forks) ?? "file:" + key
                if isFile || injected == nil, !main.contains(fork) { main.append(fork) }
            } else if let info = TweakLibrary.byKey[key] ?? TweakLibrary.byID[key] {
                if addOns.contains(info.id) {
                    if addOn.map({ info.rank < $0.rank }) ?? true { addOn = info }
                } else if !main.contains(info.id) { main.append(info.id) }
            }
        }
        for name in tweaks ?? [] { add(name, isFile: false) }
        for file in injected ?? [] { add(file, isFile: true) }
        if main.isEmpty { return addOn?.id ?? "" }
        return main.count == 1 ? main[0] : main.sorted().joined(separator: "+")
    }

    /// The one fork a title names, nil when it names none or several.
    private static func named(in title: String?, of forks: Set<String>) -> String? {
        guard let title else { return nil }
        let words = Set(title.split { !$0.isLetter && !$0.isNumber }.map { key(String($0)) })
        let found = forks.filter(words.contains)
        return found.count == 1 ? found.first : nil
    }

    /// The name at the end of a path, without ".dylib" or ".framework". Written like this because it has to be fast.
    private static func key(_ path: String) -> String {
        var name = path.utf8[...]
        if let slash = name.lastIndex(of: UInt8(ascii: "/")) { name = name[name.index(after: slash)...] }
        if let dot = name.lastIndex(of: UInt8(ascii: ".")) {
            let end = name[name.index(after: dot)...]
            if end.elementsEqual("dylib".utf8) || end.elementsEqual("framework".utf8) { name = name[..<dot] }
        }
        return String(unsafeUninitializedCapacity: name.count) { out in
            var n = 0
            for byte in name {
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"): out[n] = byte; n += 1
                case UInt8(ascii: "A")...UInt8(ascii: "Z"): out[n] = byte | 0x20; n += 1
                default: break
                }
            }
            return n
        }
    }

    /// What's worth remembering from all the files in an app: libraries, and frameworks we know.
    static func names(in paths: some Sequence<String>) -> [String] {
        var out = Set<String>()
        for path in paths {
            if path.hasSuffix(".dylib") {
                let name = (path as NSString).lastPathComponent
                if !name.hasPrefix("libswift") { out.insert(name) }
            } else if let end = path.range(of: ".framework/") {
                let name = (String(path[..<end.lowerBound]) as NSString).lastPathComponent
                let key = key(name)
                // Every Unity game has this one.
                if key != "unityframework", TweakLibrary.byKey[key] != nil { out.insert(name + ".framework") }
            }
        }
        return out.sorted()
    }

    /// The tweak's own source. Whatever's on there is what it's made for.
    static func isHome(_ source: URL?, of tweak: String) -> Bool {
        guard let source, let host = source.host()?.lowercased() else { return false }
        if homes[tweak] == host { return true }
        guard host == "github.com", let link = TweakLibrary.byID[tweak].flatMap({ URL(string: $0.link) }),
              link.host()?.lowercased() == host else { return false }
        let repo = link.pathComponents.dropFirst().prefix(2).map { $0.lowercased() }
        return repo.count == 2 && source.pathComponents.dropFirst().prefix(2).map { $0.lowercased() } == repo
    }

    private static let homes = ["ryukgram": "source.ryuksign.com"]

    /// Tweaks that come along with others, or go into any app.
    private static let addOns: Set<String> = [
        // Any app or game
        "satellajailed", "satella", "invsatella", "igamegod", "gamegodkit", "h5gg", "networkblocker", "ratebegone", "lottie",
        "egeuniversal", "nowesr", "killads", "stopreviews", "stopreviewpopup", "speedyads", "firebasecores",
        "accessibilityutilities", "autocachedelete", "cahighfps", "eqe", "colorboard", "oledkeyboard",
        "pleasedontstopthemusic", "uncappedavplayer",
        // YouTube and YouTube Music
        "ytvideooverlay", "youpip", "youtubedislikesreturn", "donteatmycontent", "ytabconfig", "youquality", "ytuhd", "ytweaks",
        "youchoosequality", "volumeboostyt", "yougetcaption", "gonerino", "lowcontrastmode", "youspeed", "ytholdforspeed",
        "youmute", "youloop", "nytmpremium", "noytpremium", "ytlocalqueue", "ytgifbar", "youslider", "ytclassicvideoquality",
        "youshare", "youtimestamp", "yticons", "ytvideoerroralert", "yougroupsettings", "youtubenativeshare", "isponsorblock",
        "ytmabconfig", "youmusicpip", "lastfmytmusic", "return-youtube-music-dislike",
        // Spotify
        "clover", "trueshuffle", "spotifyequalizerenhancer", "spotifyhifiunlocker", "spotifynoshortcuts", "playnextorplaylast",
        "playnextlast",
        // WhatsApp and WeChat
        "contactsync", "onlinenotify", "onnotify", "wasend", "waunlimitedsend", "watranslator", "wafonts", "walocationspoofer",
        "blockwaupdates",
        // X, Instagram, Telegram
        "twitternoads", "twitdate", "regramprofileanalyzer", "instaoled", "telegramscreenshotbypass", "iqkeepdeleted",
        // Discord and Reddit
        "discordscrolltotop", "discordnotrack", "getdatpfp", "flowercord", "redditundoscrollup", "redditcache", "redditautoscroll",
        "redditolddiscovery", "colorcomments", "tfdidthatsay",
    ]
}
