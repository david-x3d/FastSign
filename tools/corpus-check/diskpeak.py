"""diskpeak.py OUT.txt PATH... -- CMD...: runs CMD and samples the bytes under PATHs (files and folders, st_blocks)
every 0.25 s; writes the peak to OUT.txt. B18's measured peak to compare with SpacePlan. Run with python3 -I."""
import os
import subprocess
import sys
import threading
import time

i = sys.argv.index("--")
out, paths, cmd = sys.argv[1], sys.argv[2:i], sys.argv[i + 1:]


def usage(p):
    try:
        st = os.lstat(p)
    except OSError:
        return 0
    if not os.path.isdir(p) or os.path.islink(p):
        return st.st_blocks * 512
    total = st.st_blocks * 512
    for root, dirs, files in os.walk(p):
        for n in dirs + files:
            try:
                total += os.lstat(os.path.join(root, n)).st_blocks * 512
            except OSError:
                pass
    return total


peak = [0]
done = threading.Event()


def sample():
    while not done.is_set():
        peak[0] = max(peak[0], sum(usage(p) for p in paths))
        time.sleep(0.25)


th = threading.Thread(target=sample, daemon=True)
th.start()
rc = subprocess.call(cmd)
done.set()
th.join()
peak[0] = max(peak[0], sum(usage(p) for p in paths))
with open(out, "w") as f:
    f.write("%d\n" % peak[0])
sys.exit(rc)
