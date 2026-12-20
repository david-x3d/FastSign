# Shared setup for the scripts in bin/. Source it with: . "$(dirname "$0")/lib.sh"
repo=$(cd "$(dirname "$0")/.." && pwd)

# The local test certificate bin/ship signs with: cert.p12, cert.mobileprovision, password.txt. Never in the repo.
test_cert=$HOME/.local/share/fastsign-signer/test-cert

# Keep the development installation independent of the signing profile's explicit ID.
test_bundle_id() {
  printf '%s\n' dev.fastsign.app
}

# Screenshot points are a third of the screen's pixels (440 x 956 on the test iPhone). pymobiledevice3 wants 0 to 1.
unit() { python3 -c "import sys; print(min(1, max(0, float(sys.argv[1]) / float(sys.argv[2]))))" "$1" "$2"; }
