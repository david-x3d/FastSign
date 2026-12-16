"""disk_peak.py OUT.txt PATH... -- CMD...: runs CMD, samples the bytes allocated under PATHs (files and folders, by
st_blocks) every 0.25 s and writes the peak to OUT.txt. Run with python3 -I."""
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


peak = 0
done = threading.Event()


def sample():
    global peak
    peak = max(peak, sum(usage(p) for p in paths))


def sampler():
    while not done.is_set():
        sample()
        time.sleep(0.25)


thread = threading.Thread(target=sampler, daemon=True)
thread.start()
rc = subprocess.call(cmd)
done.set()
thread.join()
sample()
with open(out, "w") as f:
    f.write("%d\n" % peak)
sys.exit(rc)
