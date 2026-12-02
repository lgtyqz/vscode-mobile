#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-libgit2.sh
./scripts/build-linuxkit.sh
./scripts/build-workbench.sh
