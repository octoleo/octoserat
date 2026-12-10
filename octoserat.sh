#!/usr/bin/env bash
# Compatibility entry point for existing checkouts. APT installs the executable.
set -eu
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec "$root/src/octoserat" configure "$@"
