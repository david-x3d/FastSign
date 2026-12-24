// Build notes and what the app page says the app is.

import Foundation

func appsChecks(_ check: (Bool, @autoclosure () -> String) -> Void) {
    let decoder = JSONDecoder()
    func row(_ json: String) -> FeedRow? { try? decoder.decode(FeedRow.self, from: Data(json.utf8)) }

    let noted = row(#"{"id":"aa0000000001","bundleID":"com.example.chat","ipa":"https://x/a.ipa","desc":"• No ads\n1. Open Settings"}"#)
    let build = noted.flatMap { FeedParse.build(from: $0, hostedBase: nil) }
    check(build?.note == "\u{2022} No ads\n1. Open Settings", "desc becomes the build's note: \(build?.note ?? "nil")")
    let quiet = row(#"{"id":"aa0000000002","bundleID":"com.example.chat","ipa":"https://x/b.ipa","desc":""}"#)
    check(quiet.flatMap { FeedParse.build(from: $0, hostedBase: nil) }?.note == nil, "an empty desc is no note")

    let store = FeedAppLine(app: "com.example.chat", about: "Chat with friends.", aboutSource: "appstore", storeID: 123,
                            genre: "Social Networking", seller: "Chat Inc.", country: nil)
    func sourceBuild(_ about: String?) -> CatalogueBuild {
        CatalogueBuild(rawName: "Chat", bundleID: "com.example.chat", developer: "", version: "1", date: "", size: nil,
                       minOS: nil, iconURL: nil, downloadURL: URL(string: "https://x/\(UUID().uuidString).ipa")!,
                       sourceName: "Repo", sourceURL: nil, appURL: nil, pickNote: nil, about: about)
    }
    let fromStore = AppAbout.resolve(line: store, builds: [sourceBuild("A repo's words.")])
    check(fromStore?.text == "Chat with friends." && fromStore?.fromAppStore == true, "the feed's about wins")
    check(fromStore?.sourceLabel == "From the App Store", "store text is attributed")
    check(fromStore?.storeURL?.absoluteString == "https://apps.apple.com/app/id123", "and links to the store")
    let fromBuilds = AppAbout.resolve(line: FeedAppLine(app: "x", storeID: 9), builds: [sourceBuild(nil), sourceBuild("A repo's words.")])
    check(fromBuilds?.text == "A repo's words." && fromBuilds?.sourceLabel == nil && fromBuilds?.storeID == 9,
          "else a source's own words, unattributed, with the store facts kept")
    let buildText = AppAbout.resolve(line: FeedAppLine(app: "x", about: "From builds.", aboutSource: "build"), builds: [])
    check(buildText?.fromAppStore == false && buildText?.sourceLabel == nil, "text from builds is not the App Store's")
    check(AppAbout.resolve(line: nil, builds: [sourceBuild(nil)]) == nil, "nothing to say: nil")
}
