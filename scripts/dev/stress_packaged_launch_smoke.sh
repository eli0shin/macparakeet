#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

repetitions="${1:-200}"
workers="${2:-8}"
if ! [[ "$repetitions" =~ ^[1-9][0-9]*$ && "$workers" =~ ^[1-9][0-9]*$ ]]; then
    echo "Usage: $0 [positive-repetitions] [positive-workers]" >&2
    exit 2
fi

test_name="test_packaged_launch_smoke_catches_prefixed_resource_bundle_failure"
log_dir="$(mktemp -d "${TMPDIR:-/tmp}/macparakeet-packaged-launch-smoke.XXXXXX")"
export test_name log_dir

# The child shell reads the exported variables inside this single-quoted program.
# shellcheck disable=SC2016
seq 1 "$repetitions" | xargs -P "$workers" -I{} bash -c '
    set +e
    python3 -m unittest discover -s scripts/ci -p test_ci.py -k "$test_name" \
        >"$log_dir/{}.log" 2>&1
    echo $? >"$log_dir/{}.status"
'

failures=0
for status_file in "$log_dir"/*.status; do
    if [[ "$(<"$status_file")" != "0" ]]; then
        failures=$((failures + 1))
    fi
done
passes=$((repetitions - failures))
echo "Packaged launch smoke stress: passes=$passes failures=$failures total=$repetitions workers=$workers"

if [[ "$failures" -gt 0 ]]; then
    echo "Failure logs: $log_dir" >&2
    for status_file in "$log_dir"/*.status; do
        if [[ "$(<"$status_file")" != "0" ]]; then
            first_log="${status_file%.status}.log"
            break
        fi
    done
    grep -E -A 3 'Error' "$first_log" >&2 || true
    exit 1
fi

rm -rf "$log_dir"
