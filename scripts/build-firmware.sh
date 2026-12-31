#!/bin/sh
# Build ImmortalWrt sysupgrade image for HiWiFi HC5611 (极路由GO) with easytier-mini & rustclash.
# Runs on GitHub Actions (ubuntu-latest) and on any Ubuntu/Debian x86_64 Linux host.
set -eu

IW_VERSION="${IW_VERSION:-24.10.7}"
ET_MINI_VERSION="${ET_MINI_VERSION:-latest}"
RUSTCLASH_VERSION="${RUSTCLASH_VERSION:-latest}"
INCLUDE_PPP="${INCLUDE_PPP:-}"
INCLUDE_USB="${INCLUDE_USB:-}"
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

sh "$REPO_ROOT/scripts/prepare-packages.sh"
# shellcheck disable=SC1091
. "$WORK_DIR/plugin-versions.env"

# Smoke-test MIPS static binaries under qemu-mipsel (emulating MT7628's MIPS32r2 core)
if command -v qemu-mipsel >/dev/null 2>&1; then
	echo "=== Smoke-testing MIPS binaries under qemu-mipsel ==="
	QEMU_CPU_ARGS=""
	if qemu-mipsel -cpu help 2>&1 | grep -q '24KEc'; then
		QEMU_CPU_ARGS="-cpu 24KEc"
	fi
	ET_STAGED="$WORK_DIR/pkg-build/stage-easytier-mini/usr/bin/easytier-mini"
	qemu-mipsel $QEMU_CPU_ARGS "$ET_STAGED" -V
	RC_BIN_OUT="$WORK_DIR/pkg-build/rustclash-bin"
	tar -xzOf "$IB_DIR/packages/$RC_IPK_NAME" ./data.tar.gz | tar -xzOf - ./usr/bin/rustclash > "$RC_BIN_OUT"
	chmod 0755 "$RC_BIN_OUT"
	qemu-mipsel $QEMU_CPU_ARGS "$RC_BIN_OUT" --version
	echo "=== Binary smoke tests passed ==="
else
	echo "WARNING: qemu-mipsel not installed; skipping runtime smoke test"
fi

# Build minimal PACKAGES list for ImageBuilder.
# Keep only basics: LuCI (CN i18n) + firewall (in default packages) + WiFi (profile default)
# + kmod-tun + ca-bundle + the two requested plugins. Drop UPnP, PPP, USB, ttyd, opkg GUI by default.
PACKAGES="luci luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn kmod-tun ca-bundle easytier-mini rustclash -miniupnpd -upnpd -luci-app-upnp -luci-app-miniupnpd -luci-app-opkg -ttyd -luci-app-ttyd -luci-app-ddns -luci-app-upnp"
case "$INCLUDE_PPP" in
	1|true|TRUE|True) ;;
	*) PACKAGES="$PACKAGES -ppp -ppp-mod-pppoe -luci-proto-ppp" ;;
esac
case "$INCLUDE_USB" in
	1|true|TRUE|True) ;;
	*) PACKAGES="$PACKAGES -kmod-usb2 -kmod-usb-ohci -kmod-usb-core" ;;
esac
if [ -n "$EXTRA_PACKAGES" ]; then
	PACKAGES="$PACKAGES $EXTRA_PACKAGES"
fi

# Prepare FILES overlay: first-boot WAN/LAN defaults + fallback LuCI files from rustclash ipk
FILES_DIR="$WORK_DIR/files-overlay"
rm -rf "$FILES_DIR"
mkdir -p "$FILES_DIR"
cp -a "$REPO_ROOT/overlay/." "$FILES_DIR/"
while IFS= read -r f; do
	[ -n "$f" ] || continue
	sed -i 's/\r$//' "$f"
	chmod 0755 "$f"
done <<EOF_OVL
$(find "$FILES_DIR/etc/uci-defaults" -type f)
EOF_OVL

RC_UNPACK="$WORK_DIR/rc-overlay-unpack"
rm -rf "$RC_UNPACK"
mkdir -p "$RC_UNPACK"
tar -xzf "$IB_DIR/packages/$RC_IPK_NAME" -C "$RC_UNPACK" ./data.tar.gz
tar -xzf "$RC_UNPACK/data.tar.gz" -C "$FILES_DIR"

echo "=== Building firmware (PROFILE=$PROFILE) ==="
echo "PACKAGES: $PACKAGES"
cd "$IB_DIR"
set +e
make image \
	PROFILE="$PROFILE" \
	PACKAGES="$PACKAGES" \
	FILES="$FILES_DIR" \
	DISABLED_SERVICES="miniupnpd upnpd" \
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

