# Privacy

XrayKeeper Tunnel has no accounts, ads, analytics or crash reporting. It sends nothing to the developers.

## What stays on the phone

- **Your access** (profiles, keys and subscription links) is in the iOS Keychain. It is available only on this phone.
- **QR codes** are read on the phone.
- **Reports** leave the phone only when you share them.

To delete your access, tap **Settings → Remove access from this phone** before you delete the app.

## Who the app talks to

| Who | When | Why |
| --- | --- | --- |
| Your VPN server | While the VPN is on | Carries your traffic. The person who runs it can see which servers you connect to, and decides what is recorded. |
| Your subscription server | When you add access and when the list updates | Gives the list of profiles |
| Cloudflare DNS, `1.1.1.1` | While the VPN is on, through the VPN | Finds the addresses of sites |
| `www.gstatic.com` and `cp.cloudflare.com` | While the VPN is on, through the VPN | Checks that the internet works |
| The two above and `www.apple.com` | While you collect a diagnostic report | Finds out which connections work |

The checks do not contain your access or a name.

## What a diagnostic report contains

The app and iOS versions, the phone model, the network type, the types of your profiles, check results, and the names of sites opened during the one-minute recording. Codes, keys, links and server addresses are removed.
