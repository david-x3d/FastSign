// The text a source comes with. What's about the app goes to the app, what's about a version stays with that build.

import Foundation

func descriptionChecks() {
    let footer = "\n\nFastSign is operated by Example Co.\nThe easy way to sideload: https://example.com/\n\n"
        + "Get pinged when any of your tweaks update. Free on Discord:\nhttps://discord.gg/abc123"
    let source = """
    {"name": "Notes Repo", "apps": [
      {"name": "Chat", "bundleIdentifier": "com.example.chat", "subtitle": "  Chat with friends  ",
       "localizedDescription": "A longer description.",
       "versions": [{"version": "2.0", "downloadURL": "https://x/chat.ipa",
                     "localizedDescription": "Adds dark mode \\u2014 finally.\\nThanks to @maker, see https://t.me/x"}]},
      {"name": "Player", "bundleIdentifier": "com.example.player",
       "localizedDescription": "A free media player for your own server.\\n\\nMore detail here.\(footer.replacingOccurrences(of: "\n", with: "\\n"))",
       "versions": [{"version": "1.0", "downloadURL": "https://x/player.ipa",
                     "localizedDescription": "A free media player for your own server."}]},
      {"name": "Bare", "bundleIdentifier": "com.example.bare", "downloadURL": "https://x/bare.ipa", "version": "1"}
    ]}
    """
    guard let parsed = try? SourceParse.parse(Data(source.utf8), sourceURL: URL(string: "https://notes.example/repo.json")!,
                                              sourceID: "notes") else {
        check(false, "descriptions: source parses")
        return
    }
    let chat = parsed.builds.first { $0.bundleID == "com.example.chat" }
    check(chat?.about == "Chat with friends", "descriptions: the subtitle is the about: \(chat?.about ?? "nil")")
    check(chat?.note == "Adds dark mode - finally.\nThanks to maker, see", "descriptions: links, @ and long dashes go: \(chat?.note ?? "nil")")
    let player = parsed.builds.first { $0.bundleID == "com.example.player" }
    check(player?.about == "A free media player for your own server.", "descriptions: else the first paragraph: \(player?.about ?? "nil")")
    check(player?.note == nil, "descriptions: notes that repeat the about are dropped")
    let bare = parsed.builds.first { $0.bundleID == "com.example.bare" }
    check(bare?.about == nil && bare?.note == nil, "descriptions: none given, none made up")

    let cleaned = SourceNotes.clean("Adds widgets." + footer)
    check(cleaned == "Adds widgets.", "descriptions: FastSign's own footers go: \(cleaned.debugDescription)")
    check(SourceNotes.clean("Line one\n\n\n\nLine two \u{200B}\u{1F525}") == "Line one\n\nLine two", "descriptions: blank runs, invisible characters and emoji")
    let advice = SourceNotes.clean("Patched.\n\u{26A0} Use Sparkle No Plugins build if you use SideStore/AltStore/Sideloadly\nWidget support. Does not work with sidestore!! Opens as TwitchMods.")
    check(advice == "Patched.\nWidget support. Opens as TwitchMods.", "descriptions: Apple ID signer advice goes: \(advice.debugDescription)")
    let long = String(repeating: "A sentence that goes on. ", count: 40)
    let note = SourceNotes.note(long) ?? ""
    check(note.count <= SourceNotes.noteLimit && note.hasSuffix("."), "descriptions: notes cut at a sentence: \(note.count)")
    let words = SourceNotes.clip(String(repeating: "word ", count: 100), 50)
    check(words.count <= 50 && words.hasSuffix("\u{2026}") && !words.hasSuffix(" \u{2026}"), "descriptions: else at a word: \(words)")
    check(!(chat?.note ?? "").contains("\u{2014}"), "descriptions: no long dashes left")
    let md = SourceNotes.note("## What's new\n\n- **Faster** start, see [the notes](https://example.com/n)\n* `Dark` mode fixed\n# 3.0.1") ?? ""
    check(md == "What's new\n\n\u{2022} Faster start, see the notes\n\u{2022} Dark mode fixed\n3.0.1", "descriptions: Markdown marks removed: \(md)")
}
