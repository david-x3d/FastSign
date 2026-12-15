#!/bin/sh
# Reproducible static libcrypto (OpenSSL 3.5 LTS) for iOS arm64, built with the toolkit's clang.
#
#   bin/ios 'scripts/build-openssl.sh'            # iOS arm64 -> FastSign/Vendor/openssl/{include,lib}
#   scripts/build-openssl.sh --host               # host Linux build for tools/zsign-linux (optional)
#
# The tarball is pinned by version and SHA-256 and cached in .ios-cache/dl. Output is committed so normal
# app builds don't need to run this.
set -eu

VERSION=3.5.10
SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
MIN_IOS=17.0

root=$(cd "$(dirname "$0")/.." && pwd)
dl=$root/.ios-cache/dl
tarball=$dl/openssl-$VERSION.tar.gz
mode=ios
[ "${1:-}" = "--host" ] && mode=host

mkdir -p "$dl"
if [ ! -f "$tarball" ]; then
  curl -fsSL -o "$tarball.part" "https://github.com/openssl/openssl/releases/download/openssl-$VERSION/openssl-$VERSION.tar.gz"
  mv "$tarball.part" "$tarball"
fi
echo "$SHA256  $tarball" | sha256sum -c - >/dev/null || { echo "openssl tarball checksum mismatch"; exit 1; }

work=$root/.ios-cache/openssl-$mode
rm -rf "$work" && mkdir -p "$work"
tar -xzf "$tarball" -C "$work" --strip-components=1
cd "$work"

# Keep the legacy provider (built in, since no-module): Keychain-exported .p12 files use RC2-40 and 3DES.
common="no-shared no-module no-tests no-apps no-docs no-ui-console no-engine no-dso no-comp
  no-ssl no-tls no-dtls no-quic no-srp no-psk no-sm2 no-sm3 no-sm4 no-gost no-cmp no-ct no-ts"
jobs=$(nproc 2>/dev/null || echo 4); [ "$jobs" -gt 4 ] && jobs=4

if [ "$mode" = ios ]; then
  # ios64-xcrun runs `xcrun -sdk iphoneos clang`; the toolkit ships a working xcrun shim.
  export CFLAGS="-mios-version-min=$MIN_IOS -O2 -fno-common"
  # shellcheck disable=SC2086
  ./Configure ios64-xcrun $common \
    --prefix="$work/out" >/dev/null 2>&1
  # The toolkit's ranlib (cctools) has no -c; the stock ios64-xcrun config passes it.
  make -j"$jobs" RANLIB=ranlib build_libs >/dev/null
  dest=$root/FastSign/Vendor/openssl
  rm -rf "$dest" && mkdir -p "$dest/lib" "$dest/include"
  cp libcrypto.a "$dest/lib/"
  cp -R include/openssl "$dest/include/"
  # Generated headers only (drop the .in templates).
  find "$dest/include" -name '*.in' -delete
  cp LICENSE.txt "$dest/LICENSE.txt"
  echo "OpenSSL $VERSION, ios64-xcrun, iOS $MIN_IOS+, static libcrypto only (scripts/build-openssl.sh)" > "$dest/VERSION"
  lipo -info "$dest/lib/libcrypto.a" || true
  ls -la "$dest/lib"
else
  ./Configure linux-x86_64 $common \
    --prefix="$work/out" --libdir=lib >/dev/null 2>&1
  make -j"$jobs" build_libs >/dev/null
  mkdir -p "$work/out/lib" "$work/out/include"
  cp libcrypto.a "$work/out/lib/"
  cp -R include/openssl "$work/out/include/"
  echo "host libcrypto in $work/out"
fi
rm -rf "$work"/crypto "$work"/providers 2>/dev/null || true
