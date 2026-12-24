# Shared setup for the scripts in bin/. Source it with: . "$(dirname "$0")/lib.sh"
repo=$(cd "$(dirname "$0")/.." && pwd)

# The certificate bin/ship signs with, outside the repo: a folder with cert.p12, cert.mobileprovision and password.txt.
test_cert=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
# The bundle ID it signs FastSign as.
test_bundle_id=${FS_BUNDLE_ID:-dev.fastsign.app}

# Screenshot points are a third of the screen's pixels (440 x 956 on the test iPhone). pymobiledevice3 wants 0 to 1.
unit() { python3 -c "import sys; print(min(1, max(0, float(sys.argv[1]) / float(sys.argv[2]))))" "$1" "$2"; }
