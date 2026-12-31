#!/bin/sh
# Build ImmortalWrt sysupgrade image for HiWiFi HC5611 (极路由GO) with pure-Rust VPN plugins + ZeroTier.
set -eu

IW_VERSION="${IW_VERSION:-24.10.7}"
RUSTCLASH_VERSION="${RUSTCLASH_VERSION:-latest}"
INCLUDE_RUSTCLASH="${INCLUDE_RUSTCLASH:-0}"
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

# Runtime smoke tests of MIPS binaries under qemu-mipsel with 24KEc CPU
if command -v qemu-mipsel >/dev/null 2>&1; then
	echo "=== Smoke-testing MIPS plugin binaries under qemu-mipsel ==="
	QEMU_CPU_ARGS=""
	if qemu-mipsel -cpu help 2>&1 | grep -q '24KEc'; then
		QEMU_CPU_ARGS="-cpu 24KEc"
	fi
	qemu-mipsel $QEMU_CPU_ARGS "$WORK_DIR/pkg-build/stage/usr/bin/easytier-qw" --version
	qemu-mipsel $QEMU_CPU_ARGS "$WORK_DIR/pkg-build/stage/usr/sbin/rust-vpn-mgr" --version
	echo "=== Binary smoke tests passed ==="
fi

# Base minimal packages: official zerotier core + our pure-Rust plugin package + LuCI CN + kmod-tun.
PACKAGES="luci luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn kmod-tun ca-bundle zerotier rust-vpn-plugins"
case "$INCLUDE_RUSTCLASH" in
	1|true|TRUE|True) PACKAGES="$PACKAGES rustclash" ;;
esac
case "$INCLUDE_PPP" in
	1|true|TRUE|True) ;;
	*) PACKAGES="$PACKAGES -ppp -ppp-mod-pppoe -luci-proto-ppp" ;;
esac
case "$INCLUDE_USB" in
	1|true|TRUE|True) ;;
	*) PACKAGES="$PACKAGES -kmod-usb2 -kmod-usb-ohci -kmod-usb-core" ;;
esac
PACKAGES="$PACKAGES -miniupnpd -upnpd -luci-app-upnp -luci-app-miniupnpd -luci-app-opkg -ttyd -luci-app-ttyd -luci-app-ddns"
if [ -n "$EXTRA_PACKAGES" ]; then
	PACKAGES="$PACKAGES $EXTRA_PACKAGES"
fi

# FILES overlay: first-boot WAN eth0 + LAN 192.168.254.254 + open WiFi ImmortalWrt-GO defaults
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

case "$INCLUDE_RUSTCLASH" in
	1|true|TRUE|True)
		RC_UNPACK="$WORK_DIR/rc-overlay-unpack"
		rm -rf "$RC_UNPACK"
		mkdir -p "$RC_UNPACK"
		tar -xzf "$IB_DIR/packages/$RC_IPK_NAME" -C "$RC_UNPACK" ./data.tar.gz
		tar -xzf "$RC_UNPACK/data.tar.gz" -C "$FILES_DIR"
		;;
esac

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
	EXTRA_IMAGE_NAME="zerotier-easytier-qw" > "$OUT_DIR/build.log" 2>&1
MAKE_STATUS=$?
set -e
tail -n 80 "$OUT_DIR/build.log" 2>/dev/null || cat "$OUT_DIR/build.log"

if [ "$MAKE_STATUS" -ne 0 ]; then
	echo "================================================================" >&2
	echo "ImageBuilder failed (exit $MAKE_STATUS)." >&2
	echo "If image size exceeds max image size, re-run with extra_packages:" >&2
	echo "  -luci-i18n-base-zh-cn -luci-i18n-firewall-zh-cn -luci-app-package-manager" >&2
	echo "================================================================" >&2
	exit "$MAKE_STATUS"
fi

FW_SRC="$(find "$WORK_DIR/bin" -type f -name "*${PROFILE}*squashfs-sysupgrade.bin" | sort | head -n 1)"
[ -n "$FW_SRC" ] || { ls -laR "$WORK_DIR/bin" 2>/dev/null || true; echo "ERROR: sysupgrade.bin not produced"; exit 1; }

echo "=== Verifying unpacked rootfs contents ==="
TARGET_ROOTFS="$(find "$IB_DIR/build_dir" -maxdepth 2 -type d -name "root-$BOARD" | head -n 1)"
[ -n "$TARGET_ROOTFS" ] || { echo "ERROR: unpacked rootfs directory not found"; exit 1; }

REQUIRED_FILES="
usr/bin/easytier-qw
usr/sbin/rust-vpn-mgr
usr/bin/zerotier-one
usr/bin/zerotier-cli
etc/init.d/easytier-qw
etc/config/easytier_qw
etc/init.d/zerotier
etc/config/zerotier
www/luci-static/resources/view/easytier-qw/index.js
www/luci-static/resources/view/zerotier/index.js
usr/share/luci/menu.d/rust-vpn-plugins.json
usr/share/rpcd/acl.d/rust-vpn-plugins.json
etc/uci-defaults/99-hc5611-wan-minimal
etc/uci-defaults/99-rust-vpn-plugins
usr/lib/opkg/status
"
for rel in $REQUIRED_FILES; do
	if [ ! -s "$TARGET_ROOTFS/$rel" ]; then
		echo "ERROR: missing or empty file in rootfs: $rel" >&2
		exit 1
	fi
