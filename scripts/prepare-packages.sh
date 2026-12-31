#!/bin/sh
# Download official prebuilt MIPS binaries and build a local .ipk feed for ImageBuilder.
set -eu

: "${IB_DIR:?IB_DIR must point to the extracted ImmortalWrt ImageBuilder directory}"
ET_MINI_VERSION="${ET_MINI_VERSION:-latest}"
RUSTCLASH_VERSION="${RUSTCLASH_VERSION:-latest}"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/.work}"
PKG_WORK="$WORK_DIR/pkg-build"
mkdir -p "$PKG_WORK" "$IB_DIR/packages"

api_get() {
	if [ -n "${GITHUB_TOKEN:-}" ]; then
		curl -fsSL --retry 5 --retry-all-errors \
			-H "Authorization: Bearer $GITHUB_TOKEN" \
			-H "Accept: application/vnd.github+json" \
			-H "X-GitHub-Api-Version: 2022-11-28" \
			"$1"
	else
		curl -fsSL --retry 5 --retry-all-errors \
			-H "Accept: application/vnd.github+json" \
			-H "X-GitHub-Api-Version: 2022-11-28" \
			"$1"
	fi
}

norm_tag() {
	case "$1" in
		"") printf '' ;;
		v*) printf '%s' "$1" ;;
		*) printf 'v%s' "$1" ;;
	esac
}

echo "=== [1/2] Preparing easytier-mini ==="
ET_JSON="$PKG_WORK/et-release.json"
if [ -z "$ET_MINI_VERSION" ] || [ "$ET_MINI_VERSION" = "latest" ]; then
	api_get "https://api.github.com/repos/EasyTier/easytier-mini/releases/latest" > "$ET_JSON"
else
	ET_REQ="$(norm_tag "$ET_MINI_VERSION")"
	api_get "https://api.github.com/repos/EasyTier/easytier-mini/releases/tags/$ET_REQ" > "$ET_JSON"
fi

ET_TAG="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["tag_name"])' "$ET_JSON")"
ET_ASSET="easytier-mini-linux-mipsel-${ET_TAG}.zip"
ET_ZIP_URL="$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); name=sys.argv[2]; urls=[a["browser_download_url"] for a in r["assets"] if a["name"]==name]; print(urls[0] if urls else "")' "$ET_JSON" "$ET_ASSET")"
ET_SUMS_URL="$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); urls=[a["browser_download_url"] for a in r["assets"] if a["name"]=="SHA256SUMS"]; print(urls[0] if urls else "")' "$ET_JSON")"

[ -n "$ET_ZIP_URL" ] || { echo "ERROR: Release $ET_TAG has no asset $ET_ASSET"; exit 1; }
[ -n "$ET_SUMS_URL" ] || { echo "ERROR: Release $ET_TAG has no SHA256SUMS asset"; exit 1; }

mkdir -p "$PKG_WORK/et"
cd "$PKG_WORK/et"
curl -fL --retry 5 --retry-all-errors -o "$ET_ASSET" "$ET_ZIP_URL"
curl -fL --retry 5 --retry-all-errors -o SHA256SUMS "$ET_SUMS_URL"
grep -E "easytier-mini-linux-mipsel-${ET_TAG}\.zip\$" SHA256SUMS | sha256sum -c -
rm -rf unpacked
mkdir -p unpacked
unzip -qo "$ET_ASSET" -d unpacked
ET_BIN="$(find unpacked -type f -name easytier-mini | head -n 1)"
[ -n "$ET_BIN" ] && [ -s "$ET_BIN" ] || { echo "ERROR: easytier-mini binary not found in zip"; exit 1; }

# Stage easytier-mini package (binary + UCI + procd + LuCI)
STAGE="$PKG_WORK/stage-easytier-mini"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -a "$REPO_ROOT/package/easytier-mini/root/." "$STAGE/"
mkdir -p "$STAGE/usr/bin"
cp "$ET_BIN" "$STAGE/usr/bin/easytier-mini"

# Normalize LF line endings and file permissions
while IFS= read -r -d '' f; do
	sed -i 's/\r$//' "$f"
	chmod 0644 "$f"
done <<EOF_FIND
$(find "$STAGE" -type f -exec printf '%s\n' {} +)
EOF_FIND
find "$STAGE" -type d -exec chmod 0755 {} +
chmod 0755 "$STAGE/usr/bin/easytier-mini" \
	"$STAGE/etc/init.d/easytier-mini" \
	"$STAGE/etc/uci-defaults/99-easytier-mini"

INSTALLED_KB="$(find "$STAGE" -type f -printf '%s\n' | awk '{s+=$1} END {printf "%d", (s+1023)/1024}')"
ET_PKG_VER="${ET_TAG#v}-1"
ET_IPK_NAME="easytier-mini_${ET_PKG_VER}_mipsel_24kc.ipk"

