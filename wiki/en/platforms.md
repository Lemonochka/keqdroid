# Platforms

It's one app on every platform, but how you control the connection and which permissions it needs differ from platform to platform. How VPN mode differs from Proxy mode is explained on the [Modes](/en/modes) page.

The app follows the system's light or dark mode. You can switch it manually in “Appearance”, and the next time the system theme changes, the app follows it again. System accent colors update live.

## Android

Android 7.0 or newer. Each release has two APKs: the regular one and `armeabi-v7a` for 32-bit firmware.

### Connecting and disconnecting

You can connect and disconnect:

- with the button in the app;
- with the “Connect” and “Disconnect” buttons in the notification;
- with the Quick Settings tile;
- with the home screen widget;
- with the “Connect” and “Disconnect” shortcuts that appear when you long-press the app icon.

Tap the logo on the home screen widget to turn the VPN on or off. While connected, the widget shows the latest ping next to or below the timer. The smallest widget shows just the logo.

On a large widget, tap “Ping” or the last measurement to check the server, even before connecting. The circular arrow refreshes the selected server’s subscription. Servers added manually or from a file have no refresh arrow. If Android has unloaded the app, it opens to handle the request.

The notification can show speed and connection time: “Updates and notifications” → “Notifications”.

If the VPN was on, it turns itself back on after an app update and after the phone restarts.

### Permissions

All permissions except VPN are gathered on the “Permissions” screen in “Advanced” settings. It shows what has been granted and where to change it.

| Permission | What it's for |
|---|---|
| VPN | VPN mode; the system asks for it on the first connection |
| Notifications | the VPN status notification and subscription update notifications |
| Unrestricted background work | without it the system may not let you turn the VPN on from the notification shade |
| Autostart | a firmware setting; without it the VPN may not turn on from the shade and may drop in the background |
| Camera | scanning QR codes |
| Install apps | installing updates |

### If the VPN drops in the background

