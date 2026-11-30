# Modes and split tunneling

## VPN and Proxy

| | VPN (called TUN on desktop) | Proxy |
|---|---|---|
| which traffic keqdroid handles | device traffic, subject to exclusions and routes | traffic from programs that use the proxy |
| DNS interception | yes | no |
| per-app routes and split tunneling | work | don't work |
| Fake IP | works | doesn't work |
| what it needs | Android: VPN permission. Windows and macOS: administrator approval to install the keqdroid service. Linux: root | proxy settings in the system or the program |

In Proxy mode the app defaults to SOCKS on `127.0.0.1:2080` and HTTP on `127.0.0.1:2081`. It sets the system proxy on Windows and macOS, and writes it into GNOME and KDE settings on Linux. If a program ignores the system proxy, enter the address and port in that program.

In desktop Proxy mode, the local ports are open without a password for compatibility with the system proxy. On Android a password is on by default. With Proxy mode selected, you can turn it off in “Advanced” → “Core settings” → “Proxy password”.

In VPN mode the same ports are open too, but protected by a password that changes on every connection. The app itself uses them: to update subscriptions, check for updates and look up the country for the flag. Other programs can't use them.

## Split tunneling

<SplitModes />

| Mode | What goes through the VPN |
|---|---|
| All apps | everything |
| Selected only | only the checked apps, the rest go direct |
| All except selected | everything except the checked apps |

Works only in VPN mode. The list is shared by all routing profiles.

**Android.** The system itself applies the list: an app left out of the VPN works as if the VPN were off. The “Add Russian apps to bypass” button checks the installed apps from a built-in list.

**Windows, Linux, and macOS.** On desktop, the core applies the exclusions. You can specify a program by name (`chrome.exe`, `firefox`) or by full path. A name matches any program with that name, a path matches only that one. On Windows case doesn't matter, and the app adds `.exe` itself. In “All apps” mode, Tailscale, WireGuard, and OpenVPN go direct. On Windows, “Strict route” blocks DNS outside the tunnel by default. If the other VPN runs its own DNS, such as Tailscale MagicDNS, turn it off in the TUN settings.

keqdroid itself is never in the VPN, otherwise its connections to the server would loop back into its own tunnel. Its requests go through the local password-protected proxy, so they still go through the server.

## Split tunneling or a per-app route

- Split tunneling decides whether an app enters the VPN at all.
- A per-app route decides where the traffic of an app that is already in the VPN goes: direct, through another server or blocked.

So a route for an app that split tunneling keeps out of the VPN has no effect. The app warns you about this on the route card.

## Sharing over the local network

The “LAN Proxy” setting opens the proxy to other devices on your network: SOCKS on port 1080 and HTTP on port 8080, optionally with a username and password. This way you can route, say, a TV or a set-top box that has no client of its own through the server.

Only devices from private networks can connect. Their traffic goes through the server entirely, your routes don't apply to it.
