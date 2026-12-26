import UniformTypeIdentifiers

/// The files FastSign opens.
enum FileTypes {
    static var ipa: UTType { UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .zip }
    /// What an .ipa can be on this iPhone. Other signers sometimes make up their own type, and then all of them are
    /// that.
    static var apps: [UTType] {
        appExtensions.sorted().reduce(into: [ipa]) { types, ext in
            for type in UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil) where !types.contains(type) { types.append(type) }
        }
    }
    /// For Open IPA. Lets you pick anything, because we can't trust the type. If it isn't an app we'll notice.
    static var appPicker: [UTType] { apps + [.zip, .data] }
    static var mobileProvision: UTType { UTType(filenameExtension: "mobileprovision") ?? .data }
    /// Extensions opened from Files, the share sheet or a drop.
    static let appExtensions: Set<String> = ["ipa", "tipa"]
    static let certificateExtensions: Set<String> = ["zip", "p12", "pfx", "mobileprovision", "esigncert", "pem", "cer"]
}