Open “Advanced” → “Connections and logs” → “Logs”. If Android has records of the app closing, they appear under “Why the app was closed”. Use “Send the log as a file” at the top of the “Logs” tab to attach the log to your question in the [chat](https://t.me/keqdroid).

## Android TV

Same APK. The app is controlled with the remote. To mark servers for Auto, hold OK on the “Auto” button.

It's easier to send a subscription from your phone than to type the address with the remote:

1. On the TV, open “Servers” → add menu → “Receive from phone”. The TV shows a QR code.
2. On the phone, in keqdroid, tap “Scan QR code”, point the camera at the TV screen and pick the subscription.

The phone sends the subscription over your home network, so both devices must be on the same Wi-Fi network. If the phone says the code has expired, reopen the receive screen on the TV.

## Windows

Windows 10 and 11, x64. Each release has a `setup.exe` installer and a portable `zip`.

| | Installer | Portable |
|---|---|---|
| where it goes | Program Files, with a Start menu shortcut and, if you want, a desktop one | any folder |
| updating from the app | the new version is installed by the installer, without its windows | files are replaced in the same folder |
| uninstalling | “Apps” in Windows Settings | delete the folder |

Both versions use the same settings in `%APPDATA%\com.keqdroid\keqdroid\`, so only one of them can run at a time; if the app is already in the tray, launching the shortcut again brings up its window, even when the running instance is elevated. Alongside the settings file, the app keeps a backup in `shared_preferences.backup.json` and restores your subscriptions and servers if an abrupt power loss corrupts the main file. If a portable archive is launched without extracting or antivirus removes files from the `data` folder, the app shows an error dialog explaining what is missing. When uninstalling, the installer stops the cores, removes the system proxy, autostart and the `keqdroid://` link handler, and asks whether to delete settings, subscriptions and logs as well. By default they are kept.

### Modes

In Proxy mode the app sets the system proxy itself, no admin rights needed. For TUN mode the app installs its own service once: Windows asks for permission, and after that TUN turns on without it and without a restart. Updating through the installer updates the service automatically; in the portable version the app offers to update it on the next TUN connection.

### Tray and autostart

These settings are in the “Windows” section:

| Setting | What it does |
|---|---|
| “Minimize to tray on close” | the close button hides the window to the tray instead of quitting |
| “Start with Windows” | the app starts when you sign in |
| “Start in the tray, without a window” | no window opens on autostart |
| “Connect on autostart” | after autostart the app connects to the selected server |

The tray icon menu lets you connect or disconnect, pick a server, switch between Proxy and TUN, open the window and quit.

The window remembers its size and position.

### Hotkeys

Hotkeys are set in “Advanced” → “Hotkeys”. They can connect and disconnect, switch between TUN and Proxy, move to the server with the best ping, and show or hide the window. On Windows and macOS they work from any window, even when the app is hidden in the tray.

Ctrl+V adds links from the clipboard on the “Servers” tab, a subscription on the “Subscriptions” tab, and a routing profile on the “Routing” screen.

## Linux

x86_64, distributions on par with Ubuntu 22.04 and Debian 12 or newer.

| Package | For |
|---|---|
| `.deb` | Debian, Ubuntu, Mint |
| `.rpm` | Fedora, openSUSE |
| `PKGBUILD` | Arch: build it with `makepkg -si` in its folder |
| `github:Lemonochka/keqdroid/nix` | NixOS: import `inputs.keqdroid.nixosModules.default` and set `programs.keqdroid.enable = true` |
| `.AppImage` | any distribution, no installation |
| `.tar.gz` | any distribution: unpack and run |

The packages install the app so that only root can change its files.

### Modes

In Proxy mode the app writes the system proxy into GNOME and KDE settings. Firefox picks it up from there in any desktop environment. In other environments, set the address `127.0.0.1` and the port in your programs manually.

TUN mode needs root: on the first connection the app asks for your password through `pkexec`, installs a polkit rule along with verified core copies in `/usr/local/libexec/keqdroid/bin` (supporting Fedora SELinux and ostree-based atomic desktops), and won't ask again until the cores change on update. On immutable systems where `/usr/local` or `/etc/polkit-1/rules.d` is read-only, TUN still starts without installing the rule and asks for your password on each connection. In “Advanced” → “Permissions”, the “Passwordless TUN” toggle lets you set this up beforehand or turn it off so every connection asks for your password.

On NixOS, `programs.keqdroid` enables polkit and the `pkexec` wrapper automatically (set `programs.keqdroid.tun.enable = false` if you only use Proxy mode). In Hyprland, Sway, niri and river, run a polkit authentication agent alongside your session. “Passwordless TUN” writes its rule to `/etc/polkit-1/rules.d`, so it is unavailable when `system.etc.overlay.mutable = false`.

### Tray and autostart

In the “Linux” section you can hide the window to the tray on close and start the app at login. On autostart, you can connect to the selected server and keep the window hidden.

With “Minimize to tray on close” on, the close button doesn't quit the app: the window hides to the tray, or gets minimized if there is no tray. In Hyprland, Sway, niri and river the window is simply hidden. Ctrl+Q quits the app.

The tray icon menu shows the selected server and lets you connect or disconnect, open the window and quit.

On Linux, hotkeys work system-wide and from the tray on X11 and on Wayland desktops that support the Global Shortcuts portal (KDE, GNOME, Hyprland; on Wayland the system confirms each shortcut in its own dialog). Under XWayland or in Wayland sessions without that portal, they work only while the app window has focus.

On Linux, system colors are read from `gtk-4.0/gtk.css` or `gtk-3.0/gtk.css` (including `@import` and `@media (prefers-color-scheme)`), falling back to the `org.freedesktop.appearance` portal or the active GTK theme.

## macOS

macOS 13 or newer. Download the DMG for your processor: `arm64` for Apple Silicon or `x86_64` for Intel. Open the disk image and drag keqdroid into Applications.

### Connecting

In Proxy mode, keqdroid sets the system proxy on active network services and restores their previous settings when you disconnect. For TUN mode, the app offers to install the keqdroid service. macOS asks for an administrator password when you install or update the service. Connections between updates need no password.

### Menu bar and autostart

The keqdroid menu bar icon shows the selected server and lets you connect, disconnect, open the window, or quit. In “macOS” settings, you can hide the window on close, start the app at login, and connect automatically. “Start in the tray, without a window” keeps the app in the menu bar on autostart.

## Backup

The “Settings” tab has “Backup & restore”. It saves four sections to a file and restores them from a file, and you can pick each one separately:

| Section | What's inside |
|---|---|
| Split Tunneling | the app lists |
| Subscriptions | subscriptions along with their card images and mihomo group templates |
| Servers (and active server) | servers and which one is selected |
| App settings | routes, routing profiles, core, DNS, ping, appearance and language settings |

The backup leaves out what belongs to the specific device: connection mode, TUN settings, LAN Proxy, the local proxy password, autostart, tray and hotkeys. A restored section fully replaces the current data. When restoring, you pick the file first and then the sections from it.

The backup file is encrypted with a key built into the app. Official builds with the same key can open the backup without a password. Store it the way you would store a password. You can still restore `.json` backups from earlier versions.

### To another device

A backup can go to another device without a file when both are on the same Wi-Fi network: “Move to another device” in “Backup & restore”. One device shows a code: “Receive a backup” to take a backup from the other device, or “Send a backup” to give its own. The other device scans that code in “Backup & restore” or with the phone camera. keqdroid asks before it sends anything, and a received backup opens the same choice of sections as a file.

The backup travels encrypted with the key from the code. The key itself never goes over the network. A code works for one transfer and only while its screen is open.

A computer has no camera, so it shows the code and the phone scans it, in either direction. Two computers use a file. If the phone says the computer does not answer, Windows may have kept keqdroid off the network: the first time a code is shown it can ask for firewall permission.

### To a router

To copy selected subscriptions, servers and routes to keqwrt on OpenWrt, click “For router” in “Backup & restore” and set a password of at least 12 characters. keqdroid saves a `.keqwrt` file encrypted with that password, leaving out per-app split tunneling lists and appearance settings. Open LuCI over HTTPS to import the file and enter the password – decryption happens directly in the browser.
