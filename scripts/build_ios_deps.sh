#!/usr/bin/env bash
# 为 iOS(arm64) 交叉编译 chiaki-lib 需要的第三方依赖，统一装到 /tmp/ios-deps
# 依赖 OpenSSL 已先装到 /tmp/openssl-ios（由 workflow 负责）
set -euo pipefail

PREFIX="${IOS_DEPS_PREFIX:-/tmp/ios-deps}"
OSSL="${OPENSSL_IOS_PREFIX:-/tmp/openssl-ios}"
PLATFORM_FLAGS=(
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT=iphoneos
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
  -DCMAKE_INSTALL_PREFIX="$PREFIX"
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
)

mkdir -p "$PREFIX"/{lib,include,lib/pkgconfig}
say() { printf '\n=== %s ===\n' "$*"; }
mkdir -p /tmp/dep-logs
trap 'cp -f /tmp/*.log /tmp/dep-logs/ 2>/dev/null || true' EXIT

build_jsonc() {
  say json-c
  [ -f "$PREFIX/lib/libjson-c.a" ] && return 0
  rm -rf /tmp/json-c-src && mkdir -p /tmp/json-c-src
  curl -fsSL -o /tmp/jsonc.tar.gz https://github.com/json-c/json-c/archive/refs/tags/json-c-0.17-20230812.tar.gz || return 1
  tar -xzf /tmp/jsonc.tar.gz -C /tmp/json-c-src --strip-components=1
  cd /tmp/json-c-src
  cmake -B b -S . "${PLATFORM_FLAGS[@]}" -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DBUILD_TESTING=OFF -DDISABLE_WERROR=ON -DCMAKE_C_FLAGS="-Wno-error" >/tmp/jsonc-cfg.log 2>&1 || { tail -20 /tmp/jsonc-cfg.log; return 1; }
  cmake --build b -j4 >/tmp/jsonc-build.log 2>&1 || { tail -30 /tmp/jsonc-build.log; return 1; }
  cmake --install b >/tmp/jsonc-install.log 2>&1 || { tail -20 /tmp/jsonc-install.log; return 1; }
  ls -lh "$PREFIX/lib/libjson-c.a"
}

build_miniupnpc() {
  say miniupnpc
  [ -f "$PREFIX/lib/libminiupnpc.a" ] && return 0
  rm -rf /tmp/mupnp-src && mkdir -p /tmp/mupnp-src
  curl -fsSL -o /tmp/mupnp.tgz https://miniupnp.tuxfamily.org/files/miniupnpc-2.2.8.tar.gz || return 1
  tar -xzf /tmp/mupnp.tgz -C /tmp/mupnp-src --strip-components=1
  cd /tmp/mupnp-src
  cmake -B b -S . "${PLATFORM_FLAGS[@]}" -DUPNPC_BUILD_STATIC=ON -DUPNPC_BUILD_SHARED=OFF \
    -DUPNPC_BUILD_TESTS=OFF -DUPNPC_BUILD_SAMPLE=OFF >/tmp/mupnp-cfg.log 2>&1 || { tail -20 /tmp/mupnp-cfg.log; return 1; }
  cmake --build b -j4 >/tmp/mupnp-build.log 2>&1 || { tail -30 /tmp/mupnp-build.log; return 1; }
  cmake --install b >/tmp/mupnp-install.log 2>&1 || { tail -20 /tmp/mupnp-install.log; return 1; }
  cat > "$PREFIX/lib/pkgconfig/miniupnpc.pc" <<EOF
prefix=$PREFIX
exec_prefix=\${prefix}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: miniupnpc
Description: UPnP client
Version: 2.2.8
Libs: -L\${libdir} -lminiupnpc
Cflags: -I\${includedir}
EOF
  ls -lh "$PREFIX/lib/libminiupnpc.a"
}

build_libevent() {
  say libevent
  [ -f "$PREFIX/lib/libevent.a" ] && return 0
  rm -rf /tmp/ev-src && mkdir -p /tmp/ev-src
  curl -fsSL -o /tmp/ev.tgz https://github.com/libevent/libevent/releases/download/release-2.1.12-stable/libevent-2.1.12-stable.tar.gz || return 1
  tar -xzf /tmp/ev.tgz -C /tmp/ev-src --strip-components=1
  cd /tmp/ev-src
  SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
  FLAGS="-arch arm64 -isysroot $SDK -mios-version-min=17.0"
  ./configure --host=aarch64-apple-darwin --enable-static --disable-shared \
    --disable-openssl --disable-libevent-regress --disable-samples \
    CFLAGS="$FLAGS" LDFLAGS="$FLAGS" --prefix="$PREFIX" >/tmp/ev-cfg.log 2>&1 \
    || { tail -20 /tmp/ev-cfg.log; return 1; }
  make -j4 >/tmp/ev-build.log 2>&1 || { tail -30 /tmp/ev-build.log; return 1; }
  make install >/tmp/ev-install.log 2>&1 || { tail -20 /tmp/ev-install.log; return 1; }
  ls -lh "$PREFIX/lib/libevent.a"
}

build_curl() {
  say curl
  [ -f "$PREFIX/lib/libcurl.a" ] && return 0
  rm -rf /tmp/curl-src && mkdir -p /tmp/curl-src
  curl -fsSL -o /tmp/curl.tgz https://curl.se/download/curl-8.10.1.tar.gz || return 1
  tar -xzf /tmp/curl.tgz -C /tmp/curl-src --strip-components=1
  cd /tmp/curl-src
  cmake -B b -S . "${PLATFORM_FLAGS[@]}" \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_CURL_EXE=OFF -DCURL_USE_OPENSSL=ON \
    -DOPENSSL_ROOT_DIR="$OSSL" -DOPENSSL_INCLUDE_DIR="$OSSL/include" \
    -DOPENSSL_CRYPTO_LIBRARY="$OSSL/lib/libcrypto.a" \
    -DOPENSSL_SSL_LIBRARY="$OSSL/lib/libssl.a" \
    -DCURL_CA_BUNDLE=none -DUSE_LIBIDN2=OFF -DCURL_USE_LIBPSL=OFF \
    -DUSE_NGHTTP2=OFF -DUSE_LIBSSH2=OFF -DCURL_DISABLE_LDAP=ON \
    -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON -DCURL_DISABLE_FTP=ON \
    -DCURL_DISABLE_RTSP=ON -DCURL_DISABLE_SMB=ON -DCURL_DISABLE_SMTP=ON \
    -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_IMAP=ON -DCURL_DISABLE_GOPHER=ON \
    >/tmp/curl-cfg.log 2>&1 || { tail -25 /tmp/curl-cfg.log; return 1; }
  cmake --build b -j4 >/tmp/curl-build.log 2>&1 || { tail -30 /tmp/curl-build.log; return 1; }
  cmake --install b >/tmp/curl-install.log 2>&1 || { tail -20 /tmp/curl-install.log; return 1; }
  pc=$(find "$PREFIX" -name "libcurl.pc" | head -1)
  [ -n "$pc" ] && cp "$pc" "$PREFIX/lib/pkgconfig/libcurl.pc"
  ls -lh "$PREFIX/lib/libcurl.a"
}

build_jsonc
build_miniupnpc
build_libevent
build_curl

say verify
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
for m in json-c miniupnpc libevent libcurl; do
  if pkg-config --exists "$m"; then echo "pkg-config OK: $m"; else echo "pkg-config MISSING: $m"; fi
done

say summary
ls -lh "$PREFIX/lib"/*.a 2>/dev/null
ls "$PREFIX/lib/pkgconfig" 2>/dev/null