done

for pkg in rust-vpn-plugins zerotier kmod-tun luci ca-bundle; do
	grep -q "^Package: ${pkg}$" "$TARGET_ROOTFS/usr/lib/opkg/status" || { echo "ERROR: package $pkg missing from opkg status database" >&2; exit 1; }
done

# Old easytier-mini must NOT be installed
if grep -q "^Package: easytier-mini$" "$TARGET_ROOTFS/usr/lib/opkg/status"; then
	echo "ERROR: old easytier-mini package still present" >&2
	exit 1
fi

find "$TARGET_ROOTFS/lib/modules" -name 'tun.ko*' | grep -q . || { echo "ERROR: tun.ko kernel module missing" >&2; exit 1; }
find "$TARGET_ROOTFS/etc/rc.d" -name '*easytier-qw' | grep -q . || { echo "ERROR: easytier-qw boot symlink missing" >&2; exit 1; }
find "$TARGET_ROOTFS/etc/rc.d" -name '*zerotier' | grep -q . || { echo "ERROR: zerotier boot symlink missing" >&2; exit 1; }

echo "=== Binary sizes in rootfs ==="
ls -lh "$TARGET_ROOTFS/usr/bin/easytier-qw" "$TARGET_ROOTFS/usr/sbin/rust-vpn-mgr" "$TARGET_ROOTFS/usr/bin/zerotier-one"

echo "=== Checking non-essential components are stripped ==="
for banned in miniupnpd luci-app-upnp luci-app-miniupnpd upnpd ppp ppp-mod-pppoe ttyd luci-app-ttyd luci-app-ddns easytier-mini; do
	if grep -q "^Package: ${banned}$" "$TARGET_ROOTFS/usr/lib/opkg/status"; then
		echo "ERROR: non-essential package $banned is still installed in rootfs" >&2
		exit 1
	fi
done
echo "Confirmed stripped: UPnP daemon (note libminiupnpc client lib is required by ZeroTier), PPP, ttyd, DDNS, USB"

FW_NAME="$(basename "$FW_SRC")"
cp "$FW_SRC" "$OUT_DIR/$FW_NAME"

SIZE_BYTES="$(stat -c%s "$FW_SRC")"
SIZE_KIB=$((SIZE_BYTES / 1024))
MAX_BYTES=$((MAX_IMAGE_KIB * 1024))
OVERLAY_FREE_KIB=$((MAX_IMAGE_KIB - SIZE_KIB))

if [ "$SIZE_BYTES" -gt "$MAX_BYTES" ]; then
	echo "ERROR: $FW_NAME exceeds HC5611 max size" >&2
	exit 1
fi

(cd "$OUT_DIR" && sha256sum "$FW_NAME" > sha256sums.txt && sha256sum -c sha256sums.txt)

cat > "$OUT_DIR/build-info.txt" <<EOF
Device:          HiWiFi HC5611 (极路由 GO / MT7628, 16MB Flash, 128MB RAM)
Target:          ImmortalWrt $IW_VERSION $BOARD/$SUBTARGET ($PROFILE)
EasyTier core:   pure-Rust source build $ET_QW_VERSION, Cargo features: quic,websocket,tun,smoltcp,aes-gcm,management (no-default-features) + runtime quic:// and wss:// only filter
Manager plugin:  rust-vpn-mgr v$RUST_VPN_MGR_VERSION (pure Rust std-only binary)
ZeroTier:        official ImmortalWrt zerotier package + pure-Rust backend & LuCI UI
RustClash:       $RC_TAG (included=$INCLUDE_RUSTCLASH)
PACKAGES:        $PACKAGES

Firmware file:   $FW_NAME
Firmware size:   $SIZE_BYTES bytes ($SIZE_KIB KiB)
Device max size: $MAX_BYTES bytes ($MAX_IMAGE_KIB KiB)
Est. free space for JFFS2 overlay: ~${OVERLAY_FREE_KIB} KiB
SHA256:          $(cut -d' ' -f1 "$OUT_DIR/sha256sums.txt")

Notes:
- First boot: physical Ethernet port is WAN (DHCP from upstream). Manage via Wi-Fi.
- Default Wi-Fi AP: SSID ImmortalWrt-GO, OPEN (no password, encryption none).
- Admin URL: http://192.168.254.254 (LAN subnet 192.168.254.0/24, DHCP enabled).
- EasyTier menu: Services -> EasyTier (only quic:// and wss:// addresses accepted).
- ZeroTier menu: Services -> ZeroTier (enter 16-hex Network ID, enable, save & apply).

Installed packages (from rootfs opkg database):
$(sed -n 's/^Package: /  - /p' "$TARGET_ROOTFS/usr/lib/opkg/status" | sort)
EOF

echo "=== Build succeeded ==="
head -n 32 "$OUT_DIR/build-info.txt"
