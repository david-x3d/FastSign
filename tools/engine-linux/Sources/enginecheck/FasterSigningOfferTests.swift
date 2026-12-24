import Foundation

// The one-time offer of Faster signing (Engine/FasterSigningOffer.swift), against real UserDefaults.

func runFasterSigningOfferTests(_ t: TestRun) {
    let suite = "fastsign.offer.tests"
    func fresh(_ value: Bool? = nil) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if let value { defaults.set(value, forKey: BurrowSigner.defaultsKey) }
        return defaults
    }
    func on(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: BurrowSigner.defaultsKey) }

    var defaults = fresh()
    t.check(FasterSigningOffer(defaults: defaults).take(), "faster signing offer: made to someone who never touched the setting")
    t.check(!on(defaults), "faster signing offer: making it turns nothing on")
    // As after a crash with the alert up: a new reader of what was saved, and nobody answered.
    let later = (0..<50).filter { _ in FasterSigningOffer(defaults: UserDefaults(suiteName: suite)!).take() }
    t.check(later.isEmpty, "faster signing offer: never made again, answered or not")

    defaults = fresh()
    _ = FasterSigningOffer(defaults: defaults).take()
    FasterSigningOffer(defaults: defaults).turnOn()
    t.check(on(defaults) && !FasterSigningOffer(defaults: defaults).take(), "faster signing offer: Turn On turns it on, and it isn't made again")
    defaults.set(false, forKey: BurrowSigner.defaultsKey)
    t.check(!FasterSigningOffer(defaults: defaults).take(), "faster signing offer: not made after turning it off again")

    defaults = fresh(true)
    t.check(!FasterSigningOffer(defaults: defaults).take() && on(defaults), "faster signing offer: not made to someone who has it on, and it stays on")
    FasterSigningOffer(defaults: defaults).settle()
    t.check(on(defaults), "faster signing offer: settling leaves it on")
    defaults = fresh(false)
    t.check(!FasterSigningOffer(defaults: defaults).take(), "faster signing offer: not made to someone who tried it and turned it off")

    defaults = fresh()
    FasterSigningOffer(defaults: defaults).settle()
    t.check(!FasterSigningOffer(defaults: defaults).take() && !on(defaults), "faster signing offer: not made to someone new")
    defaults.removePersistentDomain(forName: suite)

    let words = FasterSigningOffer.words(updated: "Now on 1.3.")
    t.check(words.title == "FastSign updated" && words.message.hasPrefix("Now on 1.3.\n\nNew: Faster signing."), "faster signing offer: said along with the update")
    t.check(FasterSigningOffer.words(updated: nil).title == "New: Faster signing", "faster signing offer: said on its own")
}
