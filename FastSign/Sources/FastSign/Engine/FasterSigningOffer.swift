import Foundation

/// Tells people who already use FastSign that Faster signing exists, once. New ones have enough to take in.
///
/// The setting is also the record of having been asked: it holds no value until somebody chooses or is asked. It is
/// written before the alert goes up, so nothing that happens to the alert or to FastSign can bring it back.
struct FasterSigningOffer {
    var defaults: UserDefaults = .standard

    var due: Bool { defaults.object(forKey: BurrowSigner.defaultsKey) == nil }

    /// Asked, or never to be asked. Leaves a choice already made alone.
    func settle() {
        if due { defaults.set(false, forKey: BurrowSigner.defaultsKey) }
    }

    /// True once, for whoever shows it.
    func take() -> Bool {
        guard due else { return false }
        settle()
        // A setting that can't be saved would be asked about at every launch.
        return !due
    }

    func turnOn() { defaults.set(true, forKey: BurrowSigner.defaultsKey) }

    /// `updated`: the "FastSign updated" line this is said along with, if there is one.
    static func words(updated: String?) -> (title: String, message: String) {
        let about = "It's still being tested, and you can turn it off in Settings."
        guard let updated else { return ("New: Faster signing", about) }
        return ("FastSign updated", updated + "\n\nNew: Faster signing. " + about)
    }
}
