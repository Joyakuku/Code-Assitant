# Code Assitant

[中文](README.md) · [Setup guide (中文)](docs/getting-started.md) · [Releases](https://github.com/Joyakuku/Code-Assitant/releases/latest) · [Changelog](CHANGELOG.md) · [Verification](VERIFICATION.md)

Follow a coding task from your phone or tablet while the original client keeps running on your computer. Read replies, answer questions, approve actions, inspect changes and open a project terminal. Available actions depend on the connected client and its permissions.

The Linux gateway serves a browser workspace and two native clients. [Android](mobile/flutter/README.md) uses Flutter and supports Android 8 or later on ARM64 and x86_64. [HarmonyOS](mobile/harmony/README.md) uses ArkUI on ARM64, with a focus on the 8.8-inch MatePad Mini. Sketch replies and single-window streaming are experimental HarmonyOS features.

Download the [signed Android APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk) or the [unsigned HarmonyOS HAP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-HarmonyOS-arm64-unsigned.hap). The HAP requires [signing for your device](mobile/harmony/INSTALL.md) before installation. Both apps include their own Tailscale node.

## Start on Linux

**Restrict access first.** Devices allowed by your Tailscale policy to reach this computer on HTTPS port 443 can access files and terminals. Keep Funnel off. There is no separate gateway password.

Sign in to system Tailscale, enable MagicDNS and HTTPS, and use a version of Serve that supports Unix socket targets. Check for existing gateways and Serve rules before configuring a new instance.

```sh
git clone https://github.com/Joyakuku/Code-Assitant.git
cd Code-Assitant
python3 -B run.py --port 8787
```

From a second terminal in the same directory, check the local health endpoint and configure Serve if the target is free.

```sh
tailscale serve status
curl --fail http://127.0.0.1:8787/api/health
sudo tailscale serve --bg --https=443 "unix:$PWD/.local/serve.sock"
tailscale serve status
```

Open the HTTPS root URL in an authorized browser, or enter the same URL in the mobile app. Approve the embedded tsnet node in your browser. Port 8787 is only for local health checks. See the [deployment guide](docs/tailscale.md) for service management.

Reading history does not activate a session. If a write loses its acknowledgement, check the original conversation before acting again. The gateway preserves the original provider, credentials and working directory. Your coding tools may still contact their configured model providers.

## Credits and license

Derived from [try2love/codex-mobile-bridge](https://github.com/try2love/codex-mobile-bridge) through [Joyakuku’s fork](https://github.com/Joyakuku/codex-mobile-bridge). [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) informed parts of the HarmonyOS design and supplied code adapted for Android status indicators and scroll following. See [Android notices](mobile/flutter/THIRD_PARTY_NOTICES.md).

Licensed under [AGPL-3.0-only](LICENSE). See [NOTICE](NOTICE) for upstream attribution and historical MIT terms.
