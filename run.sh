#!/usr/bin/env bash
# Boot the guest. Options and environment: see scripts/run.sh.
exec "$(dirname "$0")/scripts/run.sh" "$@"
