"""rss_peak.py OUTFILE CMD...: runs CMD, writes its peak RSS in KB to OUTFILE and exits with its status."""
import resource
import subprocess
import sys

rc = subprocess.call(sys.argv[2:])
with open(sys.argv[1], "w") as f:
    f.write("%d\n" % resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)
sys.exit(rc)
