#!/bin/sh
# Build ImmortalWrt sysupgrade image for HiWiFi HC5611 (极路由GO) with easytier-mini & rustclash.
# Runs on GitHub Actions (ubuntu-latest) and on any Ubuntu/Debian x86_64 Linux host.
set -eu

IW_VERSION="${IW_VERSION:-24.10.7}"
ET_MINI_VERSION="${ET_MINI_VERSION:-latest}"
RUSTCLASH_VERSION="${RUSTCLASH_VERSION:-latest}"
INCLUDE_PPP="${INCLUDE_PPP:-}"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"

BOARD="ramips"
SUBTARGET="mt76x8"
PROFILE="hiwifi_hc5611"
MAX_IMAGE_KIB=15808

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/.work}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/output}"
mkdir -p "$WORK_DIR" "$OUT_DIR"
rm -f "$OUT_DIR"/*

export WORK_DIR

IB_NAME="immortalwrt-imagebuilder-${IW_VERSION}-${BOARD}-${SUBTARGET}.Linux-x86_64"
IB_ARCHIVE="${IB_NAME}.tar.zst"
IB_BASE_URL="https://downloads.immortalwrt.org/releases/${IW_VERSION}/targets/${BOARD}/${SUBTARGET}"

echo "=== Downloading ImmortalWrt ImageBuilder ${IW_VERSION} (${BOARD}/${SUBTARGET}) ==="
cd "$WORK_DIR"
curl -fL --retry 5 --retry-all-errors -o "$IB_ARCHIVE" "$IB_BASE_URL/$IB_ARCHIVE"
curl -fL --retry 5 --retry-all-errors -o sha256sums "$IB_BASE_URL/sha256sums"
grep -F "$IB_ARCHIVE" sha256sums | sha256sum -c -

rm -rf "$WORK_DIR/ib"
mkdir -p "$WORK_DIR/ib"
tar --zstd -xf "$IB_ARCHIVE" -C "$WORK_DIR/ib" --strip-components=1
IB_DIR="$WORK_DIR/ib"
export IB_DIR

echo "=== Checking ImageBuilder target profile ==="
make -C "$IB_DIR" info > "$WORK_DIR/ib-info.txt"
grep -q "$PROFILE" "$WORK_DIR/ib-info.txt" || { cat "$WORK_DIR/ib-info.txt"; echo "ERROR: profile $PROFILE not found"; exit 1; }

bash "$REPO_ROOT/scripts/prepare-packages.sh"
# shellcheck disable=SC1091
. "$WORK_DIR/plugin-versions.env"

# Base PACKAGES for ImageBuilder.
# ImmortalWrt 24.10 official images already include LuCI; we list luci explicitly to be safe.
# PPP is trimmed by default on this 16 MiB flash device unless INCLUDE_PPP is enabled.
PACKAGES="luci luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn kmod-tun ca-bundle easytier-mini rustclash"
case "$INCLUDE_PPP" in
	1|true|TRUE|True) ;;
	*) PACKAGES="$PACKAGES -ppp -ppp-mod-pppoe -luci-proto-ppp" ;;
esac
if [ -n "$EXTRA_PACKAGES" ]; then
	PACKAGES="$PACKAGES $EXTRA_PACKAGES"
fi

echo "=== Building firmware (PROFILE=$PROFILE) ==="
echo "PACKAGES: $PACKAGES"
cd "$IB_DIR"
set +e
make image \
	PROFILE="$PROFILE" \
	PACKAGES="$PACKAGES" \
	BIN_DIR="$WORK_DIR/bin" \
	EXTRA_IMAGE_NAME="easytier-mini-rustclash" > "$OUT_DIR/build.log" 2>&1
MAKE_STATUS=$?
set -e
tail -n 60 "$OUT_DIR/build.log" 2>/dev/null || cat "$OUT_DIR/build.log"

if [ "$MAKE_STATUS" -ne 0 ]; then
	echo "================================================================" >&2
	echo "ImageBuilder failed (exit $MAKE_STATUS)." >&2
	echo "If the error is 'image size ... exceeds max image size', re-run with extra_packages set to:" >&2
	echo "  -luci-i18n-base-zh-cn -luci-i18n-firewall-zh-cn" >&2
	echo "or additionally: -kmod-usb2 -kmod-usb-ohci" >&2
	echo "================================================================" >&2
	exit "$MAKE_STATUS"
fi

FW_SRC="$(find "$WORK_DIR/bin" -type f -name "*${PROFILE}*squashfs-sysupgrade.bin" | sort | head -n 1)"
[ -n "$FW_SRC" ] || { ls -laR "$WORK_DIR/bin" 2>/dev/null || true; echo "ERROR: sysupgrade.bin not produced"; exit 1; }
FW_NAME="$(basename "$FW_SRC")"
cp "$FW_SRC" "$OUT_DIR/$FW_NAME"

SIZE_BYTES="$(stat -c%s "$FW_SRC")"
SIZE_KIB=$((SIZE_BYTES / 1024))
MAX_BYTES=$((MAX_IMAGE_KIB * 1024))
OVERLAY_FREE_KIB=$((MAX_IMAGE_KIB - SIZE_KIB))

if [ "$SIZE_BYTES" -gt "$MAX_BYTES" ]; then
	echo "ERROR: $FW_NAME is $SIZE_BYTES bytes, exceeding HC5611 max $MAX_BYTES bytes" >&2
	exit 1
fi

(cd "$OUT_DIR" && sha256sum "$FW_NAME" > sha256sums.txt && sha256sum -c sha256sums.txt)

cat > "$OUT_DIR/build-info.txt" <<EOF
Device:          HiWiFi HC5611 (极路由 GO / MT7628, 16MB Flash, 128MB RAM)
Target:          ImmortalWrt $IW_VERSION $BOARD/$SUBTARGET ($PROFILE)
easytier-mini:   $ET_TAG (official mipsel release, SHA256 verified, packaged as $ET_IPK_NAME)
rustclash:       $RC_TAG ($RC_IPK_NAME, official release, SHA256 verified)
PACKAGES:        $PACKAGES

Firmware file:   $FW_NAME
Firmware size:   $SIZE_BYTES bytes ($SIZE_KIB KiB)
Device max size: $MAX_BYTES bytes ($MAX_IMAGE_KIB KiB)
Est. free space for JFFS2 overlay (rootfs_data): ~${OVERLAY_FREE_KIB} KiB (depends on kernel size)
SHA256:          $(cut -d' ' -f1 "$OUT_DIR/sha256sums.txt")

Notes:
- First boot: single Ethernet port is LAN, IP 192.168.1.1, root password empty (change immediately).
- Wi-Fi radio is disabled by default on ImmortalWrt; enable and secure it in LuCI -> Network -> Wireless.
- EasyTier Mini menu: Services -> EasyTier Mini (service disabled by default; enable after setting network_name/secret).
- RustClash menu: Services -> RustClash (or http://192.168.1.1:9090/). Independent panel password: cat /etc/rustclash/admin.token
EOF

echo "=== Build succeeded ==="
cat "$OUT_DIR/build-info.txt"
