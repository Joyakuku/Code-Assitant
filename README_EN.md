# Code Assitant

[中文](README.md) · [Setup guide (中文)](docs/getting-started.md) · [Releases](https://github.com/Joyakuku/Code-Assitant/releases/latest) · [Changelog](CHANGELOG.md) · [Verification](VERIFICATION.md)

[Private updates](docs/private-releases.md) · [Gateway migration and rollback](docs/gateway-upgrade.md) · [Gateway ZIP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Gateway.zip)

Install the first compatible build manually with the original signing identity. Open Settings → About → Version updates for later releases. The default checks for updates and waits for you to download. Your computer verifies the signed inventory and serves packages privately. Gateway installation always requires confirmation at the local terminal.

Follow a coding task from your phone or tablet while the original client keeps running on your computer. Read replies, answer questions, approve actions, inspect changes and open a project terminal. Available actions depend on the connected client and its permissions.

The gateway runs on Windows, macOS and Linux and supports two native mobile clients. [Android](mobile/flutter/README.md) uses Flutter and supports Android 8 or later on ARM64 and x86_64. [HarmonyOS](mobile/harmony/README.md) uses ArkUI on ARM64, with a focus on the 8.8-inch MatePad Mini. Sketch replies and single-window streaming are experimental HarmonyOS features.

Download the [signed Android APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk) or the [unsigned HarmonyOS HAP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-HarmonyOS-arm64-unsigned.hap). The HAP requires [signing for your device](mobile/harmony/INSTALL.md) before installation. Both apps include their own Tailscale node.

## Set up the gateway

This branch uses private API v2. When moving from v0.12.3 and its mobile clients, [prepare both installers](docs/private-releases.md#首次切换到私网协议-v2) and upgrade both ends manually. Preserve existing application signatures and local data. In-app updates resume once both sides use v2.

Use **Settings → Computer and connection → Test current network** on a connected mobile device to check round-trip time, delay variation and successful probes to the selected gateway. The desktop tray test separately measures relay latency and UDP availability.

[Linux x86_64 gateway](https://github.com/Joyakuku/Code-Assitant/releases/tag/linux-v0.13.1) · [Android and HarmonyOS](https://github.com/Joyakuku/Code-Assitant/releases/tag/mobile-v0.13.2) · macOS is still under development.

**Windows x64** users can download the [portable release](https://github.com/Joyakuku/Code-Assitant/releases/tag/windows-v0.13.2). Extract the entire ZIP and open `Code-Assitant.exe`. The app can manage ChatGPT or DSH locally. Mobile access requires system Tailscale. The gateway window has separate controls for installing verified gateway updates and authorizing local signing for mobile updates. See the [Windows guide](docs/windows-app.md) for details.

**Restrict access first.** Devices allowed by your Tailscale policy to reach this computer on HTTPS port 443 can access files and terminals. Keep Funnel off. There is no separate gateway password.

To run from source, use the same desktop account as your coding tools. Install Git, Python 3.13 and system Tailscale. On macOS use the [Homebrew formula](https://formulae.brew.sh/formula/tailscale) with the root daemon. The sandboxed GUI builds do not support the Unix socket target. See the [Mac setup steps](docs/getting-started.md#macos-安装) before switching an existing installation. Sign in, enable MagicDNS and HTTPS, then check `tailscale status`.

```sh
git clone https://github.com/Joyakuku/Code-Assitant.git
cd Code-Assitant
```

**Windows PowerShell** — Start the gateway with `py -3 -B run.py --port 8787 --serve-port 8788`. In a second window, check `Invoke-RestMethod http://127.0.0.1:8787/api/health` and `tailscale serve status`. If HTTPS 443 is free, run the following command and keep both windows open. Stop forwarding with Ctrl+C before stopping the gateway.

```powershell
tailscale serve --https=443 http://127.0.0.1:8788
```

**macOS and Linux** — Start the gateway with `python3 -B run.py --port 8787`. In a second terminal in the same directory, check `curl --fail http://127.0.0.1:8787/api/health` and `tailscale serve status`. If HTTPS 443 is free and Serve supports Unix sockets, run the following command.

```sh
sudo "$(command -v tailscale)" serve --bg --https=443 "unix:$(pwd -P)/.local/serve.sock"
```

**Connect** — Run `tailscale serve status` in another terminal. Copy only the HTTPS root URL ending in `.ts.net`. Enter this URL in the mobile app. The root now returns 404. Before upgrading, save any drafts or bookmarks you need from the old browser workspace. Local browser data will not be migrated or erased. Approve the embedded tsnet node in your browser. Port 8787 is only for local health checks. See the [deployment guide](docs/tailscale.md) for service management.

Reading history does not activate a session. If a write loses its acknowledgement, check the original conversation before acting again. The gateway preserves the original provider, credentials and working directory. Your coding tools may still contact their configured model providers.

## Returning to a conversation

In the current Android and HarmonyOS source builds, you can keep reading locally verified content during a reconnect. If the app can verify which account and conversation own the draft, you can keep typing. Sending, approvals and terminal commands require a fresh online check. The app will not automatically retry an interrupted send.

Android can recover saved drafts after device and account verification. On HarmonyOS, copy any unsent text you need before switching conversations or closing the app. The system can reclaim in-memory edits. See the [device checks and limits](VERIFICATION.md) for the builds tested.

## Credits and license

Derived from [try2love/codex-mobile-bridge](https://github.com/try2love/codex-mobile-bridge) through [Joyakuku’s fork](https://github.com/Joyakuku/codex-mobile-bridge). [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) informed parts of the HarmonyOS design and supplied code adapted for Android status indicators and scroll following. See [Android notices](mobile/flutter/THIRD_PARTY_NOTICES.md).

Licensed under [AGPL-3.0-only](LICENSE). See [NOTICE](NOTICE) for upstream attribution and historical MIT terms.
