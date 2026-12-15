import Foundation

/// A decoded .mobileprovision (the plist inside the CMS envelope). Immutable.
struct ProvisioningProfile: @unchecked Sendable {
    let raw: Data
    let plist: [String: Any]
    let name: String
    let uuid: String
    let teamID: String
    let teamName: String
    let appIDName: String
    let entitlements: [String: Any]
    let applicationIdentifier: String       // "TEAM.*" or "TEAM.app.x.y"
    let devices: [String]
    let provisionsAllDevices: Bool
    let getTaskAllow: Bool
    let expiration: Date
    let creation: Date
    let developerCertificates: [Data]
    let platforms: [String]                 // "iOS", "xrOS", "OSX"...; empty in very old profiles
    let ppqCheck: Bool

    enum ParseError: Error { case notAProfile }

    init(data: Data) throws {
        raw = data
        guard let content = ZS.cmsContent(data) ?? Self.scanPlist(data),
              let obj = try? PropertyListSerialization.propertyList(from: content, format: nil),
              let dict = obj as? [String: Any]
        else { throw ParseError.notAProfile }
        plist = dict
        name = dict["Name"] as? String ?? ""
        uuid = dict["UUID"] as? String ?? ""
        teamID = (dict["TeamIdentifier"] as? [String])?.first ?? ""
        teamName = dict["TeamName"] as? String ?? ""
        appIDName = dict["AppIDName"] as? String ?? ""
        entitlements = dict["Entitlements"] as? [String: Any] ?? [:]
        applicationIdentifier = entitlements["application-identifier"] as? String ?? ""
        devices = dict["ProvisionedDevices"] as? [String] ?? []
        provisionsAllDevices = dict["ProvisionsAllDevices"] as? Bool ?? false
        getTaskAllow = entitlements["get-task-allow"] as? Bool ?? false
        expiration = dict["ExpirationDate"] as? Date ?? .distantPast
        creation = dict["CreationDate"] as? Date ?? .distantPast
        developerCertificates = dict["DeveloperCertificates"] as? [Data] ?? []
        platforms = dict["Platform"] as? [String] ?? []
        ppqCheck = dict["PPQCheck"] as? Bool ?? false
        if teamID.isEmpty { throw ParseError.notAProfile }
    }

    /// Fallback when the CMS can't be parsed: the plist is stored unencrypted inside.
    private static func scanPlist(_ data: Data) -> Data? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }

    /// ProvisionsAllDevices = enterprise; devices + get-task-allow = development; devices only = ad hoc;
    /// neither = App Store.
    func kind(leafCommonName cn: String) -> Certificate.Kind {
        if provisionsAllDevices { return .enterprise }
        if !devices.isEmpty {
            // Cross-check with the leaf: a development profile must carry a development cert.
            let devCert = cn.hasPrefix("Apple Development") || cn.hasPrefix("iPhone Developer")
            if getTaskAllow { return devCert || cn.isEmpty ? .development : .unknown }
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

    /// Does this profile allow `bundleID` (application-identifier pattern match)?
    func allows(bundleID: String) -> Bool {
        Entitlements.matches(pattern: applicationIdentifier, value: teamID + "." + bundleID)
    }

    /// FastSign's own profile (we were installed with it), when present.
    static let own: ProvisioningProfile? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? ProvisioningProfile(data: data)
    }()

    /// this device's UDID without private APIs. One device in our own profile = this device.
    static var thisDeviceUDID: String? {
        guard let own, own.devices.count == 1 else { return nil }
        return own.devices[0]
    }

    /// true / false when we can tell, nil when we can't.
    func includesThisDevice() -> Bool? { DeviceContext.current.includes(self) }

    /// Profiles for iPhone: no Platform key (old profiles) or one that lists iOS.
    var isForIOS: Bool { platforms.isEmpty || platforms.contains("iOS") }
}

/// What FastSign knows about this iPhone, from its own embedded profile. Injectable for tests.
struct DeviceContext: Sendable, Equatable {
    /// Devices listed in FastSign's own profile, nil when there is none (or it covers all devices).
    var ownDevices: [String]?

    static let current = DeviceContext(
        ownDevices: ProvisioningProfile.own.flatMap { $0.provisionsAllDevices ? nil : $0.devices })
    static let unknown = DeviceContext(ownDevices: nil)

    /// One device in our own profile = this device.
    var udid: String? { ownDevices?.count == 1 ? ownDevices?[0] : nil }

    /// true / false when we can tell, nil when we can't. UDIDs compare case-insensitively (old 40-hex ones are
    /// lower case in profiles).
    func includes(_ p: ProvisioningProfile) -> Bool? {
        if p.provisionsAllDevices { return true }
        guard let own = ownDevices, !own.isEmpty else { return nil }
        let theirs = Set(p.devices.map { $0.uppercased() })
        if let udid { return theirs.contains(udid.uppercased()) }
        // Our own profile lists several devices; this device is one of them.
        let mine = Set(own.map { $0.uppercased() })
        if mine.isSubset(of: theirs) { return true }
        if mine.isDisjoint(with: theirs) { return false }
        return nil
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
