# Checks, packages and signing

For maintainers and contributors. To build the app for yourself, see [build from source](build.md).

`VERSION` is the application version. Keep it aligned with the first numbered
changelog entry and the README. The pinned XrayKeeper core has its own version.
Before distribution, pin the matching published core release and repeat the
simulator and signed device checks.

## Checks

```sh
python3 -B scripts/check_release_metadata.py
git diff --check HEAD
actionlint
```

On a Mac, run the checks of the Quality and iOS workflows from a clean commit:

```sh
scripts/check_local.sh
```

The script runs the repository checks, prepares the pinned core, tests and
scans the Go bridge, restarts the engine nine times with the iOS file set to check
that each stop ends its packet reader, builds the iOS core, generates the project and runs XCTest
on the first available iPhone simulator. Set `SIMULATOR_UDID` to choose
another one. It ends with `iOS checks passed`.

XCTest covers setup codes, QR import and the connection timelines on a virtual
clock (25 s budget, quiet retries, 60 s / 10 s checks, switch, network change). The tunnel extension's
rules run on a fake host: start and restart deadlines, the 1 s network-loss
debounce, settings kept for the same server and turning off on permanent failures. Packaging verifies both bundle versions
and configuration before archiving the simulator app. Simulator tests cover app behavior.
Device provisioning, Packet Tunnel egress, and TestFlight remain device release
checks. On a signed device, also test startup with slow DNS or an unreachable
first address, cancellation during startup, switching profiles while connected,
a Wi-Fi to mobile data change while connected, the reason shown after a failed
start, starting from system Settings, and refreshing after activation on another device.

## GitHub Actions

Run the local checks before pushing. Scan the staged changes with
`gitleaks git --staged --redact=100 --no-banner` before committing.
**Repository Quality** runs on Linux for ready PRs into `main`. Hosted macOS
runners are expensive, so the **iOS** workflow runs on demand only. Run it
manually with `test`, `package` or `all` when a hosted check or a downloadable
simulator archive is needed. The QR image test reads codes with Vision and, when
Vision finds none, with Core Image, because some simulator runtimes find
nothing with Vision. It passes on the hosted `macos-15` image (Xcode 16.4,
iOS 18.5). The package verifies the versioned simulator app
and links it from the run summary. Installing on a physical iPhone requires a
separately signed build.

### Pull request flow

1. Open the PR as a draft. Draft PRs run no jobs.
2. Push, then run `scripts/check_local.sh --post-status` on the PR head. When
   every check passes on a clean tree, it posts a `local/ios` commit status on
   that commit; a failed run posts nothing. Without the flag, it writes
   nothing to GitHub.
3. Mark the PR ready right before merge so CI runs once.

## Build inputs and privacy

| Input | Where it belongs |
| --- | --- |
| `XRAYKEEPER_IOS_BUILD_NUMBER` | GitHub Actions variable. Defaults to 4 for development. Advance it for each store upload. |
| Signing material (distribution certificate, provisioning profiles, and App Store Connect API private key) | Environment Secrets for a trusted, signed release job. Import into temporary storage and clean up after signing. |
| Private endpoints, VPN keys, activation codes, and device receipts | Server-side or provisioned to the intended user at runtime. Keep them out of build inputs, app bundles, logs, and fixtures. |

Development builds require no signing or service secrets. When creating a
signed distribution job, restrict its dedicated `release` Environment to the intended release
branches or tags. It currently permits `main`. Separate it from PR code and
caches. Upload only the resulting package. Current CI uploads development artifacts only.

### Subscription testing

Use a dedicated booted simulator for the local HTTPS scenario. Prepare the
core and generate the Xcode project, then run:

```sh
cd .build/core/apps/ios
./test-subscriptions.sh <simulator-udid>
```

The script installs a temporary fixture CA on that simulator and starts a
loopback HTTPS service. XCTest covers import, restart, a failed refresh,
removal of the chosen profile during refresh and revocation. Use a clean
simulator for repeated first-run tests. A signed iPhone build is required to
test VPN egress.
