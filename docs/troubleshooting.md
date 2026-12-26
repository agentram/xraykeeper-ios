# Troubleshooting

## I cannot add access

| Message | What to do |
| --- | --- |
| This access code is unavailable | Ask for a new code. A setup code works once and for 30 minutes. |
| Check the access code and try again | Copy the whole code or link again |
| No readable QR code | Use the original picture without cropping, or paste the code |
| No compatible profiles were found | The server offers nothing that this app supports. Ask for another code or link. |
| Could not reach the access server | Check the internet connection and try again |

## It does not connect

1. Turn off the VPN and open a site. If it does not open, fix the internet connection first.
2. Try the profile that the app offers, or another one under **Profile**.
3. Try another network: mobile data instead of Wi-Fi, or the other way round. If it helps, the first network blocks this profile.
4. Look at the end date and the traffic in **Settings → Access**.
5. Turn off other VPN apps. iOS allows only one VPN at a time.

**"To connect the VPN, use a signed build on an iPhone"** means that you run the app in the simulator. It cannot start a VPN.

## The VPN is on, but sites do not open

1. Wait a minute: the app reconnects once by itself.
2. Try another profile.
3. If only some sites fail, tell the person who runs the server. The server may have no IPv6.

## The VPN turns off by itself

- Another VPN app took over, or the VPN was turned off in the iOS settings. Connect again.
- Your access ended or the traffic limit is reached.

## The app does not install or start on an iPhone

- **Xcode cannot sign the app.** The VPN part needs a paid Apple Developer Program team. A free Personal Team cannot sign it.
- **The App ID is not available.** Choose your own ID. See the [build guide](build.md#install-on-an-iphone).
- **Developer Mode is off.** Turn it on in **Settings → Privacy & Security → Developer Mode**.

## Ask for help

Make a [diagnostic report](guide.md#something-not-working) and send it to the person who runs your server.

If the app itself is wrong, open a [bug report](https://github.com/agentram/xraykeeper-ios/issues/new/choose) with the app version, the iOS version and the steps. Do not attach your QR code, code, link or the diagnostic report.

Do you run the server? See the [server troubleshooting guide](https://github.com/agentram/xraykeeper/blob/main/docs/troubleshooting.md).
