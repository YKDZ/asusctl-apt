#!/usr/bin/env bash
set -euo pipefail

# Build a GPG-signed static APT repository suitable for GitHub Pages.
# Retains the latest KEEP_VERSIONS packages per suite to keep the gh-pages branch small forever.
#
# Usage:
#   packaging/publish-apt.sh --site-dir ./site --debs-dir ./incoming-debs \
#       --gpg-key-id <FPR> --repo-url https://ykdz.github.io/asusctl-apt \
#       [--keep-versions 2] [--origin "YKDZ asusctl APT"] [--label "asusctl-apt"]

SITE_DIR=""
DEBS_DIR=""
GPG_KEY_ID=""
GPG_PASSPHRASE="${APT_GPG_PASSPHRASE:-}"
REPO_URL="https://ykdz.github.io/asusctl-apt"
KEEP_VERSIONS=2
ORIGIN="YKDZ asusctl APT"
LABEL="asusctl-apt"
GITHUB_REPO="YKDZ/asusctl-apt"

while [ $# -gt 0 ]; do
    case "$1" in
        --site-dir)      SITE_DIR="$2"; shift 2 ;;
        --debs-dir)      DEBS_DIR="$2"; shift 2 ;;
        --gpg-key-id)    GPG_KEY_ID="$2"; shift 2 ;;
        --repo-url)      REPO_URL="${2%/}"; shift 2 ;;
        --keep-versions) KEEP_VERSIONS="$2"; shift 2 ;;
        --origin)        ORIGIN="$2"; shift 2 ;;
        --label)         LABEL="$2"; shift 2 ;;
        --github-repo)   GITHUB_REPO="$2"; shift 2 ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

if [ -z "$SITE_DIR" ] || [ -z "$DEBS_DIR" ] || [ -z "$GPG_KEY_ID" ]; then
    echo "Usage: $0 --site-dir <dir> --debs-dir <dir> --gpg-key-id <fpr> [--repo-url <url>]" >&2
    exit 1
fi

mkdir -p "$SITE_DIR/pool" "$SITE_DIR/dists"
SITE_DIR="$(realpath "$SITE_DIR")"
DEBS_DIR="$(realpath "$DEBS_DIR")"

# Copy incoming .deb files into pool/<suite>/ (expected structure: debs-dir/<suite>/*.deb)
shopt -s nullglob
for suite_dir in "$DEBS_DIR"/*/; do
    suite="$(basename "$suite_dir")"
    mkdir -p "$SITE_DIR/pool/$suite"
    for deb in "$suite_dir"*.deb; do
        cp -f "$deb" "$SITE_DIR/pool/$suite/"
    done
done

# Export ASCII-armored public key so clients always get the exact matching key.
gpg --batch --yes --armor --export "$GPG_KEY_ID" > "$SITE_DIR/gpg.asc"

# Clean old dists before regenerating metadata from scratch.
rm -rf "$SITE_DIR/dists"
mkdir -p "$SITE_DIR/dists"

gpg_sign() {
    local mode="$1"
    local input="$2"
    local output="$3"
    local args=(--batch --yes --digest-algo SHA256 --default-key "$GPG_KEY_ID" --output "$output")
    if [ -n "$GPG_PASSPHRASE" ]; then
        args+=(--pinentry-mode loopback --passphrase "$GPG_PASSPHRASE")
    fi
    if [ "$mode" = "clearsign" ]; then
        gpg "${args[@]}" --clearsign "$input"
    else
        gpg "${args[@]}" --armor --detach-sign "$input"
    fi
}

SUMMARY_ROWS=""
UPDATED_AT="$(date -u '+%Y-%m-%d %H:%M UTC')"

for pool_suite in "$SITE_DIR/pool"/*/; do
    suite="$(basename "$pool_suite")"
    debs=("$pool_suite"*.deb)
    if [ "${#debs[@]}" -eq 0 ]; then
        continue
    fi

    # Keep only the latest KEEP_VERSIONS per architecture using real Debian version comparison.
    python3 - "$pool_suite" "$KEEP_VERSIONS" << 'PYEOF'
import glob, os, subprocess, sys
from functools import cmp_to_key

pool_dir = sys.argv[1]
keep = int(sys.argv[2])

by_arch = {}
for path in glob.glob(os.path.join(pool_dir, "*.deb")):
    ver = subprocess.check_output(["dpkg-deb", "-f", path, "Version"], text=True).strip()
    arch = subprocess.check_output(["dpkg-deb", "-f", path, "Architecture"], text=True).strip()
    by_arch.setdefault(arch, []).append((ver, path))

def cmp_ver(a, b):
    va, vb = a[0], b[0]
    if va == vb:
        return 0
    r = subprocess.run(["dpkg", "--compare-versions", va, "gt", vb])
    return -1 if r.returncode == 0 else 1

for arch, items in by_arch.items():
    items.sort(key=cmp_to_key(cmp_ver))
    for ver, path in items[keep:]:
        print(f"Pruning old deb ({arch} {ver}): {os.path.basename(path)}")
        os.remove(path)
