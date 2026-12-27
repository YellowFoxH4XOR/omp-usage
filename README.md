<p align="center"><img src="Assets/AppIcon.png" width="104" alt="OMP Usage icon"></p>
<h1 align="center">OMP Usage</h1>
<p align="center">Your <a href="https://github.com/can1357/oh-my-pi">Oh My Pi</a> usage limits, right in the macOS menu bar.</p>
<p align="center"><a href="https://github.com/YellowFoxH4XOR/omp-usage/releases/latest/download/OMP-Usage.dmg"><strong>Download for Mac</strong></a> · macOS 14+ · Apple silicon and Intel</p>

<p align="center"><img src="Assets/Preview.png" width="436" alt="Example usage limits, credits, and reset countdowns for four providers"></p>
<p align="center"><em>Example data. Your providers and limits come from OMP.</em></p>

## Install

1. Install [Oh My Pi](https://github.com/can1357/oh-my-pi) and sign in there if you haven't already.
2. Open the [DMG](https://github.com/YellowFoxH4XOR/omp-usage/releases/latest/download/OMP-Usage.dmg), drag **OMP Usage** to **Applications**, and launch it. Look for the gauge in the menu bar, not the Dock.
3. The download is ad-hoc signed, not Apple-notarized. If macOS blocks the first launch, review the source or verify the release checksum first. If you trust it, go to **System Settings → Privacy & Security → Open Anyway**. You can also build locally below.

If the app says **OMP not installed**, install the CLI and click refresh. The app checks its PATH, `~/.local/bin`, and common installation directories. For a custom installation, make `omp` available in `~/.local/bin`.

To update, quit OMP Usage and replace it with the latest app from the DMG.

## Use

- Click the gauge or press **Option-Command-U**. Select a provider for a compact view. Pin up to three limits; without pins the menu bar shows the highest percentage used.
- On a MacBook with a notch, a provider icon and percentage sit beside the notch instead. Hover to see your top limits, or click for everything. With several pins, the first two show beside the notch and hovering shows all of them. The menu bar item returns while a display without a notch is connected. Turn this off with **… → Show in Notch**.
- In **…**, switch between used and remaining, customize the global shortcut, or enable notifications at 80%, 90%, 100% and when exhausted limits reset.
- Click the chart for 7- or 30-day history, usage pace, daily allowance and provider comparison. Estimates depend on OMP's recorded samples, not a guarantee of future usage.
- On the desktop choose **Edit Widgets → OMP Usage**. The widget follows your pins and display preference. Keep the app running for fresh reports; macOS schedules widget redraws.
- Check reset countdowns, credit balances and saved resets. Hover over a countdown for the exact local time.
- Reports refresh about once a minute during activity and back off to ten minutes when idle. Click refresh to check sooner. OMP may return cached reports.
- Use **…** to enable **Launch at Login** or show account names. Both are off by default.

## Privacy

The app runs `omp usage --json` and reads `omp usage --history` for insights. OMP handles authentication and provider requests. Preferences, alert progress and pins stay local. The app writes a summary without account identifiers to `~/Library/Application Support/OMPUsage/widget.json` for the widget. No analytics service or separate API key.

## Build locally

With Xcode 27 and its command-line tools installed, run these commands from the checkout:

```sh
make run    # Build, install in ~/Applications and launch
make dmg    # Package .build/OMP-Usage.dmg
```

Quit any running copy before replacing it. There are no third-party Swift dependencies. Provider logos come from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT) and belong to their owners.
