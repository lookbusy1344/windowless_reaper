#!/usr/bin/env bash
# Build, sign and install wreaper, then restart the LaunchAgent if it is loaded.
#
#   scripts/install.sh              # installs to /usr/local/bin
#   scripts/install.sh /opt/homebrew/bin
#
# The old binary is removed before the copy: the running daemon still maps it,
# and rewriting a mapped signed executable in place gets that process killed.
#
# The first launchd spawn of a replaced ad-hoc binary fails a launch constraint
# (OS_REASON_CODESIGNING); launchd retries after its throttle interval and the
# retry succeeds. The script waits for that before reporting.
#
# Each rebuild changes the binary's code hash, and macOS ties an ad-hoc
# binary's Accessibility grant to that hash. Re-grant after every install.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/.."

readonly DEFAULT_DIR="/usr/local/bin"
readonly LABEL="com.user.windowless-reaper"
readonly BIN=".build/release/wreaper"
readonly START_TIMEOUT_SECONDS=30

dest_dir="${1:-$DEFAULT_DIR}"
dest="$dest_dir/wreaper"
[[ -d "$dest_dir" ]] || { echo "install.sh: no such directory: $dest_dir" >&2; exit 2; }

scripts/dev-build.sh -c release
scripts/sign.sh

# Use sudo only when the target directory needs it.
as_owner() {
    if [[ -w "$dest_dir" ]]; then "$@"; else sudo "$@"; fi
}

as_owner rm -f "$dest"
as_owner install -m 755 "$BIN" "$dest"
echo "installed $("$dest" --version) to $dest"

service="gui/$(id -u)/$LABEL"
if ! launchctl print "$service" >/dev/null 2>&1; then
    echo "LaunchAgent not loaded; run 'wreaper install --user' to load it"
    exit 0
fi

launchctl kickstart -k "$service"
for ((elapsed = 0; elapsed < START_TIMEOUT_SECONDS; elapsed++)); do
    if launchctl print "$service" | grep -q -E '^[[:space:]]+state = running$'; then
        echo "restarted $service"
        cat <<MSG

Re-grant Accessibility for this build:
  Settings > Privacy & Security > System & App Protection Override
  remove 'wreaper', add $dest, then run:
  launchctl kickstart -k $service
Without it the log shows 'AX windows query failed ... -25211' and nothing is reaped.
'wreaper permissions check' from a terminal reports the terminal's grant, not the daemon's.
MSG
        exit 0
    fi
    sleep 1
done
echo "install.sh: $service not running after ${START_TIMEOUT_SECONDS}s; see 'launchctl print $service'" >&2
exit 1
