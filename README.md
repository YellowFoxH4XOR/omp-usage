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

If the app says **OMP not installed**, install the CLI and click refresh. The app checks its PATH, `~/.local/bin`, Homebrew, Bun, and common Node version manager locations. For a custom installation, make `omp` available in `~/.local/bin`.

## Use

- The menu bar shows the **highest percentage used**, not the amount left. Click the gauge for all accounts. Click a pin to keep a specific limit in the menu bar.
- Check reset countdowns, credit balances and saved resets. Hover over a countdown for the exact local time.
- Reports refresh every two minutes and on wake. Click refresh to check sooner. OMP may return cached reports.
- Use **…** to enable **Launch at Login** or show account names. Both are off by default.

## Privacy

The app runs `omp usage --json` under your macOS account. OMP handles authentication and provider requests. The app keeps reports in memory, saves preferences locally, and doesn't run an analytics service. No separate API key is needed.

## Build locally

With Xcode 16 or newer and its command-line tools installed, run these commands from the checkout:

```sh
make run    # Build, install in ~/Applications and launch
make dmg    # Package .build/OMP-Usage.dmg
```

Quit any running copy before replacing it. There are no third-party Swift dependencies.
