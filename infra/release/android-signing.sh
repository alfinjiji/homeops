#!/usr/bin/env bash
# One-time setup of the Android release signing key.
#
# Android installs an APK over an installed app only if both are signed with the
# same key. CI used to sign with a throwaway debug key (new on every run), so
# in-app "Update" failed with "App not installed". This creates one permanent key
# and stores it as GitHub Actions secrets that .github/workflows/release.yml uses.
#
#   ./infra/release/android-signing.sh            # needs keytool and `gh auth login`
#
# The keystore is written to ./homeops-release.keystore: BACK IT UP somewhere safe
# (password manager). Losing it means every phone must uninstall and reinstall once
# more. Never commit it.
set -euo pipefail
repo=${REPO:-alfinjiji/homeops}
ks=${KEYSTORE:-homeops-release.keystore}
alias=homeops

command -v keytool >/dev/null || { echo "keytool (a JDK) is required" >&2; exit 1; }
command -v gh >/dev/null || { echo "the GitHub CLI (gh) is required" >&2; exit 1; }
[[ ! -e $ks ]] || { echo "$ks already exists; refusing to overwrite it" >&2; exit 1; }

pw=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | head -c 24)
keytool -genkeypair -keystore "$ks" -alias "$alias" -keyalg RSA -keysize 2048 \
  -validity 10000 -storepass "$pw" -keypass "$pw" -dname "CN=HomeOps, O=Household" >/dev/null

gh secret set ANDROID_KEYSTORE_BASE64 -R "$repo" --body "$(base64 -w0 "$ks" 2>/dev/null || base64 "$ks" | tr -d '\n')"
gh secret set ANDROID_KEYSTORE_PASSWORD -R "$repo" --body "$pw"
gh secret set ANDROID_KEY_ALIAS -R "$repo" --body "$alias"
gh secret set ANDROID_KEY_PASSWORD -R "$repo" --body "$pw"

cat <<MSG

Done. Secrets are set on $repo.
Keystore: $(pwd)/$ks
Password: $pw
Save both now (password manager). They are not stored anywhere else.

The next release is signed with this key. Phones that have an older build
installed must uninstall and reinstall ONCE; every update after that works in place.
MSG
