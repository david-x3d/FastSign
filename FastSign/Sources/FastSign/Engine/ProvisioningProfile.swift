import Foundation

/// A decoded .mobileprovision (the plist inside the CMS envelope). Immutable.
struct ProvisioningProfile: @unchecked Sendable {
    let raw: Data
    let name: String
    let uuid: String
    let teamID: String
    let teamName: String
    let entitlements: [String: Any]
    let applicationIdentifier: String       // "TEAM.*" or "TEAM.app.x.y"
    let devices: [String]
    let provisionsAllDevices: Bool
    let getTaskAllow: Bool
    let expiration: Date
    let developerCertificates: [Data]
    let platforms: [String]                 // "iOS", "xrOS", "OSX"...; empty in very old profiles

    enum ParseError: Error { case notAProfile }

    init(data: Data) throws {
        raw = data
        guard let content = ZS.cmsContent(data) ?? Self.scanPlist(data),
              let dict = (try? PropertyListSerialization.propertyList(from: content, format: nil)) as? [String: Any]
        else { throw ParseError.notAProfile }
        name = dict["Name"] as? String ?? ""
        uuid = dict["UUID"] as? String ?? ""
        teamID = (dict["TeamIdentifier"] as? [String])?.first ?? ""
        teamName = dict["TeamName"] as? String ?? ""
        entitlements = dict["Entitlements"] as? [String: Any] ?? [:]
        applicationIdentifier = entitlements["application-identifier"] as? String ?? ""
        devices = dict["ProvisionedDevices"] as? [String] ?? []
        provisionsAllDevices = dict["ProvisionsAllDevices"] as? Bool ?? false
        getTaskAllow = entitlements["get-task-allow"] as? Bool ?? false
        expiration = dict["ExpirationDate"] as? Date ?? .distantPast
        developerCertificates = dict["DeveloperCertificates"] as? [Data] ?? []
        platforms = dict["Platform"] as? [String] ?? []
        if teamID.isEmpty { throw ParseError.notAProfile }
    }

    /// Fallback when the CMS can't be parsed: the plist is stored unencrypted inside.
    private static func scanPlist(_ data: Data) -> Data? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }

    /// Lists devices (development or ad hoc), so apps signed with it run only with Developer Mode on.
    var needsDeveloperMode: Bool { !provisionsAllDevices && !devices.isEmpty }

    /// ProvisionsAllDevices = enterprise; devices + get-task-allow = development; devices only = ad hoc;
    /// neither = App Store.
    func kind(leafCommonName commonName: String) -> Certificate.Kind {
        if provisionsAllDevices { return .enterprise }
        if !devices.isEmpty {
            // Cross-check with the leaf: a development profile must carry a development cert.
            let devCert = commonName.hasPrefix("Apple Development") || commonName.hasPrefix("iPhone Developer")
            if getTaskAllow { return devCert || commonName.isEmpty ? .development : .unknown }
            return .adHoc
        }
        return .appStore
    }

    var isWildcard: Bool { applicationIdentifier.hasSuffix("*") }

    /// Bundle ID part of the explicit App ID ("app.x.y"), nil for wildcard profiles.
    var explicitBundleID: String? {
        guard !isWildcard, applicationIdentifier.hasPrefix(teamID + ".") else { return nil }
        return String(applicationIdentifier.dropFirst(teamID.count + 1))
    }

    var appGroups: [String] { entitlements["com.apple.security.application-groups"] as? [String] ?? [] }

    func contains(certificateDER der: Data) -> Bool { developerCertificates.contains(der) }

    /// FastSign's own profile (we were installed with it), when present.
    static let own: ProvisioningProfile? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? ProvisioningProfile(data: data)
    }()

    /// true / false when we can tell, nil when we can't.
    func includesThisDevice() -> Bool? { DeviceContext.current.includes(self) }

    /// Profiles for iPhone: no Platform key (old profiles) or one that lists iOS.
    var isForIOS: Bool { platforms.isEmpty || platforms.contains("iOS") }
}

