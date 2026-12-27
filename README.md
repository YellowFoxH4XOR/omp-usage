<p align="center"><img src="Assets/AppIcon.png" width="104" alt="OMP Usage icon"></p>
<h1 align="center">OMP Usage</h1>
<p align="center">Your <a href="https://github.com/can1357/oh-my-pi">Oh My Pi</a> usage limits, in the MacBook notch or the menu bar.</p>
<p align="center"><a href="https://github.com/YellowFoxH4XOR/omp-usage/releases/latest/download/OMP-Usage.dmg"><strong>Download for Mac</strong></a> · macOS 14+ · Apple silicon and Intel</p>

<p align="center"><img src="Assets/Notch.png" width="800" alt="The notch in three states: nothing beside it, the three most-used limits after resting the pointer on it, and every limit after a click"></p>
<p align="center"><em>Example data. Your providers and limits come from OMP.</em></p>

## Install

1. Install [Oh My Pi](https://github.com/can1357/oh-my-pi) and sign in there if you haven't already.
2. Open the [DMG](https://github.com/YellowFoxH4XOR/omp-usage/releases/latest/download/OMP-Usage.dmg), drag **OMP Usage** to **Applications**, and launch it. It has no Dock icon. On a MacBook with a notch, rest the pointer on the notch; on other displays, look for the percentage in the menu bar.
3. The download is ad-hoc signed, not Apple-notarized. If macOS blocks the first launch, review the source or verify the release checksum first. If you trust it, go to **System Settings → Privacy & Security → Open Anyway**. You can also build locally below.

If the app says **OMP not installed**, install the CLI and click refresh. The app checks its PATH, `~/.local/bin`, and common installation directories. For a custom installation, make `omp` available in `~/.local/bin`.

To update, quit OMP Usage (in **…** below the notch list, or at the bottom of the menu bar panel) and replace it with the latest app from the DMG.

## Use

### On a MacBook with a notch

- Nothing sits beside the notch, so the menu bar stays free. Rest the pointer on the notch to see your three most-used limits.
- Click the notch, or press **Option-Command-U**, to see every limit. Click the notch again, press Esc or click elsewhere to close it.
- With every limit showing, hover over a row for its plan, credit balance, saved resets and exact reset time.
- Can't find it? Open OMP Usage again from Applications or Spotlight, and the list drops down.
- The menu bar item is hidden while every connected display has a notch. To use it instead, turn off **… → Show in Notch**.

### In the menu bar

<p align="center"><img src="Assets/Preview.png" width="446" alt="Menu bar panel with example limits, credits and reset countdowns for four providers"></p>

- Click the percentage or press **Option-Command-U**. Choose a provider at the top to show only its limits.
- Pin up to three limits to choose what the menu bar and the desktop widget show. Without pins, they show the limit with the highest percentage used.
- Credit balances and saved resets appear under each provider. Hover over a countdown for the exact local time.

### Everywhere

- Click the chart for 7- or 30-day history, usage pace, daily allowance and provider comparison. Estimates depend on OMP's recorded samples, not a guarantee of future usage.
- In **…**, switch between used and remaining, or turn on notifications at 80%, 90%, 100% and when exhausted limits reset.
- Option-Command-U is also View Source in Chrome and Safari, and OMP Usage takes priority while it runs. Change it or turn it off in **… → Global Shortcut**.
- On the desktop choose **Edit Widgets → OMP Usage**. The widget follows your pins and display preference. Keep the app running for fresh reports; macOS schedules widget redraws.
- Reports refresh about once a minute during activity and back off to ten minutes when idle. Click refresh to check sooner. OMP may return cached reports.
- Use **…** to enable **Launch at Login** or show account names in the menu bar panel and the chart's limit picker. Both are off by default.

## Privacy

The app runs `omp usage --json` and reads `omp usage --history` for insights. OMP handles authentication and provider requests. Preferences, alert progress and pins stay local. The app writes a summary without account identifiers to `~/Library/Application Support/OMPUsage/widget.json` for the widget. No analytics service or separate API key.

## Build locally

With Xcode 27 and its command-line tools installed, run these commands from the checkout:

```sh
make run    # Build, install in ~/Applications and launch
make dmg    # Package .build/OMP-Usage.dmg
```

Quit any running copy before replacing it. There are no third-party Swift dependencies. Provider logos come from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT) and belong to their owners.
