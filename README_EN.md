# Code Assitant

[中文](README.md) · [Setup guide (中文)](docs/getting-started.md) · [Releases](https://github.com/Joyakuku/Code-Assitant/releases/latest) · [Changelog](CHANGELOG.md) · [Verification](VERIFICATION.md)

**[Release v0.13.4](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.4)** brings the same conversation controls, inline file links and agent notifications to Android and HarmonyOS. Windows now groups connection details and recovery actions by app.

| Platform | Stable download | Installation |
| --- | --- | --- |
| Android | [0.5.3 (10) signed APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk) | The former local build can upgrade in place with the same certificate. Keep the old public 0.5.2 app and its drafts, install 0.5.3 alongside it, then reconnect. |
| Windows x64 | [v0.13.4 portable desktop app](https://github.com/Joyakuku/Code-Assitant/releases/tag/windows-v0.13.4) | Extract the entire Windows-x64 ZIP and open `Code-Assitant.exe`. |
| Linux x86_64 | [v0.13.1 native gateway](https://github.com/Joyakuku/Code-Assitant/releases/tag/linux-v0.13.1) | Configure system Tailscale Serve and the optional tray. |
| HarmonyOS | [2.6.2 (151) unsigned HAP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-HarmonyOS-arm64-unsigned.hap) | [Sign for your device](mobile/harmony/INSTALL.md) before installation. |

[Package checksums](docs/downloads.md) · [Private updates](docs/private-releases.md) · [Gateway migration and rollback](docs/gateway-upgrade.md)

The v0.13.4 signed inventory covers the Windows portable ZIP and its bundled runtime. The executable has no Authenticode signature. Use the generic gateway ZIP for source upgrades. There is no macOS release.

Follow a coding task from your phone or tablet while the original client keeps running on your computer. Read replies, answer questions, approve actions, inspect changes and open a project terminal. Available actions depend on the connected client and its permissions.

[Android](mobile/flutter/README.md) supports Android 8 or later on ARM64 and x86_64. [HarmonyOS](mobile/harmony/README.md) targets ARM64 tablets, primarily the 8.8-inch MatePad Mini. Both apps include their own Tailscale node. For future updates open **Settings → About → Version updates**. The gateway verifies the signed index. By default the app checks for updates and waits for you to download.

## Set up the gateway

This branch uses private API v2. When moving from v0.12.3 and its mobile clients, [prepare both installers](docs/private-releases.md#首次切换到私网协议-v2) and upgrade both ends manually. Preserve existing application signatures and local data. In-app updates resume once both sides use v2.

Use **Settings → Computer and connection → Test current network** on a connected mobile device to check round-trip time, delay variation and successful probes to the selected gateway. The desktop tray test separately measures relay latency and UDP availability.

For the [Windows desktop app](docs/windows-app.md), use the built-in Tailscale check and copy the verified address. Skip the manual commands below. The app can manage ChatGPT or DSH locally. Mobile access requires system Tailscale.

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

On Android and HarmonyOS, you can keep reading locally verified content during a reconnect. If the app can verify which account and conversation own the draft, you can keep typing. Sending, approvals and terminal commands require a fresh online check. The app will not automatically retry an interrupted send.

Android can keep an encrypted preview of the last eligible main chat per computer, with up to 100 recent messages and a separate reading position. Storage is capped at 8 MiB per computer and 32 MiB in total. The last uncommitted text may need to sync after a process restart. Task alerts are limited to requests and completions. Background sync still depends on system permissions and the selected mode.

Android can recover saved drafts after device and account verification. Send local outbox items manually after reconnecting. On HarmonyOS, copy any unsent text you need before switching conversations or closing the app. The system can reclaim in-memory edits. See the [device checks and limits](VERIFICATION.md) for the builds tested.

## Credits and license

Derived from [try2love/codex-mobile-bridge](https://github.com/try2love/codex-mobile-bridge) through [Joyakuku’s fork](https://github.com/Joyakuku/codex-mobile-bridge). [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) informed parts of the HarmonyOS design and supplied code adapted for Android status indicators and scroll following. See [Android notices](mobile/flutter/THIRD_PARTY_NOTICES.md).

Licensed under [AGPL-3.0-only](LICENSE). See [NOTICE](NOTICE) for upstream attribution and historical MIT terms.
