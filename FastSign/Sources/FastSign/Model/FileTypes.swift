import UniformTypeIdentifiers

/// The files FastSign opens.
enum FileTypes {
    static var ipa: UTType { UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .zip }
    /// Every type an .ipa can be here. Another signer can give .ipa files a type of its own, one that isn't Apple's, and
    /// then they all are that type on this iPhone.
    static var apps: [UTType] {
        appExtensions.sorted().reduce(into: [ipa]) { types, ext in
            for type in UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil) where !types.contains(type) { types.append(type) }
        }
    }
    /// Open IPA's picker. `.data` keeps every file pickable, whatever type it was given; reading it says if it's not an app.
    static var appPicker: [UTType] { apps + [.zip, .data] }
    static var mobileProvision: UTType { UTType(filenameExtension: "mobileprovision") ?? .data }
    /// Extensions opened from Files, the share sheet or a drop.
    static let appExtensions: Set<String> = ["ipa", "tipa"]
    static let certificateExtensions: Set<String> = ["zip", "p12", "pfx", "mobileprovision", "esigncert", "pem", "cer"]
}
