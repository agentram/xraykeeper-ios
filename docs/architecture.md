# Architecture

```mermaid
flowchart LR
  subgraph phone["iPhone"]
    app["App<br/>SwiftUI"]
    keychain[("Shared Keychain<br/>access")]
    ext["Packet Tunnel<br/>Network Extension"]
    bridge["Go library<br/>Xray engine"]
  end
  other["Other apps"] -->|traffic| ext
  app --> keychain
  ext --> keychain
  app -->|"connect, switch"| ext
  ext --> bridge
  bridge --> server["VPN server"]
```

| Part | Where | Responsibility |
| --- | --- | --- |
| App | `apps/ios/App` | Access, profiles, status, checks and reports |
| Packet Tunnel | `apps/ios/Tunnel` | Owns the tunnel, starts and restarts the engine |
| Shared code | `apps/ios/Shared` | Keychain storage, connection rules and tunnel diagnostics |
| Go library | `mobile/androidbridge` | Reads profiles, runs Xray, removes private data from reports. The name is historical: iOS uses it too. |
| XrayKeeper Core | `XRAYKEEPER_CORE_COMMIT` | Pinned Core source with the Xray version |

The app source and Core are combined only in the ignored `.build/core` folder.

## Connection rules

- **One attempt takes up to 25 seconds**, with up to three quiet tries. If it fails, the VPN turns off and the app shows one reason.
- **While connected,** the app opens an HTTPS test page every 60 seconds. It repeats a failed check after 10 seconds and reconnects once before it shows a problem.
- **The app never changes the profile by itself.** It offers encrypted profiles first and one without encryption last.
- **A network change** restarts the engine on the new network. Without a network, the tunnel waits.
- **Only the server can end access.** It sends `Subscription-Userinfo` with the traffic and the end date, and `OVPN-Subscription-Reason` with an empty list. A date that has passed by the phone's clock shows a warning and does not block connecting.

## Network

- The tunnel takes IPv4 and IPv6. Sites that have only IPv6 need IPv6 on the VPN server.
- DNS goes to `1.1.1.1` through the tunnel.

## Data and diagnostics

- The app and the extension share access through one Keychain group. The items stay on this device and can be read after the first unlock.
- The extension answers the app with a live snapshot and saves the last one to the Keychain item `tunnel-diagnostics`. A failed start can therefore still be reported.
- Reports are built on the phone. See [privacy](privacy.md).
- Installing a new version with the same team, bundle ID and Keychain group keeps the saved access.
