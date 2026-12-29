#!/usr/bin/env bash
set -euo pipefail

# Build a Debian package for OpenGamingCollective/asusctl inside the target Ubuntu environment.
# Usage:
#   packaging/build-deb.sh --version 6.5.0 --suite resolute [--revision 1] [--arch amd64]
#                          [--src-dir /path/to/existing/asusctl] [--out-dir ./dist]
#                          [--skip-build]

UPSTREAM_REPO="https://github.com/OpenGamingCollective/asusctl.git"
VERSION=""
SUITE=""
REVISION="1"
ARCH=""
SRC_DIR=""
OUT_DIR="./dist"
MAINTAINER="YKDZ <3070799584@qq.com>"
SKIP_BUILD=0

while [ $# -gt 0 ]; do
    case "$1" in
        --version)    VERSION="$2"; shift 2 ;;
        --suite)      SUITE="$2"; shift 2 ;;
        --revision)   REVISION="$2"; shift 2 ;;
        --arch)       ARCH="$2"; shift 2 ;;
        --src-dir)    SRC_DIR="$2"; shift 2 ;;
        --out-dir)    OUT_DIR="$2"; shift 2 ;;
        --maintainer) MAINTAINER="$2"; shift 2 ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

if [ -z "$VERSION" ] || [ -z "$SUITE" ]; then
    echo "Usage: $0 --version <ver> --suite <codename> [--revision <rev>] [--out-dir <dir>]" >&2
    exit 1
fi

if [ -z "$ARCH" ]; then
    ARCH="$(dpkg --print-architecture)"
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(realpath "$OUT_DIR")"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

if [ -n "$SRC_DIR" ]; then
    SRC_DIR="$(realpath "$SRC_DIR")"
else
    SRC_DIR="$WORKDIR/asusctl"
    echo "==> Cloning upstream asusctl tag ${VERSION}..."
    git clone --depth 1 --branch "$VERSION" "$UPSTREAM_REPO" "$SRC_DIR"
fi

cd "$SRC_DIR"

if [ "$SKIP_BUILD" -eq 0 ]; then
    echo "==> Building asusctl ${VERSION}..."
    if [ ! -f "$SRC_DIR/rust-toolchain.toml" ] && [ ! -f "$SRC_DIR/rust-toolchain" ]; then
        if command -v rustup >/dev/null 2>&1; then
            rustup default stable
        fi
    fi
    make STRIP_BINARIES=1 build
fi

DEB_VERSION="${VERSION}-${REVISION}+${SUITE}1"
PKG_ROOT="$WORKDIR/pkg"
mkdir -p "$PKG_ROOT/DEBIAN"

echo "==> Staging installed files into ${PKG_ROOT}..."
make install DESTDIR="$PKG_ROOT"

# Compute shared library dependencies dynamically so library renames across Ubuntu releases never break packaging.
echo "==> Calculating runtime shared library dependencies..."
SHLIBS_DIR="$WORKDIR/shlibs-ctx"
mkdir -p "$SHLIBS_DIR/debian"
cat > "$SHLIBS_DIR/debian/control" << 'EOF'
Source: asusctl
Maintainer: YKDZ <3070799584@qq.com>

Package: asusctl
Architecture: any
EOF

BINARIES=()
while IFS= read -r -d '' f; do
    if [ -x "$f" ] && file -b "$f" 2>/dev/null | grep -q 'ELF' || [ -x "$f" ]; then
        BINARIES+=("$f")
    fi
done < <(find "$PKG_ROOT/usr/bin" -maxdepth 1 -type f -print0)

SHLIB_DEPS="$(
    cd "$SHLIBS_DIR"
    dpkg-shlibdeps -O "${BINARIES[@]}" 2>/dev/null | sed -n 's/^shlibs:Depends=//p'
)"

# Include core system daemons and dlopen'd Wayland/EGL runtime libraries used by rog-control-center.
BASE_DEPS="dbus, udev, libwayland-client0, libxkbcommon0, libegl1"
if [ -n "$SHLIB_DEPS" ]; then
    ALL_DEPS="${BASE_DEPS}, ${SHLIB_DEPS}"
else
    ALL_DEPS="${BASE_DEPS}"
fi

# Deduplicate dependency entries cleanly while preserving version constraints.
ALL_DEPS="$(python3 - "$ALL_DEPS" << 'PYEOF'
import sys
items = [x.strip() for x in sys.argv[1].split(",") if x.strip()]
seen = {}
order = []
for item in items:
    pkg = item.split()[0]
    if pkg not in seen:
        seen[pkg] = item
        order.append(pkg)
    elif "(" in item and "(" not in seen[pkg]:
        seen[pkg] = item
