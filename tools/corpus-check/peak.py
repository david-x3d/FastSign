"""peak.py OUTFILE CMD...: run CMD, write the child's peak RSS (KB) to OUTFILE, exit with its status."""
import resource
import subprocess
import sys

rc = subprocess.call(sys.argv[2:])
open(sys.argv[1], "w").write("%d\n" % resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)
sys.exit(rc)