echo "=== Verifying unpacked rootfs contents ==="
TARGET_ROOTFS="$(find "$IB_DIR/build_dir" -maxdepth 2 -type d -name "root-$BOARD" | head -n 1)"
[ -n "$TARGET_ROOTFS" ] || { echo "ERROR: unpacked rootfs directory not found"; exit 1; }
echo "Rootfs: $TARGET_ROOTFS"

REQUIRED_FILES="
usr/bin/easytier-mini
usr/bin/rustclash
etc/init.d/easytier-mini
etc/config/easytier_mini
etc/init.d/rustclash
etc/config/rustclash
www/luci-static/resources/view/easytier-mini/index.js
www/luci-static/resources/view/rustclash/index.js
usr/share/luci/menu.d/luci-app-easytier-mini.json
usr/share/luci/menu.d/luci-app-rustclash.json
usr/share/rpcd/acl.d/luci-app-easytier-mini.json
usr/share/rpcd/acl.d/luci-app-rustclash.json
usr/share/rustclash/assets/index.html
etc/uci-defaults/99-hc5611-wan-minimal
usr/lib/opkg/status
"
# Show diagnostic info about rustclash package files before asserting
if [ -f "$TARGET_ROOTFS/usr/lib/opkg/info/rustclash.list" ]; then
	echo "--- opkg recorded files for rustclash ---"
	cat "$TARGET_ROOTFS/usr/lib/opkg/info/rustclash.list"
fi
for rel in $REQUIRED_FILES; do
	if [ ! -s "$TARGET_ROOTFS/$rel" ]; then
		echo "ERROR: missing or empty file in rootfs: $rel" >&2
		exit 1
	fi
done

for pkg in easytier-mini rustclash kmod-tun luci ca-bundle; do
	grep -q "^Package: ${pkg}$" "$TARGET_ROOTFS/usr/lib/opkg/status" || { echo "ERROR: package $pkg missing from opkg status database" >&2; exit 1; }
done

find "$TARGET_ROOTFS/lib/modules" -name 'tun.ko*' | grep -q . || { echo "ERROR: tun.ko kernel module missing from rootfs" >&2; exit 1; }
find "$TARGET_ROOTFS/etc/rc.d" -name '*easytier-mini' | grep -q . || { echo "ERROR: easytier-mini boot symlink missing in /etc/rc.d" >&2; exit 1; }
find "$TARGET_ROOTFS/etc/rc.d" -name '*rustclash' | grep -q . || { echo "ERROR: rustclash boot symlink missing in /etc/rc.d" >&2; exit 1; }

readelf -h "$TARGET_ROOTFS/usr/bin/easytier-mini" | grep -i 'Machine:.*MIPS' >/dev/null || { echo "ERROR: easytier-mini ELF machine is not MIPS" >&2; exit 1; }
readelf -h "$TARGET_ROOTFS/usr/bin/rustclash" | grep -i 'Machine:.*MIPS' >/dev/null || { echo "ERROR: rustclash ELF machine is not MIPS" >&2; exit 1; }

echo "=== Rootfs verification passed (all plugins, kmod-tun, LuCI files, opkg records, and boot links present) ==="
ls -la "$TARGET_ROOTFS/etc/rc.d/" | grep -E 'easytier|rustclash' || true

echo "=== Checking non-essential components are stripped ==="
for banned in miniupnpd luci-app-upnp luci-app-miniupnpd upnpd ppp ppp-mod-pppoe ttyd luci-app-ttyd luci-app-ddns luci-app-opkg kmod-usb2 kmod-usb-ohci; do
	if grep -q "^Package: ${banned}$" "$TARGET_ROOTFS/usr/lib/opkg/status"; then
		echo "ERROR: non-essential package $banned is still installed in rootfs" >&2
		exit 1
	fi
done
echo "Confirmed stripped: UPnP, PPP/PPPoE, ttyd, DDNS, opkg UI, default USB modules"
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
- First boot: physical Ethernet port is WAN (DHCP from upstream). Manage via Wi-Fi.
- Default Wi-Fi AP: SSID ImmortalWrt-GO, OPEN (no password, encryption none).
- Admin URL: http://192.168.254.254 (LAN subnet 192.168.254.0/24, DHCP enabled).
- EasyTier Mini menu: Services -> EasyTier Mini (disabled by default; enable after setting network_name/secret).
- RustClash menu: Services -> RustClash (or http://192.168.254.254:9090/). Panel password: cat /etc/rustclash/admin.token

Installed packages (from rootfs opkg database):
$(sed -n 's/^Package: /  - /p' "$TARGET_ROOTFS/usr/lib/opkg/status" | sort)
EOF

echo "=== Build succeeded ==="
cat "$OUT_DIR/build-info.txt"