CTRL_SRC="$PKG_WORK/control-easytier-mini"
rm -rf "$CTRL_SRC"
mkdir -p "$CTRL_SRC"
cat > "$CTRL_SRC/control" <<EOF
Package: easytier-mini
Version: $ET_PKG_VER
Depends: libc, kmod-tun, ca-bundle
Section: net
Category: Network
Priority: optional
Maintainer: local build
License: Apache-2.0
Architecture: mipsel_24kc
Installed-Size: $INSTALLED_KB
Description: Compact EasyTier client with procd init and LuCI web UI for MT7628 routers
EOF
printf '/etc/config/easytier_mini\n' > "$CTRL_SRC/conffiles"
cat > "$CTRL_SRC/postinst" <<'EOF'
#!/bin/sh
ROOT="${IPKG_INSTROOT:-}"
chmod 0755 "$ROOT/usr/bin/easytier-mini" "$ROOT/etc/init.d/easytier-mini"
mkdir -p "$ROOT/etc/rc.d"
ln -sf ../init.d/easytier-mini "$ROOT/etc/rc.d/S95easytier-mini"
exit 0
EOF
chmod 0644 "$CTRL_SRC/control" "$CTRL_SRC/conffiles"
chmod 0755 "$CTRL_SRC/postinst"

OUTER="$PKG_WORK/ipk-outer"
rm -rf "$OUTER"
mkdir -p "$OUTER"
printf '2.0\n' > "$OUTER/debian-binary"
tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$CTRL_SRC" -cf - ./control ./conffiles ./postinst | gzip -n -9 > "$OUTER/control.tar.gz"
tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$STAGE" -cf - . | gzip -n -9 > "$OUTER/data.tar.gz"
tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$OUTER" -cf - ./debian-binary ./data.tar.gz ./control.tar.gz | gzip -n -9 > "$IB_DIR/packages/$ET_IPK_NAME"

echo "Built $IB_DIR/packages/$ET_IPK_NAME"
ls -lh "$IB_DIR/packages/$ET_IPK_NAME"

echo "=== [2/2] Downloading official rustclash ipk ==="
RC_JSON="$PKG_WORK/rc-release.json"
if [ -z "$RUSTCLASH_VERSION" ] || [ "$RUSTCLASH_VERSION" = "latest" ]; then
	api_get "https://api.github.com/repos/longwudf/rustclash/releases/latest" > "$RC_JSON"
else
	RC_REQ="$(norm_tag "$RUSTCLASH_VERSION")"
	api_get "https://api.github.com/repos/longwudf/rustclash/releases/tags/$RC_REQ" > "$RC_JSON"
fi

RC_TAG="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["tag_name"])' "$RC_JSON")"
RC_INFO="$(python3 - "$RC_JSON" <<'PY'
import json, re, sys
rel = json.load(open(sys.argv[1], encoding="utf-8"))
cands = []
for a in rel.get("assets", []):
    n = a["name"]
    m = re.match(r"^rustclash_(\d+)\.(\d+)\.(\d+)-(\d+)_mipsel_24kc\.ipk$", n)
    if m:
        key = tuple(int(x) for x in m.groups())
        cands.append((key, n, a["browser_download_url"]))
if not cands:
    sys.exit("ERROR: no mipsel_24kc .ipk asset found in this rustclash release")
cands.sort(key=lambda x: x[0])
_, name, url = cands[-1]
print(name)
print(url)
PY
)"
RC_IPK_NAME="$(printf '%s\n' "$RC_INFO" | sed -n '1p')"
RC_IPK_URL="$(printf '%s\n' "$RC_INFO" | sed -n '2p')"
[ -n "$RC_IPK_NAME" ] && [ -n "$RC_IPK_URL" ] || { echo "ERROR: Could not select a mipsel_24kc ipk asset from rustclash $RC_TAG"; exit 1; }
RC_SUMS_URL="$(python3 -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); urls=[a["browser_download_url"] for a in r["assets"] if a["name"]=="SHA256SUMS.txt"]; print(urls[0] if urls else "")' "$RC_JSON")"

mkdir -p "$PKG_WORK/rc"
cd "$PKG_WORK/rc"
curl -fL --retry 5 --retry-all-errors -o "$RC_IPK_NAME" "$RC_IPK_URL"
if [ -n "$RC_SUMS_URL" ]; then
	curl -fL --retry 5 --retry-all-errors -o SHA256SUMS.txt "$RC_SUMS_URL"
	grep -F "$RC_IPK_NAME" SHA256SUMS.txt | sha256sum -c -
else
	echo "WARNING: rustclash release $RC_TAG has no SHA256SUMS.txt; verifying package structure only"
	tar -tzf "$RC_IPK_NAME" >/dev/null
fi

cp "$RC_IPK_NAME" "$IB_DIR/packages/"
# Force ImageBuilder's package_reload to regenerate signed Packages / Packages.gz
rm -f "$IB_DIR/packages/Packages" "$IB_DIR/packages/Packages.gz"

cat > "$WORK_DIR/plugin-versions.env" <<EOF
ET_TAG=$ET_TAG
ET_IPK_NAME=$ET_IPK_NAME
RC_TAG=$RC_TAG
RC_IPK_NAME=$RC_IPK_NAME
EOF

echo "Packages prepared: easytier-mini $ET_TAG ($ET_IPK_NAME), rustclash $RC_TAG ($RC_IPK_NAME)"
