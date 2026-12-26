# User guide

- [Add access](#add-access)
- [Connect and disconnect](#connect-and-disconnect)
- [Change the profile](#change-the-profile)
- [End date and traffic](#end-date-and-traffic)
- [Settings](#settings)
- [Something not working?](#something-not-working)

## Add access

You get access from the person who runs the VPN server. It can be:

| What you have | What to do | What it is |
| --- | --- | --- |
| QR code | **Scan QR code**, or **Choose a QR image** for a picture saved on this phone | Any of the kinds below |
| Setup code | **Paste code or link** | Works once, for one phone, for 30 minutes |
| Subscription link, `https://…` | **Paste code or link** | Keeps your list of servers up to date |
| Single profile, `vless://…` | **Paste code or link** | One connection that does not update by itself |

Treat a code or link like a password: anyone who has it can use your access.

## Connect and disconnect

Tap the round button. The first time, iOS asks to add a VPN configuration. It is needed to send the phone's traffic through the server.

| Status | Meaning |
| --- | --- |
| **VPN is on** | A test page opened through the VPN |
| **Sites do not open** | The VPN is on, but the test page did not open |
| **Reconnecting…** | The network changed or the connection was lost |
| **Waiting for internet…** | The phone has no Wi-Fi or mobile data |
| **Could not connect** | The VPN is off and your regular internet works |

Connecting takes up to 25 seconds. While the VPN is on, the app repeats the test every minute.

## Change the profile

A profile is one way to connect: a server and a connection method. The line under the button shows the current one, with the flag of its country when the server gives it.

Tap another name under **Profile**. If the VPN is on, it switches without turning off.

If a profile does not work, the app names the reason and offers another with **Try**. It never switches by itself.

A profile with an open lock is not encrypted: your network can see which sites you open. Use it only if the others do not work. The app asks before it switches to one.

## End date and traffic

With a subscription, the home screen warns you 7 days before your access ends and when 80% of the traffic is used. **Settings → Access** always shows both. To extend access, ask the person who gave it to you. You do not need a new code.

## Settings

| Section | What is there |
| --- | --- |
| **Access** | **Update** gets new servers now. The app also does this by itself about every 6 hours, when iOS allows it. **Add access** adds a new code or link. |
| **Appearance** | Theme (dark, light or the same as the phone) and language (English, Russian, Chinese or the same as the phone) |
| **Advanced** | **Help and problem report** |
| **About** | Versions, and **Remove access from this phone** |

## Something not working?

Tap **Something not working?** on the home screen, then **Collect diagnostic report**. The app checks the connection and records for a minute. Open the sites that do not work, come back, and tap **Send report**.

Nothing is sent until you share it. The report has no codes, keys or server addresses, but it **does have the names of the sites you opened** during that minute. Send it only to the person who helps you, not to a public issue.

See also [troubleshooting](troubleshooting.md).
