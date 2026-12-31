#!/usr/bin/env bash
# Cross-compile the pure-Rust OpenWrt VPN plugins for MIPS32r2 softfloat (MT7628 / HC5611):
#   1) easytier-qw: EasyTier v2.7.2 compiled from Rust source with Cargo feature trimming
#      (only quic + websocket(wss) + tun/smoltcp + aes-gcm + management; UPX LZMA compressed like upstream)
#   2) rust-vpn-mgr: std-only pure Rust management plugin (protocol filter + ZeroTier backend)
set -euo pipefail

ET_REF="${ET_REF:-v2.7.2}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/.work}"
ET_SRC="$WORK_DIR/et-src"
DIST_DIR="$REPO_ROOT/dist-plugins"
mkdir -p "$WORK_DIR" "$DIST_DIR"

TARGET="mipsel-unknown-linux-musl"
MUSL_NAME="mipsel-unknown-linux-muslsf"
MUSL_REL="20250520"

echo "=== [1/6] Installing system dependencies ==="
sudo apt-get update -qq
sudo apt-get install -y --no-install-recommends \
	build-essential mold musl-tools clang libclang-dev curl wget ca-certificates \
	xz-utils unzip qemu-user binutils file git python3

echo "=== [2/6] Setting up Rust 1.95 + rust-src ==="
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
if ! command -v rustup >/dev/null 2>&1; then
	curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain 1.95
fi
export PATH="$CARGO_HOME/bin:$PATH"
rustup toolchain install 1.95 --profile minimal --component rust-src
rustup default 1.95
export RUSTC_BOOTSTRAP=1
rustc --version

echo "=== Setting up protoc 35.1 with bundled well-known type includes ==="
rm -rf "$WORK_DIR/protoc35"
mkdir -p "$WORK_DIR/protoc35"
curl -fL --retry 5 --retry-all-errors -o "$WORK_DIR/protoc.zip" "https://github.com/protocolbuffers/protobuf/releases/download/v35.1/protoc-35.1-linux-x86_64.zip"
unzip -oq "$WORK_DIR/protoc.zip" -d "$WORK_DIR/protoc35"
mv "$WORK_DIR/protoc35/bin/protoc" "$WORK_DIR/protoc35/bin/protoc.bin"
cat > "$WORK_DIR/protoc35/bin/protoc" <<EOF
#!/bin/sh
exec "$WORK_DIR/protoc35/bin/protoc.bin" -I"$WORK_DIR/protoc35/include" "\$@"
EOF
chmod 0755 "$WORK_DIR/protoc35/bin/protoc"
export PROTOC="$WORK_DIR/protoc35/bin/protoc"
export PATH="$WORK_DIR/protoc35/bin:$PATH"
protoc --version

echo "=== [3/6] Cloning EasyTier source ($ET_REF) and setting up softfloat musl toolchain ==="
rm -rf "$ET_SRC"
git clone --depth 1 --branch "$ET_REF" https://github.com/EasyTier/EasyTier.git "$ET_SRC"
mkdir -p "$ET_SRC/musl_gcc" "$ET_SRC/easytier-gui/dist"

MUSL_ARCHIVE="${MUSL_NAME}.tar.xz"
if [ ! -x "$ET_SRC/musl_gcc/$MUSL_NAME/bin/$MUSL_NAME-gcc" ]; then
	curl -fL -4 --retry 5 --retry-all-errors \
		-o "$WORK_DIR/$MUSL_ARCHIVE" \
		"https://github.com/cross-tools/musl-cross/releases/download/${MUSL_REL}/${MUSL_ARCHIVE}"
	tar -xf "$WORK_DIR/$MUSL_ARCHIVE" -C "$ET_SRC/musl_gcc"
