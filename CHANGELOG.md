# Changelog

## 0.6.2

- The README says clearly that the app is source code only. The app itself is the same as 0.6.1.

## 0.6.1

- The diagnostic report stays readable when a subscription link has ordinary values such as `raw=true` or a number. Links, keys, IDs and server names are still removed, also when they are nested or escaped.

## 0.6.0

- O Tunnel is now XrayKeeper Tunnel, with a new icon. Servers, links and subscriptions work as before.
- The bundle ID changed, so this version installs next to O Tunnel, without your access. Add your subscription or link once in the new app. A setup code works only once: if you used one, ask for a new code.
- Build with XrayKeeper Core 2.1.0. The VPN engine is the same as in 0.5.4.

## 0.5.4

- The app checks the certificate of a TLS server against the system certificates, as in 0.5.2. The engine in 0.5.3 used only its own list, so a server with a private certificate stopped connecting.
- A diagnostic report of a phone with a new REALITY link is complete again. In 0.5.3 the app took the value of the new parameter for a secret and removed every "true" from the report.

## 0.5.3

- REALITY links and subscriptions from OVPN Core 1.22.0 and later work. They carry a new parameter, `support-x25519mlkem768`, and earlier versions of the app reject them as unsupported.
- Build with OVPN Core 1.23.0 (`77384be`) and Xray 26.12.22. A server on this Xray refuses apps with an engine older than 26.3.27. Saved profiles and the selected one stay as they are.
- The engine has its own network stack, so the app no longer contains gVisor, and the build no longer patches the engine.
- The README names no apps of other projects; the client guide of OVPN Core shows how to connect without O Tunnel.

## 0.5.2

- Update the build tools: the Go mobile bindings and the vulnerability scanners. The app itself does not change and embeds the same Core.

## 0.5.1

- Rewrite the README and the documentation for new users: what works today and what is not validated, how to get the app and connect, a user guide, troubleshooting, privacy and a build guide, with screenshots. The guide from `apps/ios/README.md` is now in `docs/`. The app itself does not change.
- Release the source code under the Apache License 2.0, the same as OVPN Core, in place of the non-commercial license. Third-party components keep their own licenses.
- The app carries the license notices of the software compiled into it (`ThirdPartyNotices.txt`).

## 0.5.0

- The home screen shows the flag of the country the VPN connects to, next to the server name, when the profile name starts with one, as Core 1.21.0 publishes it. VoiceOver reads the country in words. Names without a flag look as before.
- Add the Trivy scan that Core runs: monthly and by hand while the repository is private, for every change once it is public.

## 0.4.2

- The power symbol on the connect button no longer has an extra line between its stem and its ring.
- Traffic amounts use the units of the language chosen in the app ("12 ГБ" in Russian), not only of the phone's language.
- `scripts/check_local.sh` no longer stalls now and then before the engine restart test starts.

## 0.4.1

- Opening the app while the VPN reconnects after a network change, or while iOS starts it from Settings, shows the reconnect or the connect with a button to turn it off instead of "VPN is off". A refresh in that state switches the running VPN as it does when the app started it.
- A reconnect after a network change that iOS reports as done at once is checked instead of staying on **Reconnecting**. A connect or switch that waits for a network again after a failed attempt is no longer ended by the tunnel's own status changes meanwhile.
- Cancelling a connect or a profile switch while the phone has no network ends the wait at once. Before, it woke when the network returned and could race the newer connect.
- Settings rows use the Desk surface color in both themes, and the **Updated** line shows one time unit ("2 hr. ago"), like the check time on Home.
- `scripts/install_device.sh TEAM_ID` builds a signed Release build and installs it on a connected iPhone. The Packet Tunnel needs a paid Apple Developer Program team; the README lists the one-time steps. The app's bundle ID is the `OVPN_BUNDLE_ID` build setting, and the app finds its extension from its own bundle ID.
- The tunnel extension's start and restart rules live in one part with unit tests: the restart deadline, the 1 s wait before a network loss counts, settings kept for the same server, and turning the VPN off on failures a retry cannot fix. Behaviour is unchanged.
- `scripts/check_local.sh` runs the engine restart test. It stalled in a macOS test binary because of Go's asynchronous preemption signals, not the restart path; it now runs itself in a child process with `GODEBUG=asyncpreemptoff=1`.
- The QR image test passes on the hosted iOS workflow (`macos-15`, Xcode 16.4, iOS 18.5). Its earlier failures came before the Core Image fallback for a Vision run that finds no code.

## 0.4.0

