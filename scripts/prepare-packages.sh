#!/bin/sh
# Package our prebuilt pure-Rust plugins into a custom .ipk feed for ImmortalWrt ImageBuilder.
set -eu

: "${IB_DIR:?IB_DIR must point to the extracted ImmortalWrt ImageBuilder directory}"
INCLUDE_RUSTCLASH="${INCLUDE_RUSTCLASH:-0}"
RUSTCLASH_VERSION="${RUSTCLASH_VERSION:-latest}"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/.work}"
DIST_DIR="$REPO_ROOT/dist-plugins"
PKG_WORK="$WORK_DIR/pkg-build"
rm -rf "$PKG_WORK"
mkdir -p "$PKG_WORK" "$IB_DIR/packages"

[ -s "$DIST_DIR/easytier-qw" ] || { echo "ERROR: missing prebuilt $DIST_DIR/easytier-qw (run scripts/build-rust-plugins.sh first)"; exit 1; }
[ -s "$DIST_DIR/rust-vpn-mgr" ] || { echo "ERROR: missing prebuilt $DIST_DIR/rust-vpn-mgr"; exit 1; }

echo "=== Building rust-vpn-plugins .ipk ==="
STAGE="$PKG_WORK/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -a "$REPO_ROOT/package/rust-vpn-plugins/root/." "$STAGE/"
mkdir -p "$STAGE/usr/bin" "$STAGE/usr/sbin"
cp "$DIST_DIR/easytier-qw" "$STAGE/usr/bin/easytier-qw"
cp "$DIST_DIR/rust-vpn-mgr" "$STAGE/usr/sbin/rust-vpn-mgr"

while IFS= read -r f; do
	[ -n "$f" ] || continue
	case "$f" in
		*usr/bin/easytier-qw|*usr/sbin/rust-vpn-mgr) continue ;;
	esac
	sed -i 's/\r$//' "$f"
	chmod 0644 "$f"
done <<EOF_FIND
$(find "$STAGE" -type f -exec printf '%s\n' {} +)
EOF_FIND
find "$STAGE" -type d -exec chmod 0755 {} +
chmod 0755 "$STAGE/usr/bin/easytier-qw" \
	"$STAGE/usr/sbin/rust-vpn-mgr" \
	"$STAGE/etc/init.d/easytier-qw" \
	"$STAGE/etc/uci-defaults/99-rust-vpn-plugins"

INSTALLED_KB="$(find "$STAGE" -type f -printf '%s\n' | awk '{s+=$1} END {printf "%d", (s+1023)/1024}')"
PKG_VER="1.0.0-1"
IPK_NAME="rust-vpn-plugins_${PKG_VER}_mipsel_24kc.ipk"

CTRL_DIR="$PKG_WORK/control"
mkdir -p "$CTRL_DIR"
cat > "$CTRL_DIR/control" <<EOF
Package: rust-vpn-plugins
Version: $PKG_VER
Depends: libc, kmod-tun, ca-bundle, zerotier
Section: net
Category: Network
Priority: optional
Maintainer: pure-rust-build
License: Apache-2.0
Architecture: mipsel_24kc
Installed-Size: $INSTALLED_KB
Description: Pure-Rust VPN management plugin (rust-vpn-mgr) and feature-trimmed EasyTier (QUIC/WSS only) with LuCI and ZeroTier management
EOF
printf '/etc/config/easytier_qw\n' > "$CTRL_DIR/conffiles"
cat > "$CTRL_DIR/postinst" <<'EOF'
#!/bin/sh
ROOT="${IPKG_INSTROOT:-}"
chmod 0755 "$ROOT/usr/bin/easytier-qw" "$ROOT/usr/sbin/rust-vpn-mgr" "$ROOT/etc/init.d/easytier-qw"
mkdir -p "$ROOT/etc/rc.d"
ln -sf ../init.d/easytier-qw "$ROOT/etc/rc.d/S95easytier-qw"
ln -sf ../init.d/zerotier "$ROOT/etc/rc.d/S90zerotier"
exit 0
EOF
chmod 0644 "$CTRL_DIR/control" "$CTRL_DIR/conffiles"
chmod 0755 "$CTRL_DIR/postinst"

