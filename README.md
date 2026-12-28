<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/hero-light.svg">
    <img src="docs/screenshots/hero-dark.svg" width="100%" alt="XrayKeeper Tunnel for iOS: scan a code, press one button">
  </picture>
</h1>

<p align="center">
  <a href="https://github.com/agentram/xraykeeper-ios/stargazers"><img src="https://img.shields.io/github/stars/agentram/xraykeeper-ios?style=flat&logo=github&color=4c7dff" alt="GitHub stars"></a>
  <a href="https://github.com/agentram/xraykeeper-ios/actions/workflows/quality.yml"><img src="https://github.com/agentram/xraykeeper-ios/actions/workflows/quality.yml/badge.svg" alt="Quality"></a>
  <a href="docs/guide.md"><img src="https://img.shields.io/badge/platform-iOS%2016%2B-111a30" alt="XrayKeeper Tunnel for iOS"></a>
  <a href="https://github.com/agentram/xraykeeper-ios/commits/main"><img src="https://img.shields.io/github/last-commit/agentram/xraykeeper-ios?color=2fd98b" alt="Last commit"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-4c7dff" alt="License: Apache-2.0"></a>
</p>

**Connect to a private VPN with one button.** Scan the QR code you received, tap the button, and the app shows whether the internet really works through the VPN.

<p>
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/off-light.png">
    <img src="docs/screenshots/off-dark.png" width="270" alt="iPhone with the VPN off and a large round button">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/connected-light.png">
    <img src="docs/screenshots/connected-dark.png" width="270" alt="iPhone with the VPN on, connected to a demo server in Germany">
  </picture>
</p>

*The screenshots show demo servers in the iOS simulator.*

> [!TIP]
> **Got a QR code and want to connect today?** XrayKeeper Tunnel is not in the App Store yet. If your code or link starts with `vless://`, use a VPN app that supports VLESS: the [client guide](https://github.com/agentram/xraykeeper/blob/main/docs/clients.md#en-section-3) shows which one and how. A code that starts with `OT1:` works only in XrayKeeper Tunnel: ask the person who sent it for a `vless://` link.

Version **0.6.2**. [Build the app](#build-the-app) · [Connect](#connect) · [User guide](docs/guide.md) · [All documentation](docs/README.md)

> [!IMPORTANT]
> The app is **source code only**: there is no download. To install it on an iPhone, you need a Mac and a paid Apple Developer Program membership.

## What you need

- An iPhone with iOS 16 or later.
- Access to a VPN server: a QR code, a setup code or a link. XrayKeeper Tunnel does not sell or include VPN servers. Ask the person who runs your server, or [set up your own](https://github.com/agentram/xraykeeper).

## Build the app

XrayKeeper Tunnel is not in the App Store or TestFlight. You build it on a Mac.

**Try it in the simulator.** You need Xcode with an iOS simulator, XcodeGen, Go and Python 3.12+:

```sh
git clone https://github.com/agentram/xraykeeper-ios.git
cd xraykeeper-ios
python3 scripts/prepare_core.py
cd .build/core/apps/ios
./build-core.sh
xcodegen generate
open XrayKeeperTunnel.xcodeproj
```

Select an iPhone simulator in Xcode and press **Run**.

**Install it on an iPhone.** With a paid Apple Developer Program team, connect the phone and run `scripts/install_device.sh TEAM_ID`. Follow the [build guide](docs/build.md#install-on-an-iphone).

## Connect

1. Open the app and tap **Scan QR code**. If you have a code or a link, tap **Paste code or link**, then **Continue**.
2. Tap the round button. The first time, allow the VPN configuration when iOS asks.
3. Wait for **VPN is on** and "Internet works".

It does not connect? The app says why and offers the next profile. See [troubleshooting](docs/troubleshooting.md).

## What it does

- **Tells the truth about the connection.** It opens a test page through the VPN and shows when sites do not open.
- **Shows where you connect:** the country flag and the name of the server.
- **Keeps your access up to date.** With a subscription, new servers appear by themselves, and you see the end date and the traffic that is left.
- **Offers another way** when a network blocks one profile. You decide; it never switches by itself.
- **Helps to find a problem.** **Something not working?** makes a report without keys or server addresses. You choose whom to send it to.
- **No account, ads or analytics.** See [privacy](docs/privacy.md).

The app is in English, Russian and Chinese, with a dark and a light theme.

## The XrayKeeper projects

```mermaid
flowchart LR
  desk["Person who runs the server<br/>(XrayKeeper Desk or Core)"] -->|"sets up"| server["VPN server"]
  desk -.->|"QR code or link"| app["XrayKeeper Tunnel<br/>(this app)"]
  app -->|VPN| server
  server --> net["Internet"]
```

- [XrayKeeper Core](https://github.com/agentram/xraykeeper): the server software and its command line.
- [XrayKeeper Desk](https://github.com/agentram/xraykeeper-desk): a desktop app to manage servers and share access.
- [XrayKeeper Tunnel for Android](https://github.com/agentram/xraykeeper-android): the same app for Android.
- [Packages](https://github.com/agentram/homebrew-tap) for Homebrew and Scoop, and the [website](https://agentram.github.io/xraykeeper/).

## Help

- [Troubleshooting](docs/troubleshooting.md)
- The project is new. If something does not work, tell us your iPhone, the version and what happened: [bug reports](https://github.com/agentram/xraykeeper-ios/issues), or [questions](https://github.com/agentram/xraykeeper/discussions). Never post your QR code, setup code or link.
- [Security problems](SECURITY.md): report them privately.
- [Contributing](CONTRIBUTING.md) and [changelog](CHANGELOG.md)

## License

XrayKeeper Tunnel is licensed under the [Apache License 2.0](LICENSE), the same as XrayKeeper Core. It permits commercial use under its terms. Third-party components keep their own licenses; the build collects them in `ThirdPartyNotices.txt` inside the app.
