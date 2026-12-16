# Shared setup for the scripts in bin/. Source it with: . "$(dirname "$0")/lib.sh"
repo=$(cd "$(dirname "$0")/.." && pwd)

# The local test certificate bin/ship signs with: cert.p12, cert.mobileprovision, password.txt. Never in the repo.
test_cert=$HOME/.local/share/fastsign-signer/test-cert

# The bundle ID FastSign is installed under: the test profile's App ID without its team prefix.
test_bundle_id() {
  openssl smime -inform der -verify -noverify -in "$test_cert/cert.mobileprovision" 2>/dev/null \
    | awk '/<key>application-identifier<\/key>/{getline; gsub(/.*<string>[A-Z0-9]+\.|<\/string>.*/,""); print; exit}'
}

# Screenshot points are a third of the screen's pixels (440 x 956 on the test iPhone). pymobiledevice3 wants 0 to 1.
unit() { python3 -c "import sys; print(min(1, max(0, float(sys.argv[1]) / float(sys.argv[2]))))" "$1" "$2"; }