PYEOF

    # Detect all architectures present in this suite.
    ARCHES=()
    while IFS= read -r a; do
        [ -n "$a" ] && ARCHES+=("$a")
    done < <(
        for deb in "$pool_suite"*.deb; do
            dpkg-deb -f "$deb" Architecture
        done | sort -u
    )

    if [ "${#ARCHES[@]}" -eq 0 ]; then
        continue
    fi

    for arch in "${ARCHES[@]}"; do
        BIN_DIR="$SITE_DIR/dists/$suite/main/binary-$arch"
        mkdir -p "$BIN_DIR"
        (
            cd "$SITE_DIR"
            apt-ftparchive --arch "$arch" packages "pool/$suite" > "$BIN_DIR/Packages"
            gzip -9 -k -f "$BIN_DIR/Packages"
        )
    done

    ARCH_LIST="${ARCHES[*]}"
    RELEASE_FILE="$SITE_DIR/dists/$suite/Release"
    TMP_RELEASE="$(mktemp)"
    (
        cd "$SITE_DIR/dists/$suite"
        apt-ftparchive \
            -o "APT::FTPArchive::Release::Origin=${ORIGIN}" \
            -o "APT::FTPArchive::Release::Label=${LABEL}" \
            -o "APT::FTPArchive::Release::Suite=${suite}" \
            -o "APT::FTPArchive::Release::Codename=${suite}" \
            -o "APT::FTPArchive::Release::Architectures=${ARCH_LIST}" \
            -o "APT::FTPArchive::Release::Components=main" \
            -o "APT::FTPArchive::Release::Description=Automated Ubuntu APT repository for asusctl" \
            release . > "$TMP_RELEASE"
    )
    mv "$TMP_RELEASE" "$RELEASE_FILE"

    gpg_sign detach "$RELEASE_FILE" "$SITE_DIR/dists/$suite/Release.gpg"
    gpg_sign clearsign "$RELEASE_FILE" "$SITE_DIR/dists/$suite/InRelease"

    # Collect latest version for landing page summary
    LATEST_VER="$(
        python3 - "$pool_suite" << 'PYEOF'
import glob, os, subprocess, sys
from functools import cmp_to_key
items = []
for path in glob.glob(os.path.join(sys.argv[1], "*.deb")):
    ver = subprocess.check_output(["dpkg-deb", "-f", path, "Version"], text=True).strip()
    items.append(ver)
def cmp_ver(va, vb):
    if va == vb: return 0
    r = subprocess.run(["dpkg", "--compare-versions", va, "gt", vb])
    return -1 if r.returncode == 0 else 1
items.sort(key=cmp_to_key(cmp_ver))
print(items[0] if items else "none")
PYEOF
    )"
    SUMMARY_ROWS="${SUMMARY_ROWS}<tr><td><code>${suite}</code></td><td><code>${ARCH_LIST}</code></td><td><code>${LATEST_VER}</code></td></tr>"
done

# Disable Jekyll so GitHub Pages serves dotfiles/directories cleanly.
touch "$SITE_DIR/.nojekyll"

cat > "$SITE_DIR/index.html" << EOF
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>asusctl Ubuntu APT Repository</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; max-width: 820px; margin: 2.5rem auto; padding: 0 1.2rem; line-height: 1.6; color: #1f2328; }
    pre { background: #f6f8fa; padding: 1rem; border-radius: 8px; overflow-x: auto; font-size: 0.9rem; }
    code { background: #f6f8fa; padding: 0.15rem 0.35rem; border-radius: 4px; }
    pre code { background: none; padding: 0; }
    table { border-collapse: collapse; width: 100%; margin: 1rem 0; }
    th, td { border: 1px solid #d0d7de; padding: 0.5rem 0.75rem; text-align: left; }
    th { background: #f6f8fa; }
    .meta { color: #57606a; font-size: 0.9rem; }
  </style>
</head>
<body>
  <h1>asusctl Ubuntu APT Repository</h1>
  <p class="meta">Unofficial automated Ubuntu builds of <a href="https://github.com/OpenGamingCollective/asusctl">OpenGamingCollective/asusctl</a> (<code>asusctl</code>, <code>asusd</code>, <code>rog-control-center</code>). Updated: ${UPDATED_AT}.</p>

  <h2>Available Suites</h2>
  <table>
    <thead><tr><th>Suite</th><th>Architectures</th><th>Latest Version</th></tr></thead>
    <tbody>${SUMMARY_ROWS}</tbody>
  </table>

  <h2>Install / Upgrade via APT</h2>
  <pre><code>sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL ${REPO_URL}/gpg.asc | sudo tee /etc/apt/keyrings/asusctl-apt.asc &gt;/dev/null

SUITE=\$(. /etc/os-release &amp;&amp; echo "\$VERSION_CODENAME")
sudo tee /etc/apt/sources.list.d/asusctl-apt.sources &gt;/dev/null &lt;&lt;SOURCES
Types: deb
URIs: ${REPO_URL}
Suites: \${SUITE}
Components: main
Signed-By: /etc/apt/keyrings/asusctl-apt.asc
SOURCES

sudo apt update
sudo apt install asusctl</code></pre>

  <p class="meta">Source &amp; CI: <a href="https://github.com/${GITHUB_REPO}">github.com/${GITHUB_REPO}</a> &middot; Public Key: <a href="${REPO_URL}/gpg.asc">gpg.asc</a></p>
</body>
</html>
EOF

echo "==> APT repository generated successfully in ${SITE_DIR}"
