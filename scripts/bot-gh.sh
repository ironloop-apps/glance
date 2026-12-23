#!/usr/bin/env bash
# Runs gh as ironloop-apps-bot (short-lived installation token), so Actions runs that are
# started, re-run or cancelled show the bot, never a personal account.
# Example: scripts/bot-gh.sh run rerun 123 -R ironloop-apps/ironloop
set -euo pipefail
GH_TOKEN=$(~/.config/ironloop-apps/token.sh) exec gh "$@"
