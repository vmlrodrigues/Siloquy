#!/bin/bash
# Generate the standard iPhone project. Only a first build needs the network.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --tests ) ]]; then
    echo "Usage: bash prepare.sh [--tests]" >&2
    exit 2
fi
bash Trials/fetch.sh --app
if [[ ${1:-} == --tests ]]; then bash Trials/run.sh --app; fi
python3 -B Distribution/prepare.py
xcodegen generate --spec project.yml
