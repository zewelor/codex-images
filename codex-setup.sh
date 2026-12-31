#!/bin/sh
set -eu

codex plugin marketplace add /opt/marketplace
codex plugin add engineering@zewelor

if [ "${HOME:-}" = /sandbox ] && [ "${CODEX_HOME:-}" = /sandbox/.codex ] &&
    [ ! -L "$CODEX_HOME/AGENTS.md" ]; then
    cp --update=none -T /opt/hbox/AGENTS.md "$CODEX_HOME/AGENTS.md"
fi