fi
MUSL_ROOT="$ET_SRC/musl_gcc/$MUSL_NAME"
sudo ln -sf "$MUSL_ROOT"/bin/*gcc /usr/bin/
sudo ln -sfn "$MUSL_ROOT/include" /usr/include/musl-cross
ln -sfn "$MUSL_ROOT/$MUSL_NAME/sysroot" "$ET_SRC/musl_gcc/sysroot"
export BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(readlink -f "$ET_SRC/musl_gcc/sysroot")"

GCC_DIR="$(ls -d "$MUSL_ROOT/lib/gcc/$MUSL_NAME/"* | head -n 1)"
echo "musl-cross GCC dir: $GCC_DIR"
chmod -R u+w "$MUSL_ROOT"
cp "$GCC_DIR/libgcc_eh.a" "$GCC_DIR/libunwind.a"
(
	cd "$GCC_DIR"
	ar x libgcc.a _ctzsi2.o _clz.o _bswapsi2.o
	ar rcs libctz.a _ctzsi2.o _clz.o _bswapsi2.o
)

export CC_mipsel_unknown_linux_musl="$MUSL_NAME-gcc"
export AR_mipsel_unknown_linux_musl="$MUSL_ROOT/bin/$MUSL_NAME-ar"
export CARGO_NET_GIT_FETCH_WITH_CLI=true
export CARGO_NET_RETRY=5

echo "=== [4/6] Building feature-trimmed EasyTier (QUIC + WSS only) from Rust source ==="
cd "$ET_SRC"
# Feature trimming at Cargo level: default features OFF; KCP, WireGuard, FakeTCP, Socks5,
# MagicDNS, zstd, LZO, UPnP, ICMP proxy, TCP hole punch, DERP discovery, CLI UI all excluded.
ET_FEATURES="quic,websocket,tun,smoltcp,aes-gcm,management"
echo "Cargo features: $ET_FEATURES"
CARGO_PROFILE_RELEASE_OPT_LEVEL=z \
	cargo build --release --target "$TARGET" -Z build-std=std,panic_abort \
	--package=easytier --bin easytier-core \
	--no-default-features --features "$ET_FEATURES"

RAW_ET="$ET_SRC/target/$TARGET/release/easytier-core"
ls -lh "$RAW_ET"
file "$RAW_ET"
readelf -h "$RAW_ET" | grep -E 'Class:|Data:|Machine:'

# Run uncompressed binary on emulated 24KEc before packing with UPX
QEMU_ARGS=""
if qemu-mipsel -cpu help 2>&1 | grep -q '24KEc'; then
	QEMU_ARGS="-cpu 24KEc"
fi
qemu-mipsel $QEMU_ARGS "$RAW_ET" --version || qemu-mipsel $QEMU_ARGS "$RAW_ET" -V

echo "=== [5/6] Building pure-Rust rust-vpn-mgr (std only) ==="
cd "$REPO_ROOT/rust/vpn-mgr"
export CARGO_TARGET_MIPSEL_UNKNOWN_LINUX_MUSL_LINKER="$MUSL_NAME-gcc"
export CARGO_TARGET_MIPSEL_UNKNOWN_LINUX_MUSL_RUSTFLAGS="-C target-feature=+crt-static -L $MUSL_ROOT/$MUSL_NAME/lib -L $MUSL_ROOT/$MUSL_NAME/sysroot/usr/lib -L $GCC_DIR -l atomic -l ctz -l gcc"
cargo build --release --target "$TARGET" -Z build-std=std,panic_abort
RAW_MGR="$REPO_ROOT/rust/vpn-mgr/target/$TARGET/release/rust-vpn-mgr"
ls -lh "$RAW_MGR"
qemu-mipsel $QEMU_ARGS "$RAW_MGR" --version

echo "=== Compressing binaries with UPX LZMA (same as official EasyTier MIPS releases) ==="
cd "$WORK_DIR"
UPX_DIR="$WORK_DIR/upx-4.2.4-amd64_linux"
if [ ! -x "$UPX_DIR/upx" ]; then
	curl -fL --retry 5 -o "$WORK_DIR/upx.tar.xz" "https://github.com/upx/upx/releases/download/v4.2.4/upx-4.2.4-amd64_linux.tar.xz"
	tar -xJf "$WORK_DIR/upx.tar.xz" -C "$WORK_DIR"
fi
UPX="$UPX_DIR/upx"

cp "$RAW_ET" "$DIST_DIR/easytier-qw"
cp "$RAW_MGR" "$DIST_DIR/rust-vpn-mgr"
chmod 0755 "$DIST_DIR/easytier-qw" "$DIST_DIR/rust-vpn-mgr"
"$UPX" --lzma --best "$DIST_DIR/easytier-qw" || echo "WARNING: UPX failed on easytier-qw, keeping uncompressed"
"$UPX" --lzma --best "$DIST_DIR/rust-vpn-mgr" || echo "WARNING: UPX failed on rust-vpn-mgr, keeping uncompressed"
chmod 0755 "$DIST_DIR/easytier-qw" "$DIST_DIR/rust-vpn-mgr"

echo "=== Verifying packaged binaries on qemu-mipsel and testing protocol filter ==="
qemu-mipsel $QEMU_ARGS "$DIST_DIR/easytier-qw" --version || qemu-mipsel $QEMU_ARGS "$DIST_DIR/easytier-qw" -V
qemu-mipsel $QEMU_ARGS "$DIST_DIR/rust-vpn-mgr" --version

TEST_OUT="$WORK_DIR/et-render-test.toml"
qemu-mipsel $QEMU_ARGS "$DIST_DIR/rust-vpn-mgr" et-render \
	--out "$TEST_OUT" \
	--net-name 'qw"test' \
	--net-secret 'sec\ret' \
	--ipv4 10.147.20.5 \
	--dhcp 0 \
	--peer 'tcp://must-be-dropped:11010' \
	--peer 'udp://must-be-dropped:11010' \
	--peer 'ws://must-be-dropped:11011/' \
	--peer 'quic://1.2.3.4:11012' \
	--peer 'wss://vpn.example.com:443/path' \
	--listener 'tcp://0.0.0.0:11010' \
	--listener 'udp://0.0.0.0:11010' \
	--listener 'ws://0.0.0.0:11011/' \
	--listener 'wss://0.0.0.0:11012/'

cat "$TEST_OUT"
python3 - "$TEST_OUT" <<'PY'
import sys, tomllib
d = tomllib.load(open(sys.argv[1], "rb"))
assert d["network_identity"]["network_name"] == 'qw"test'
assert d["network_identity"]["network_secret"] == "sec\\ret"
assert d["ipv4"] == "10.147.20.5"
uris = [p["uri"] for p in d.get("peer", [])]
for u in uris:
    assert u.startswith("quic://") or u.startswith("wss://"), f"Forbidden peer survived: {u}"
assert sorted(uris) == sorted(["quic://1.2.3.4:11012", "wss://vpn.example.com:443/path"])
for l in d["listeners"]:
    assert l.startswith("quic://") or l.startswith("wss://"), f"Forbidden listener survived: {l}"
assert d["listeners"] == ["wss://0.0.0.0:11012/"]
print("Protocol filter TOML assertions PASSED")
PY

ls -lh "$DIST_DIR/easytier-qw" "$DIST_DIR/rust-vpn-mgr"
printf '%s\n' "$ET_REF" > "$REPO_ROOT/dist-plugins/ET_REF.txt"
echo "=== Rust plugin build & smoke verification completed ==="
