#!/usr/bin/env bash
# Push as ironloop-apps-bot using a short-lived installation token (never stored in git config).
set -euo pipefail
T=$(~/.config/ironloop-apps/token.sh)
AUTH=$(printf 'x-access-token:%s' "$T" | base64 -w0)
git -c credential.helper= -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $AUTH" push "$@"