/// What FastSign knows about this iPhone's UDID without private APIs. Injectable for tests.
///
/// iOS ran FastSign, so this iPhone is in FastSign's own embedded profile; and installd checks the device list at
/// install time, so it is also in every profile that has installed an app here. The intersection of those lists
/// holds this iPhone's UDID; when it is down to one, that's the UDID.
struct DeviceContext: Sendable, Equatable {
    /// UDIDs this iPhone could be (upper case), nil when nothing is known.
    var ownDevices: [String]?

    static var current: DeviceContext {
        let own = ProvisioningProfile.own.flatMap { $0.provisionsAllDevices ? nil : $0.devices }
        return resolve(own: own, confirmed: confirmedLists())
    }
    static let unknown = DeviceContext(ownDevices: nil)

    /// Intersects FastSign's own list with the lists of profiles that installed apps. A list that would leave nothing
    /// (a wrong record) is ignored.
    static func resolve(own: [String]?, confirmed: [[String]]) -> DeviceContext {
        var candidates: Set<String>? = own.map { Set($0.map { $0.uppercased() }) }
        for list in confirmed where !list.isEmpty {
            let listed = Set(list.map { $0.uppercased() })
            let next = candidates.map { $0.intersection(listed) } ?? listed
            if !next.isEmpty { candidates = next }
        }
        guard let candidates, !candidates.isEmpty else { return .unknown }
        return DeviceContext(ownDevices: candidates.sorted())
    }

    /// The UDID when it is certain (one candidate). Only then can the UI offer "Copy iPhone ID".
    var udid: String? { ownDevices?.count == 1 ? ownDevices?[0] : nil }

    /// true / false when we can tell, nil when we can't. UDIDs compare case-insensitively (old 40-hex ones are
    /// lower case in profiles).
    func includes(_ profile: ProvisioningProfile) -> Bool? {
        if profile.provisionsAllDevices { return true }
        guard let own = ownDevices, !own.isEmpty else { return nil }
        let theirs = Set(profile.devices.map { $0.uppercased() })
        if let udid { return theirs.contains(udid.uppercased()) }
        // Several candidates; this iPhone is one of them.
        let mine = Set(own.map { $0.uppercased() })
        if mine.isSubset(of: theirs) { return true }
        if mine.isDisjoint(with: theirs) { return false }
        return nil
    }

    // MARK: - Learning from installs

    private static let confirmedKey = "device.confirmedProfileDevices"

    static func confirmedLists() -> [[String]] {
        UserDefaults.standard.array(forKey: confirmedKey) as? [[String]] ?? []
    }

    /// Call when iOS has confirmed an install (the app answers, or its version changed), never on an assumed one.
    /// Profiles for all devices teach nothing.
    static func recordInstall(with profile: ProvisioningProfile) {
        guard !profile.provisionsAllDevices, !profile.devices.isEmpty else { return }
        let list = profile.devices.map { $0.uppercased() }.sorted()
        var all = confirmedLists()
        guard !all.contains(list) else { return }
        all.append(list)
        UserDefaults.standard.set(Array(all.suffix(16)), forKey: confirmedKey)
    }
}

/// Plist helpers for entitlements.
enum Entitlements {
    /// Apple-style wildcard: "*" alone, or a trailing ".*" / "*" prefix match.
    static func matches(pattern: String, value: String) -> Bool {
        if pattern == "*" || pattern == value { return true }
        if pattern.hasSuffix("*") { return value.hasPrefix(String(pattern.dropLast())) }
        return false
    }

    static func parse(_ xml: String?) -> [String: Any] {
        guard let xml, let data = xml.data(using: .utf8),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [:] }
        return obj as? [String: Any] ?? [:]
    }

    static func xml(_ dict: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    static func equal(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        NSDictionary(dictionary: a).isEqual(to: b)
    }
}
