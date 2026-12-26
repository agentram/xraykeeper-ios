# Build from source

You need a Mac with:

- Xcode with the iOS SDK and an iOS simulator runtime
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), for example `brew install xcodegen`
- Go, the version in [`.go-version`](../.go-version)
- Python 3.12+ and Git

## Build for the simulator

From the repository root:

```sh
python3 scripts/prepare_core.py
cd .build/core/apps/ios
./build-core.sh
xcodegen generate
open XrayKeeperTunnel.xcodeproj
```

Select an iPhone simulator and press **Run**. To build without opening Xcode:

```sh
xcodebuild -project XrayKeeperTunnel.xcodeproj -scheme XrayKeeperTunnel \
  -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
```

`prepare_core.py` downloads the version of [XrayKeeper Core](https://github.com/agentram/xraykeeper) in `XRAYKEEPER_CORE_COMMIT` and puts this app's source next to it in `.build/core`. It stops if you have uncommitted changes. `build-core.sh` builds the Go library with the VPN engine.

In the simulator you can add access, choose profiles and see every screen. It cannot carry VPN traffic.

To open one screen with demo data, start a debug build with a fixture name from `apps/ios/App/UIFixture.swift`:

```sh
xcrun simctl launch booted io.github.agentram.xraykeeper.tunnel -ui-fixture country
```

## Install on an iPhone

> [!IMPORTANT]
> This has not been validated on a physical iPhone yet. If you try it, please [tell us the result](https://github.com/agentram/xraykeeper-ios/issues).

Apple allows VPN apps (the Network Extensions capability) only for teams in the **paid Apple Developer Program**. A free Personal Team cannot sign the app.

1. In **Xcode → Settings → Accounts**, sign in with the Apple Account of the team. Find the team ID at developer.apple.com under **Membership details**.
2. Connect the iPhone with a cable, unlock it and tap **Trust**.
3. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode** and restart it.
4. From the repository root, run:

   ```sh
   scripts/install_device.sh TEAM_ID
   ```

The script builds the app, lets Xcode create the App IDs and profiles, and installs it. It never asks for your Apple password. With several phones connected, add the device ID as the second argument.

If the App ID is not available for your team, use your own:

```sh
BUNDLE_ID=com.example.xraykeeper scripts/install_device.sh TEAM_ID
```

Keep the same team and ID for later installs, so the saved access stays on the phone.

## Test

```sh
scripts/check_local.sh
```

See [checks, packages and signing](release.md).
