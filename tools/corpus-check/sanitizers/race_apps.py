"""race_apps.py OUT: two app folders for race.cpp. App A has 40 Mach-Os with a 1-page __TEXT, app B 40 with a
64-page __TEXT, so a CodeDirectory that picks up the other app's execSegLimit stands out. Run with python3 -I."""
import os
import plistlib
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import gen_synthetic as g  # noqa: E402

out = sys.argv[1]
for tag, pages in (("A", 1), ("B", 64)):
    app = os.path.join(out, tag, "Payload", "R%s.app" % tag)
    os.makedirs(os.path.join(app, "Frameworks"), exist_ok=True)
    open(os.path.join(app, "Info.plist"), "wb").write(plistlib.dumps(g.info("com.fastsign.race" + tag.lower(), "R" + tag)))
    open(os.path.join(app, "R" + tag), "wb").write(g.mk_macho(g.MH_EXECUTE, text_size=pages * g.PAGE))
    for i in range(40):
        open(os.path.join(app, "Frameworks", "l%02d.dylib" % i), "wb").write(g.mk_macho(g.MH_DYLIB, text_size=pages * g.PAGE, dylib_id="@rpath/l%02d.dylib" % i))