print(", ".join(seen[p] for p in order))
PYEOF
)"

INSTALLED_SIZE="$(du -sk "$PKG_ROOT/usr" | awk '{print $1}')"

# Discover all systemd unit files automatically so upstream service additions require zero script edits.
ENABLE_UNITS=()
RESTART_UNITS=()
if [ -d "$PKG_ROOT/usr/lib/systemd/system" ]; then
    while IFS= read -r -d '' unit_path; do
        unit_name="$(basename "$unit_path")"
        RESTART_UNITS+=("$unit_name")
        if grep -q '^\[Install\]' "$unit_path"; then
            ENABLE_UNITS+=("$unit_name")
        fi
    done < <(find "$PKG_ROOT/usr/lib/systemd/system" -maxdepth 1 -type f -name '*.service' -print0 | sort -z)
fi

ENABLE_UNITS_STR="${ENABLE_UNITS[*]:-}"
RESTART_UNITS_STR="${RESTART_UNITS[*]:-}"

echo "==> Discovered systemd units: restart=[${RESTART_UNITS_STR}], enable=[${ENABLE_UNITS_STR}]"

cat > "$PKG_ROOT/DEBIAN/control" << EOF
Package: asusctl
Version: ${DEB_VERSION}
Section: utils
Priority: optional
Architecture: ${ARCH}
Installed-Size: ${INSTALLED_SIZE}
Depends: ${ALL_DEPS}
Maintainer: ${MAINTAINER}
Homepage: https://github.com/OpenGamingCollective/asusctl
Description: ASUS laptop control daemon, CLI, and ROG Control Center
 Control ASUS ROG and TUF laptop hardware features on Linux including
 platform power profiles, custom fan curves, keyboard RGB lighting (Aura),
 battery charge limits, and asus-armoury firmware attributes.
 .
 Built automatically from upstream OpenGamingCollective/asusctl ${VERSION}
 for Ubuntu (${SUITE}).
EOF

cat > "$PKG_ROOT/DEBIAN/postinst" << EOF
#!/bin/sh
set -e
if [ "\$1" = "configure" ]; then
    udevadm control --reload-rules 2>/dev/null || true
    if [ -d /run/systemd/system ]; then
        systemctl daemon-reload 2>/dev/null || true
        for unit in ${ENABLE_UNITS_STR}; do
            systemctl enable "\$unit" 2>/dev/null || true
        done
        for unit in ${RESTART_UNITS_STR}; do
            systemctl restart "\$unit" 2>/dev/null || true
        done
    fi
    update-desktop-database -q /usr/share/applications 2>/dev/null || true
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
fi
exit 0
EOF

cat > "$PKG_ROOT/DEBIAN/prerm" << EOF
#!/bin/sh
set -e
if [ "\$1" = "remove" ] && [ -d /run/systemd/system ]; then
    for unit in ${ENABLE_UNITS_STR}; do
        systemctl disable --now "\$unit" 2>/dev/null || true
    done
    for unit in ${RESTART_UNITS_STR}; do
        systemctl stop "\$unit" 2>/dev/null || true
    done
fi
exit 0
EOF

cat > "$PKG_ROOT/DEBIAN/postrm" << 'EOF'
#!/bin/sh
set -e
udevadm control --reload-rules 2>/dev/null || true
if [ -d /run/systemd/system ]; then
    systemctl daemon-reload 2>/dev/null || true
fi
update-desktop-database -q /usr/share/applications 2>/dev/null || true
gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor 2>/dev/null || true
if [ "$1" = "purge" ]; then
    rm -rf /etc/asusd
fi
exit 0
EOF

chmod 0644 "$PKG_ROOT/DEBIAN/control"
chmod 0755 "$PKG_ROOT/DEBIAN/postinst" "$PKG_ROOT/DEBIAN/prerm" "$PKG_ROOT/DEBIAN/postrm"

DEB_PATH="${OUT_DIR}/asusctl_${DEB_VERSION}_${ARCH}.deb"
echo "==> Building ${DEB_PATH}..."
dpkg-deb --root-owner-group --build "$PKG_ROOT" "$DEB_PATH"

echo "==> Built package info:"
dpkg-deb --info "$DEB_PATH"