OUTER="$PKG_WORK/outer"
mkdir -p "$OUTER"
printf '2.0\n' > "$OUTER/debian-binary"
tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$CTRL_DIR" -cf - ./control ./conffiles ./postinst | gzip -n -9 > "$OUTER/control.tar.gz"
tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$STAGE" -cf - . | gzip -n -9 > "$OUTER/data.tar.gz"
tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$OUTER" -cf - ./debian-binary ./data.tar.gz ./control.tar.gz | gzip -n -9 > "$IB_DIR/packages/$IPK_NAME"
echo "Built $IB_DIR/packages/$IPK_NAME ($(ls -lh "$IB_DIR/packages/$IPK_NAME" | awk '{print $5}'))"

RC_IPK_NAME=""
RC_TAG="not-installed"
if [ "$INCLUDE_RUSTCLASH" = "1" ] || [ "$INCLUDE_RUSTCLASH" = "true" ]; then
	echo "=== Downloading optional rustclash ipk ==="

	if [ -n "${GITHUB_TOKEN:-}" ]; then
		curl -fsSL --retry 5 -H "Authorization: Bearer $GITHUB_TOKEN" -H 'Accept: application/vnd.github+json' \
			"https://api.github.com/repos/longwudf/rustclash/releases/latest" > "$PKG_WORK/rc.json"
	else
		curl -fsSL --retry 5 -H 'Accept: application/vnd.github+json' \
			"https://api.github.com/repos/longwudf/rustclash/releases/latest" > "$PKG_WORK/rc.json"
	fi
	mapfile_py="$(python3 - "$PKG_WORK/rc.json" <<'PY'
import json, re, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
tag = r["tag_name"]
cands = []
for a in r.get("assets", []):
    m = re.match(r"^rustclash_(\d+)\.(\d+)\.(\d+)-(\d+)_mipsel_24kc\.ipk$", a["name"])
    if m:
        cands.append((tuple(int(x) for x in m.groups()), a["name"], a["browser_download_url"]))
cands.sort(key=lambda x: x[0])
sums = [a["browser_download_url"] for a in r["assets"] if a["name"] == "SHA256SUMS.txt"][0]
_, name, url = cands[-1]
print(name)
print(url)
print(sums)
print(tag)
PY
)"
	RC_IPK_NAME="$(printf '%s\n' "$mapfile_py" | sed -n '1p')"
	RC_IPK_URL="$(printf '%s\n' "$mapfile_py" | sed -n '2p')"
	RC_SUMS_URL="$(printf '%s\n' "$mapfile_py" | sed -n '3p')"
	RC_TAG="$(printf '%s\n' "$mapfile_py" | sed -n '4p')"
	mkdir -p "$PKG_WORK/rc"
	(
		cd "$PKG_WORK/rc"
		curl -fL --retry 5 --retry-all-errors -o "$RC_IPK_NAME" "$RC_IPK_URL"
		curl -fL --retry 5 --retry-all-errors -o SHA256SUMS.txt "$RC_SUMS_URL"
		grep -F "$RC_IPK_NAME" SHA256SUMS.txt | sha256sum -c -
	)
	cp "$PKG_WORK/rc/$RC_IPK_NAME" "$IB_DIR/packages/"
fi

rm -f "$IB_DIR/packages/Packages" "$IB_DIR/packages/Packages.gz"

ET_QW_BUILD_VER="$(cat "$DIST_DIR/ET_REF.txt" 2>/dev/null || printf '%s' "${ET_REF:-v2.7.2}")"
cat > "$WORK_DIR/plugin-versions.env" <<EOF
ET_QW_VERSION=$ET_QW_BUILD_VER
RUST_VPN_MGR_VERSION=1.0.0
ET_IPK_NAME=$IPK_NAME
RC_IPK_NAME=$RC_IPK_NAME
RC_TAG=$RC_TAG
EOF

echo "Local packages staged successfully."
