import Foundation
import ObjectiveC

/// Private LSApplicationWorkspace / LSApplicationProxy, called dynamically and guarded so a missing or renamed
/// method can never crash FastSign. Every call returns nil / false when the API isn't there.
enum Workspace {
    private static func workspace() -> NSObject? {
        guard let cls: AnyObject = NSClassFromString("LSApplicationWorkspace") else { return nil }
        let sel = NSSelectorFromString("defaultWorkspace")
        guard cls.responds(to: sel) else { return nil }
        return cls.perform(sel)?.takeUnretainedValue() as? NSObject
    }

    private static func callBool(_ target: NSObject, _ name: String, _ arg: NSString) -> Bool? {
        let sel = NSSelectorFromString(name)
        guard target.responds(to: sel), let m = class_getInstanceMethod(type(of: target), sel) else { return nil }
        // Only call methods whose return type is BOOL / char.
        guard let enc = method_copyReturnType(m) as UnsafeMutablePointer<CChar>? else { return nil }
        defer { free(enc) }
        let t = String(cString: enc)
        guard t == "B" || t == "c" else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, NSString) -> Bool
        let fn = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        return fn(target, sel, arg)
    }

    static func proxy(_ bundleID: String) -> NSObject? {
        guard let cls: AnyObject = NSClassFromString("LSApplicationProxy") else { return nil }
        let sel = NSSelectorFromString("applicationProxyForIdentifier:")
        guard cls.responds(to: sel) else { return nil }
        return cls.perform(sel, with: bundleID)?.takeUnretainedValue() as? NSObject
    }

    private static func value(_ obj: NSObject, _ key: String) -> Any? {
        guard obj.responds(to: NSSelectorFromString(key)) else { return nil }
        return obj.value(forKey: key)
    }

    /// Whether the private API exists at all on this iOS.
    static var available: Bool { workspace() != nil && NSClassFromString("LSApplicationProxy") != nil }

    struct Installed: Sendable {
        var version: String?
        var shortVersion: String?
        var teamID: String?
        var isPlaceholder: Bool
    }

    /// nil when not installed or unknown.
    static func installed(_ bundleID: String) -> Installed? {
        if let ws = workspace(), let ok = callBool(ws, "applicationIsInstalled:", bundleID as NSString), !ok { return nil }
        guard let p = proxy(bundleID) else { return nil }
        if let installed = value(p, "isInstalled") as? Bool, !installed { return nil }
        return Installed(
            version: value(p, "bundleVersion") as? String,
            shortVersion: value(p, "shortVersionString") as? String,
            teamID: value(p, "teamID") as? String,
            isPlaceholder: (value(p, "isPlaceholder") as? Bool) ?? false
        )
    }

    static func isInstalled(_ bundleID: String) -> Bool {
        if let ws = workspace(), let ok = callBool(ws, "applicationIsInstalled:", bundleID as NSString) { return ok }
        return installed(bundleID) != nil
    }

    /// Fraction 0...1 of iOS's install progress, nil when there is none.
    static func installProgress(_ bundleID: String) -> Double? {
        guard let ws = workspace() else { return nil }
        let sel = NSSelectorFromString("installProgressForBundleID:makeSynchronous:")
        guard ws.responds(to: sel), let m = class_getInstanceMethod(type(of: ws), sel) else { return nil }
        guard let enc = method_copyReturnType(m) as UnsafeMutablePointer<CChar>? else { return nil }
        defer { free(enc) }
        guard String(cString: enc) == "@" else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, NSString, Bool) -> Unmanaged<AnyObject>?
        let fn = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        guard let obj = fn(ws, sel, bundleID as NSString, true)?.takeUnretainedValue() as? Progress else { return nil }
        return obj.fractionCompleted
    }

    static func open(_ bundleID: String) -> Bool {
        guard let ws = workspace() else { return false }
        return callBool(ws, "openApplicationWithBundleID:", bundleID as NSString) ?? false
    }
}
