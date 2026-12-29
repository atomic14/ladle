# Ladle

Ladle is a native Mac app that uses an ESP32-C5 board as a radio receiver. Watch signals in the 2.4 and 5 GHz bands, find a quieter Wi-Fi channel or see nearby Bluetooth devices.

![Ladle showing the live spectrum and waterfall from two boards, one tuned to 2.4 GHz and the other to 5 GHz](docs/spectrum.png)

## Build and run Ladle

Ladle is currently available as source code only. You’ll need macOS 15 or later and the full version of [Xcode](https://apps.apple.com/app/xcode/id497799835). You don’t need an Apple developer account.

Open Xcode once after installing it, then run these commands in Terminal.

```sh
git clone https://github.com/atomic14/ladle.git
cd ladle
./make-app.sh
open build/Ladle.app
```

You can now drag `build/Ladle.app` into Applications.

## Connect your board

Connect your Mac to the native USB port on your ESP32-C5 board. Ladle has been tested with the Seeed Studio XIAO ESP32-C5.

If the board already runs [Ladle firmware](https://github.com/atomic14/ladle-firmware) or ESP-SDR / ESPsoup firmware 0.7.1, Ladle connects automatically. The status bar shows **Connected** and the firmware version.

For a new board, or to add Wi-Fi packet decoding, install the Ladle firmware. **This replaces the software currently on the board.**

1. Choose **Board → Install Firmware…**.
2. Click **Install** next to your board and leave it plugged in until the installation finishes.

Only one app can use the board at a time. Disconnect it in Chrome before opening Ladle. Quit Ladle before using Chrome or `soupctl` with the board.

## Find a quiet Wi-Fi channel

Select **Wi-Fi** (⌘5) and let Ladle listen for a minute. It highlights the quietest options among channels 1, 6 and 11 on 2.4 GHz and 80 MHz blocks on 5 GHz. Click a channel for details or double-click to inspect it in **Spectrum**.

![Wi-Fi view comparing channel activity on both bands and highlighting the quietest options](docs/wifi.png)

If a channel is **20% busy**, the board detected a signal above the noise threshold in one out of five samples over the last minute. This includes signals from devices that don’t use Wi-Fi.

Your Mac scans for nearby Wi-Fi networks. To see their names, turn off **Hide network names** and grant Ladle location access when macOS asks.

With Ladle firmware, click **Choose your network** to see your share of the packets the board decoded on that channel. Ladle groups the rest under **Other networks** and **Can’t tell**. The board misses some packets and counts long and short packets equally, so these percentages don’t measure airtime.

## Explore a signal

In **Spectrum** (⌘1), the upper plot shows signal strength at each frequency. The waterfall below shows how those signals change over time. Use the palette button to change the colours.

Drag the dial or plot to tune, or double-click a signal to centre it. You can also click or scroll over individual frequency digits.

| Tuning in Spectrum or TV | Shortcut |
| --- | --- |
| Enter a frequency in MHz | ⌘L |
| Step by 1 MHz | ⌘← or ⌘→ |
| Step by 20 MHz | ⇧⌘← or ⇧⌘→ |

Ladle suggests labels based on each signal’s shape and frequency. Click a label to see the evidence, or use the tag button to hide labels.

For Wi-Fi labels, select **Snapshots** and a width of **40 MHz** or **80 MHz**. Choose a channel from the menu below the frequency to tune to its centre. With Ladle firmware, a **✓** means the board decoded Wi-Fi packets on that channel.

<img src="docs/label.png" width="480" alt="Ladle explains why it identified Wi-Fi channel 11 and shows how many packets the board decoded">

## Other modes and controls

- **Panorama** (⌘2) sweeps both bands. Double-click a signal to inspect it in Spectrum.
- **TV** (⌘3) receives greyscale analogue video. This mode hasn’t been tested with a live picture.
- **Bluetooth** (⌘4) lists devices sending Bluetooth Low Energy advertisements. Names and addresses are hidden by default.

Press **Space** to pause or resume any mode.

If you have two boards, click **Both boards** (the split rectangle) in the toolbar. In Spectrum, click either pane to tune that board independently. In Wi-Fi, one board measures channel activity while the other decodes packets.

## Development

Ladle is a working name. See [SPEC.md](SPEC.md) for design and implementation notes.

```sh
swift test                     # Run unit tests without a board
swift run -c release soupctl 5 # Check a connected board, 5 seconds per timed test
```

By default, `soupctl flash` overwrites the firmware on the first board it finds. Connect only the board you want to update. Use `latest` for the newest release or supply a firmware build folder instead.

```sh
swift run -c release soupctl flash latest
```

## Licence

The app uses the [MIT licence](LICENSE). The [Ladle firmware](https://github.com/atomic14/ladle-firmware) is a separate project licensed under GPL-3.0.
