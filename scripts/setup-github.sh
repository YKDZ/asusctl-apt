#!/usr/bin/env bash
set -euo pipefail

# One-time bootstrap script to create the GitHub repo, generate a dedicated RSA-4096
# APT signing key, upload the private key to GitHub Actions Secrets, push main,
# enable GitHub Pages on gh-pages, and trigger the initial release build.
#
# Usage:
#   ./scripts/setup-github.sh [owner/repo]

REPO="${1:-YKDZ/asusctl-apt}"
KEY_NAME="asusctl Ubuntu APT Repository"
KEY_EMAIL="3070799584@qq.com"

command -v gh >/dev/null || { echo "gh CLI is required." >&2; exit 1; }
command -v gpg >/dev/null || { echo "gpg is required." >&2; exit 1; }

gh auth status >/dev/null || { echo "Please run 'gh auth login' first." >&2; exit 1; }

if ! gh repo view "$REPO" >/dev/null 2>&1; then
    echo "==> Creating public GitHub repository ${REPO}..."
    gh repo create "$REPO" --public \
        --description "Automated Ubuntu APT repository for OpenGamingCollective/asusctl" \
        --homepage "https://$(echo "${REPO%%/*}" | tr '[:upper:]' '[:lower:]').github.io/${REPO#*/}"
else
    echo "==> Repository ${REPO} already exists."
fi

if ! git remote get-url origin >/dev/null 2>&1; then
    git remote add origin "git@github.com:${REPO}.git"
fi

echo "==> Pushing main branch..."
git push -u origin main

if gh secret list --repo "$REPO" | awk '{print $1}' | grep -qx 'APT_GPG_PRIVATE_KEY'; then
    echo "==> Secret APT_GPG_PRIVATE_KEY already exists; keeping existing signing key."
else
    echo "==> Generating dedicated RSA-4096 GPG signing key in isolated temporary keyring..."
    TMP_GPG="$(mktemp -d)"
    chmod 700 "$TMP_GPG"
    trap 'rm -rf "$TMP_GPG"' EXIT

    GNUPGHOME="$TMP_GPG" gpg --batch --passphrase '' --quick-generate-key \
        "${KEY_NAME} <${KEY_EMAIL}>" rsa4096 sign never

    FPR="$(GNUPGHOME="$TMP_GPG" gpg --list-secret-keys --with-colons | awk -F: '$1=="fpr"{print $10; exit}')"
    echo "==> Generated signing key fingerprint: ${FPR}"

    GNUPGHOME="$TMP_GPG" gpg --batch --armor --export-secret-keys "$FPR" \
        | gh secret set APT_GPG_PRIVATE_KEY --repo "$REPO"
    echo "==> Uploaded APT_GPG_PRIVATE_KEY to GitHub Actions Secrets (local temp keyring will be deleted)."
fi

echo "==> Triggering initial workflow run..."
gh workflow run build-and-publish.yml --repo "$REPO"

echo "==> Done! Once the first workflow run publishes the gh-pages branch, enable GitHub Pages on gh-pages (root) if not auto-enabled."
