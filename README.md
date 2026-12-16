# Power Scheduler

A small Windows 11 app that changes your laptop's power settings automatically, depending on whether it's **on the charger** and whether it's **day or night**.

Windows only lets you set one power mode per power source. Power Scheduler gives you three profiles and switches between them for you:

| Profile | When it's used |
|---|---|
| **Plugged in** | On the charger, any time |
| **Battery · day** | On battery, outside night hours |
| **Battery · night** | On battery, during night hours (default 21:30–07:30) |

For each profile you choose:

- **Power mode** – Best performance / Balanced / Best power efficiency
- **Screen refresh** – Highest / 60 Hz / No change
- **Processor limit** – No limit / 90% / 75% / 60%
- **Max brightness** – a cap, so the screen never goes above it
- **Energy Saver** – on or off

It also has a live view of the current profile and battery level, an optional battery-drain log, a battery report, and three looks (Windows 11 light, dark, and a compact flyout).

<!-- Add screenshots here, e.g. ![Power Scheduler](screenshots/light.png) -->

## Install

1. Download **PowerScheduler-Setup-1.0.1.exe** from the [latest release](../../releases).
2. Run it and accept the admin prompt. If Windows shows "Windows protected your PC", click **More info › Run anyway**. The installer isn't code-signed yet, so Windows doesn't recognise it.
3. Tick **Open Power Scheduler** at the end.

One installer works on **x64 (Intel/AMD)** and **ARM64 (Snapdragon)** laptops. There's nothing else to install: the app uses Windows PowerShell, which is built into Windows 10 and 11.

It installs to `%LOCALAPPDATA%\PowerScheduler`, adds **Power Scheduler** to the Start menu and desktop, and starts with the default rules. Windows asks for permission once, during install. After that the app opens without a prompt.

**Why admin?** Changing brightness and refresh rate, and registering the background task that switches profiles when you plug in, unplug, wake the laptop or hit the night start/end times, need administrator rights. The tasks run only under your own account. Everything is in one readable PowerShell file (`PowerScheduler.ps1`, also attached to each release): no downloads, no internet access, no telemetry.

Prefer no installer? Download `PowerScheduler.ps1`, right-click it › **Run with PowerShell**. It installs itself the same way.

## Uninstall

Settings › Apps › **Power Scheduler** › Uninstall, or Start menu › **Uninstall Power Scheduler**. This removes the background tasks, the shortcuts and the app folder. Your Windows power settings are left as they were at that moment.

## YouTube at night (optional, any major browser)

Watching or falling asleep to YouTube on battery drains it fast. The optional userscript lowers YouTube's video quality during night hours (default 22:30–07:30, 360p), and leaves it alone during the day.

It works in **Firefox** with [Violentmonkey](https://addons.mozilla.org/firefox/addon/violentmonkey/), and in **Chrome, Edge and Brave** with Tampermonkey. In Chrome and Edge, open Tampermonkey's extension **Details** and turn on **Allow User Scripts**.

- **With the app:** set the quality and hours in the YouTube row and press **Copy browser script**. It tells you how to install it.
- **On its own:** install `youtube-night.user.js` in the add-on, and edit the times and quality at the top of the script.

## Requirements and notes

- Windows 11 (Windows 10 should work, but the power-mode names are Windows 11's).
- Windows PowerShell 5.1 (built in).
- Tested on a Snapdragon X laptop. Brightness control works on built-in screens only. Refresh rate changes only if your screen supports 60 Hz and a higher rate.
- Settings: `%LOCALAPPDATA%\PowerScheduler\config.json`. Battery log: `PowerLog.csv` in the same folder.

## Licence

MIT – see [LICENSE](LICENSE).
