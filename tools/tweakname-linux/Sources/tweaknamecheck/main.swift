import Foundation

nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var failures = 0
func check(_ raw: String, _ expected: String, _ what: String) {
    checks += 1
    let got = TweakDisplayName.display(raw)
    if got != expected {
        failures += 1
        print("FAIL: \(what): \(raw.debugDescription) -> \(got.debugDescription), expected \(expected.debugDescription)")
    }
}

// Raw injected filenames keep their identity elsewhere; the UI shows only the basename and drops one known suffix.
check("EeveeSpotify.dylib", "EeveeSpotify", "plain dylib")
check("Frameworks/EeveeSpotify.dylib", "EeveeSpotify", "relative path")
check("/var/containers/Bundle/Application/X/Frameworks/libcolorpicker.dylib", "libcolorpicker", "absolute path")
check("Frameworks/Foo.framework/Foo", "Foo", "framework binary basename")
check("Foo.framework", "Foo", "framework directory name")
check("Frameworks/Foo.framework/", "Foo", "framework path with trailing slash")
check("Foo.bundle", "Foo", "bundle suffix")
check("libfoo.so", "libfoo", "so suffix")
check("Tweak.DYLIB", "Tweak", "suffix is case-insensitive")
check("C:\\Frameworks\\Foo.dylib", "Foo", "Windows-style path separator")

// Dotted versions and project names are not extensions to strip.
check("InstaOLEDv1.5.dylib", "InstaOLEDv1.5", "dotted version")
check("macked.app.dylib", "macked.app", "dotted project name")
check("quanticapps.quran.dylib", "quanticapps.quran", "dotted identifier")
check("Cleaner.Sy.dylib", "Cleaner.Sy", "dotted name with capitals")
check("libsubstrate.0.dylib", "libsubstrate.0", "numeric dotted suffix")
check("unity.framework.dylib", "unity.framework", "only the final known suffix is removed")
check("SatellaJailed_1.0_@thisismanpreets_apptesters.org.dylib", "SatellaJailed_1.0_@thisismanpreets_apptesters.org",
      "version and uploader suffix")
check("YouTube Plus (YTLite)", "YouTube Plus (YTLite)", "library name unchanged")
check("Return YouTube Dislike", "Return YouTube Dislike", "plain name unchanged")
check("Foo.bar", "Foo.bar", "unknown dotted suffix preserved")
check("com.example.Foo", "com.example.Foo", "project identifier preserved")
check(".dylib", ".dylib", "a suffix alone does not become empty")
check("NoAds / Adblock", "NoAds / Adblock", "two titles")
check("Mimo: Learn Coding/Programming", "Mimo: Learn Coding/Programming", "slash in title")
check("", "", "empty name unchanged")

print("tweaknamecheck: \(checks) checks, \(failures) failed")
if failures > 0 { exit(1) }
