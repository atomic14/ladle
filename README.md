# Ladle
A native Mac app for ESP32-C5 boards running ESP-SDR / ESPsoup firmware 0.7.1, or the [Ladle firmware](https://github.com/atomic14/ladle-firmware). "Ladle" is a working name.

![Two boards side by side, one on 2.4 GHz and one on 5 GHz, each with a live spectrum, labels and a waterfall](docs/spectrum.png)

## Build it
There is no ready-made download. You need macOS 15 or later, [Xcode](https://apps.apple.com/app/xcode/id497799835) (free; open it once after installing) and an ESP32-C5 board with native USB. It's tested with the Seeed Studio XIAO ESP32-C5.

    git clone https://github.com/atomic14/ladle.git
    cd ladle
    ./make-app.sh
    open build/Ladle.app

To keep it, drag `build/Ladle.app` to Applications. You don't need a developer account.

Then plug in the board and choose Board > Install Firmware. This puts the [Ladle firmware](https://github.com/atomic14/ladle-firmware) on it and replaces whatever is there.

## Use it
Only one program can use the board at a time: quit Ladle before using Chrome, and disconnect Chrome before using Ladle.

Tuning: scroll or click the big digits, drag the dial or the plot, or double-click a signal. Cmd-L types a frequency, Cmd-arrows step 1 MHz (add Shift for 20).
Wi-Fi: how busy every 2.4 and 5 GHz channel is, with the networks this Mac can see. Names need Location access and are hidden until you switch them on.

![Wi-Fi mode: how busy each channel is, with the quietest ones marked](docs/wifi.png)

The tag button in Spectrum labels signals by their shape and place. Click a tag for the reason. It is a judgement, not a decode. With the Ladle firmware, ✓ means the board also decoded Wi-Fi packets there: tune to the middle of a channel to get it.

<img src="docs/label.png" width="480" alt="The explanation of a Wi-Fi channel 11 label, with the number of packets the board decoded">

Two boards: the split button uses both. Spectrum shows them side by side; click one to control it. In Wi-Fi mode one measures while the other decodes packets.
Whose traffic: in Wi-Fi mode, choose your network to see how many of the decoded packets on its channel are yours. Everyone else is one total. It needs the Ladle firmware, and it counts packets, not airtime.
The palette button changes the signal colours.
Keys: Cmd-1 to Cmd-5 change mode, Space pauses. See SPEC.md for the design.

## Work on it
    swift test                                unit tests, no board needed
    swift run -c release soupctl 5            check every mode on a connected board, 5 s each
    swift run -c release soupctl flash latest put the newest firmware on a board (or give a build folder)

Licence: MIT, see [LICENSE](LICENSE). The firmware is separate and GPL-3.0.
