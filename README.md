# asusctl Ubuntu APT Repository

Unofficial, fully automated Ubuntu `.deb` builds and GPG-signed APT repository for [OpenGamingCollective/asusctl](https://github.com/OpenGamingCollective/asusctl) (`asusctl`, `asusd`, `asus-shutdown`, `asusd-user`, and `rog-control-center`).

> **Note:** Upstream `asusctl` relies on recent Linux kernel drivers (`asus-nb-wmi`, `asus-armoury`). This repository targets modern Ubuntu LTS releases (**Ubuntu 26.04 `resolute`** and newer). For older kernels or Ubuntu derivatives, upstream support is not guaranteed.

## Install & Auto-Update via APT

Run once to add the signing key and APT source:

```bash
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://ykdz.github.io/asusctl-apt/gpg.asc \
  | sudo tee /etc/apt/keyrings/asusctl-apt.asc >/dev/null

SUITE=$(. /etc/os-release && echo "$VERSION_CODENAME")
sudo tee /etc/apt/sources.list.d/asusctl-apt.sources >/dev/null <<EOF
Types: deb
URIs: https://ykdz.github.io/asusctl-apt
Suites: ${SUITE}
Components: main
Signed-By: /etc/apt/keyrings/asusctl-apt.asc
EOF

sudo apt update
sudo apt install asusctl
```

After this one-time setup, future upstream releases are picked up automatically via:

```bash
sudo apt update && sudo apt upgrade
```

Uninstall cleanly at any time:

```bash
sudo apt purge asusctl
```

## How It Works (Zero-Maintenance Design)

- **Daily upstream tracking:** GitHub Actions checks `OpenGamingCollective/asusctl` daily at `02:00 UTC` for new stable semver tags and skips work when already up to date.
- **Native container builds:** Each target Ubuntu release defined in [`suites.json`](suites.json) is compiled inside its matching official Ubuntu container image, using upstream's own `rust-toolchain.toml` via `rustup`.
- **Dynamic dependency & service detection:** `packaging/build-deb.sh` calculates shared library dependencies via `dpkg-shlibdeps` and auto-discovers systemd unit files from `make install`, avoiding brittle hard-coded lists.
- **Bounded repository size:** Historical `.deb` packages are archived on GitHub Releases; `gh-pages` keeps only the latest 2 versions per suite and force-pushes a single snapshot commit so repository size stays constant indefinitely.

## Adding a Future Ubuntu Release

Edit [`suites.json`](suites.json) to add a new suite entry (e.g., Ubuntu 28.04) and trigger the **Build and Publish asusctl APT** workflow manually with `force_rebuild: true`.
