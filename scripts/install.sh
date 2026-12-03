#!/usr/bin/env bash
# Build, sign and install wreaper, then restart the LaunchAgent if it is loaded.
#
#   scripts/install.sh              # installs to /usr/local/bin
#   scripts/install.sh /opt/homebrew/bin
#
# The old binary is removed before the copy. Overwriting it in place keeps the
# inode, and the kernel's cached code signature for that inode no longer
# matches the new contents: launchd's next spawn fails with
# OS_REASON_CODESIGNING. A fresh inode gets a fresh signature check.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/.."

readonly DEFAULT_DIR="/usr/local/bin"
readonly LABEL="com.user.windowless-reaper"
readonly BIN=".build/release/wreaper"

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
if launchctl print "$service" >/dev/null 2>&1; then
    launchctl kickstart -k "$service"
    echo "restarted $service"
else
    echo "LaunchAgent not loaded; run 'wreaper install --user' to load it"
fi