- New look in the OVPN Desk colors. Dark by default; Light and Same as phone in Settings → Appearance.
- The home screen is one button with a state ring, a status line with the last check, a **This phone → profile** line and profile chips. Problems appear in place with one next step.
- **Something not working?** collects a diagnostic report in one tap; Help keeps the full report.
- The app reads the access end date and traffic from `Subscription-Userinfo` and the reason from `OVPN-Subscription-Reason`. It warns before access ends or the traffic limit is reached, and shows when access has ended. Withdrawn access turns the VPN off and keeps the saved profiles. A date that has passed on the phone only warns.
- Settings group access, appearance, help and versions. Onboarding asks for a QR code or a pasted code.
- Animations follow Reduce Motion; icons follow the text size; every control has an accessibility identifier.

## 0.3.5

- A connect, profile switch or reconnect settles within one 25 s budget. Up to three tries (pauses 0 / 1 / 3 s) run inside it without interim errors; with no network the app waits before the budget starts.
- The app reads the tunnel's reason and shows one plain message: no internet, server not found, server not answering, sites do not open through the server, another VPN took over, or the profile cannot start.
- A failed first connect or switch turns the VPN off, so the regular internet works, and offers **Try ⟨next profile⟩** (button only; encrypted profiles first) and **Try again**.
- While connected the app checks HTTPS every 60 s against two targets, repeats a failed check after 10 s and reconnects once before it shows **Sites do not open**. A VPN that already worked keeps its route and retries quietly.
- A change of the phone's network restarts the engine on the new network instead of turning the VPN off.
- Choosing another profile while connected switches the running VPN; switching to an unencrypted profile asks first.
- A refresh that removes the selected profile selects the profile with the same name, or the first one. While the app is open a running VPN continues with it, unless it does not encrypt traffic; a refresh in the background turns the VPN off as before.
- **Try ⟨next profile⟩** asks first when that profile does not encrypt traffic.
- Each engine run gets its own packet socket, and stopping the engine ends its packet reader. Repeated restarts no longer leave readers behind in the tunnel extension.
- A restart to the same server keeps the tunnel's network settings, and a network drop shorter than 1 s is ignored.
- A failure that a retry cannot fix (invalid profile, engine configuration) turns the VPN off from the tunnel itself.

## 0.3.4

- Build with OVPN Core 1.18.2 and Go 1.27.5. This picks up the fixes for
  GO-2026-7051 (`golang.org/x/net`) and GO-2026-7052 (Go standard library).
  Xray stays at the same version.

## 0.3.3

- The simulator app built by Actions is kept for 3 days instead of 90.

## 0.3.2

- Sniff HTTP, TLS and QUIC server names in the tunnel so the server resolves them. Browsers that picked an IPv6 address no longer get an empty response from servers with IPv4-only egress.
- The Quality workflow no longer requires a version increase on Dependabot pull requests, matching `scripts/check_local.sh`.

## 0.3.1

- `scripts/check_local.sh` no longer requires a version increase on Dependabot pull requests, matching the Quality workflow; every other check still runs.

## 0.3.0

- Collect a diagnostic report from Help: one button runs a connection check against fixed public targets, records host names, ports and outcomes of connections opened through the VPN for up to a minute, and builds one JSON file with a short summary on top.
- The report covers app, Core pin and Xray versions, device and network facts, imported and rejected profiles, the last subscription refresh, the tunnel start timeline, per-session traffic and redacted engine log lines.
- Access data is removed automatically: profile links, user IDs, keys, server addresses, subscription URLs and access codes; IP addresses become their family. The file stays on the phone until it is shared.
- The tunnel extension keeps its last start timeline and engine snapshot, so a failed start can still be reported.

## 0.2.2

- Build with OVPN Core 1.14.2.

## 0.2.1

- Local checks on `main` or a merged commit no longer fail the version step; the increase is required only for commits not yet on `main`.

## 0.2.0

- Connect with XHTTP profiles from OVPN Core: XHTTP with VLESS Encryption, and plain XHTTP as a fallback for networks that block the other profiles.
- Add an end-to-end bridge test for both XHTTP profiles through the protected socket dialer.
- Read setup QR images with Core Image when Vision finds no code, as on some simulator runtimes.

## 0.1.3

- Run the macOS iOS workflow on demand only; run the Quality and iOS checks locally with `scripts/check_local.sh`.
- `scripts/check_local.sh --post-status` posts a `local/ios` commit status on the tested PR head when every check passes.

## 0.1.2

- Update GitHub issue and pull request templates to record ownership, review decisions, and release evidence.

## 0.1.1

- Update the pinned GitHub Actions Go setup action.
- Run validation and build downloadable development packages before merge.

## 0.1.0

- Activate with a one-time code or HTTPS subscription, refresh profiles automatically, and migrate saved profiles from the retired account flow.
- Use VLESS TCP/TLS or TCP/REALITY Vision with UDP/443 enabled in the runtime.
- Choose a profile from the connection screen and use localized help in English, Russian, or Simplified Chinese.
- Restart HTTPS checks after the system restores the VPN. Use the standard dual-stack route configuration.
- Import QR codes from the camera or photos, and share a local connection report from Help.
- Build iOS independently against the pinned OVPN Core.
