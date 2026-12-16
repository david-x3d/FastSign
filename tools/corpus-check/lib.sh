# Shared setup for the corpus-check scripts. Source it with: . "$(dirname "$0")/lib.sh"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
HARNESS=$ROOT/tools/corpus-check
# cert.p12, password.txt and cert.mobileprovision. The password is passed to the signer, never printed.
CERT=${FASTSIGN_TEST_CERT:-$HOME/.local/share/fastsign-signer/test-cert}
ZSIGN_DIR=$ROOT/.ios-cache/zsign-linux
ENGINECHECK=/work/.ios-cache/engine-linux/release/enginecheck   # inside the toolkit container

# corpus_ipa NAME: the corpus IPA called NAME, else the synthetic case of that name.
corpus_ipa() {
  local ipa=$ROOT/build/corpus/ipa/$1.ipa
  [ -f "$ipa" ] || ipa=$ROOT/build/synthetic/$1.ipa
  echo "$ipa"
}

# zsign_sign SIGNER IN.ipa OUT.ipa WORKDIR [WRAPPER...]: fszsign's whole pipeline with the test certificate, capped
# at 12 GB of address space and 30 minutes. WRAPPER (rss_peak.py, disk_peak.py, env ...) runs the signer.
zsign_sign() {
  local signer=$1 in=$2 out=$3 work=$4
  shift 4
  ( ulimit -v 12000000
    exec "$@" timeout 1800 "$signer" sign "$in" "$out" "$work" "$CERT/cert.p12" "$(cat "$CERT/password.txt")" \
      "$CERT/cert.mobileprovision" --strict )
}

# toolkit SECONDS [DOCKER_ARGS...] -- COMMAND: COMMAND in the iOS toolkit, as bin/ios runs it. DOCKER_ARGS
# must mount the repo at /work.
toolkit() {
  local secs=$1 args=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do args+=("$1"); shift; done
  shift
  echo | timeout "$secs" docker run -i --rm -u 1000:1000 -e HOME=/tmp -v /opt/ios-toolkit:/opt/ios:ro "${args[@]}" \
    -w /work ios-toolkit bash -c 'export PATH=/opt/ios/bin:$PATH; . /opt/ios/bin/ios-env; '"$*"
}
