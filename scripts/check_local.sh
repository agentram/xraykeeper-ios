#!/usr/bin/env bash
# Run the checks of the Quality and iOS workflows on this Mac.
# Requires Xcode with an iOS simulator runtime, XcodeGen, Go, Python 3.12+,
# actionlint and gitleaks. Set SIMULATOR_UDID to pick a simulator; otherwise
# the first available iPhone is used.
set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  echo "Run this script on macOS." >&2
  exit 1
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
core="$root/.build/core"
ios="$core/apps/ios"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/xraykeeper-ios-check.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT

step() { printf '\n==> %s\n' "$*"; }

post_status=0
for arg in "$@"; do
  case "$arg" in
    --post-status) post_status=1 ;;
    *) echo "Usage: $0 [--post-status]" >&2; exit 2 ;;
  esac
done

# With --post-status, a passing run posts a commit status on the tested pull
# request head. A failed run posts nothing.
require_pr_head() {
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "Commit or remove local changes before posting a status." >&2
    exit 1
  fi
  head="$(git rev-parse HEAD)"
  if [[ "$(gh pr view --json state,headRefOid -q '.state + " " + .headRefOid' 2>/dev/null || true)" != "OPEN $head" ]]; then
    echo "HEAD is not the pushed head of an open pull request; no status posted." >&2
    exit 1
  fi
}
if (( post_status )); then
  require_pr_head
  tested="$head"
fi

step "Repository quality"
# Require a version increase only for commits that are not yet on main and
# not from Dependabot, as the Quality workflow does.
base="$(scripts/release_base_version.sh)"
python3 -B scripts/check_release_metadata.py ${base:+--base-version "$base"}
python3 -B scripts/test_release_base_version.py
python3 -B scripts/test_mobile_artifact.py
actionlint
git archive HEAD | tar -xf - -C "$tmp"
gitleaks dir "$tmp" --redact=100 --no-banner

step "Prepare the pinned XrayKeeper source"
python3 scripts/prepare_core.py

step "Test the Go bridge"
go -C "$core" test ./mobile/androidbridge
go -C "$core" vet -tags ios ./mobile/androidbridge
# Engine restarts with the iOS file set, without async preemption from the first
# instruction: the macOS test binary can stall before the test sets it itself (#30).
GODEBUG=asyncpreemptoff=1 go -C "$core" test -tags ios -timeout 3m -count=1 -run '^TestEngineRestartsEndThePacketReader$' ./mobile/androidbridge

step "Scan Go bridge dependencies"
"$ios/build-core.sh" --audit-only

step "Build Xray for iOS and the simulator"
"$ios/build-core.sh"

step "Generate the iOS project"
(cd "$ios" && xcodegen generate)

device="${SIMULATOR_UDID:-$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for devices in json.load(sys.stdin)["devices"].values() for d in devices if d["name"].startswith("iPhone")))')}"

step "Run native tests on simulator $device"
(cd "$ios" && xcodebuild -project XrayKeeperTunnel.xcodeproj -scheme XrayKeeperTunnel \
  -configuration Debug -destination "id=$device" \
  -derivedDataPath DerivedData ARCHS=arm64 CODE_SIGNING_ALLOWED=NO test)

step "iOS checks passed for XrayKeeper Tunnel $(cat "$core/APP_VERSION")"

if (( post_status )); then
  require_pr_head
  if [[ "$head" != "$tested" ]]; then
    echo "HEAD changed during the checks; no status posted." >&2
    exit 1
  fi
  repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
  gh api "repos/$repo/statuses/$tested" -f state=success -f context=local/ios \
    -f description="iOS checks passed for XrayKeeper Tunnel $(cat "$core/APP_VERSION")" >/dev/null
  echo "Posted local/ios success on $tested"
fi
