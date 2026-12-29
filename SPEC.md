# Spec and handover notes

## Purpose
Show and use the ESP32-C5 receiver on a Mac without Chrome. Chrome opens serial ports with `PARMRK`; macOS then loses data containing 0xFF.
**Never set `PARMRK` in `SerialPort`.** Background: `../espsoup-mac-usb/investigation/writeup/FINDINGS.md`.

## Version 1
| Mode | Board command | Notes |
|---|---|---|
| Spectrum, snapshots | `CAP16 4096` | Raw I/Q, FFT on the Mac. About 75 frames/s at 80 MHz wide |
| Spectrum, nearly gap-free | `CSPEC` | FFT on the board. `nfft * navg * stride <= 4096` |
| Panorama | `SWEEP` | 2130-2730 and 4790-5990 MHz. 40 MHz steps, 20 MHz at 5 GHz (narrower filter) |
| TV | `VFM` | Greyscale. Tuned 2 MHz below the carrier, manual gain. **Not tested with a real picture** |
| Bluetooth | `GFSK` | CRC-valid advertising packets, 2 s per channel, manual gain |
| Wi-Fi | `SWEEP` | 13 µs listens on 41 channels, about 7 passes/s, manual gain 60 |

Wi-Fi "busy" is the share of listens more than 10 dB above that channel's own quiet level (its 10th percentile) over the last minute. It counts any transmitter, not just Wi-Fi, and only what reaches the board. Checked against raw captures parked on channel 6: 22% against 19%.
Networks come from CoreWLAN, not the board.

Labels (`SoupKit/Labeler.swift`) use the last 4 s of spectra. A burst is 8 dB over that frequency's own quiet level, compared within each spectrum because automatic gain moves them all. Tested on recordings from this board:
- Signals from just outside the view alias into it: they appear exactly one sample rate away and stay there when tuning. Channel 11 shows at 2372-2392 when tuned to 2412 at 80 MHz.
- Steady lines sit at multiples of 40 and 48 MHz (2240, 2400, 2480, 2560, 2592, 5184, 5200, 5520, 5616 and more), so they are taken to be the board's clocks. Not checked with the antenna removed.
- At 5 GHz the filter passes about 30 MHz. Signals wider than the view raise everything at once and get no label.

Decoded packets (`SoupKit/WiFiPackets.swift`) need the `WPKT` command of the Ladle firmware. Spectrum snapshots collect them; other modes switch it off because it halves their buffers. Only totals leave `PacketTally`, never addresses. They confirm a label only within 1 MHz of the tuned frequency.

Not included: colour TV, other decoders, maps, direction finding, recording.

Two boards: each has its own `Engine` and radio thread; `Ports` stops them opening the same one. The second is let go when it isn't needed, so other programs can use it.

Traffic (`SoupKit/Traffic.swift`): a packet belongs to a router if one of its addresses is a router's, or a device's last seen talking to one. Addresses never leave `Traffic`. The board can't decode the fastest packets, so shares are of decoded packets only. A stay of 120 ms on a channel hears nearly every router nearby.

Installing (`SoupKit/Flasher.swift`): uses the loader in the chip's ROM, no helper program. Before writing it checks the files' SHA-256, the chip, and that the board isn't locked; after writing, the loader's MD5 of each part. About 12 s. Releases come from GitHub: `manifest.json` plus the files it lists.

## Structure
- `Sources/Ladle/TwoBoards.swift`, `InstallView.swift`: the second board, the traffic strip and the installer.
- `Sources/SoupKit`: serial port, protocol, FFT, video lines, Bluetooth parsing. No UI. `Radio` blocks and must stay on one thread.
- `Sources/Ladle`: `Engine.swift` (settings, radio thread), `Theme.swift` (colours, bands, Wi-Fi channels), `Tuner.swift` (digits, dial), `ScopeView.swift` (trace, labels), `Waterfall.swift` (Metal), `OtherModes.swift` (TV, Bluetooth, no board), `LadleApp.swift` (window, toolbar).
- `icon.swift`: draws the app icon. `make-app.sh` runs it when it changes.
- `Sources/Ladle/ChannelsView.swift`, `Networks.swift` and `SoupKit/ChannelSurvey.swift`: the Wi-Fi mode.
- `Sources/Ladle/SignalTags.swift`: the tags and their explanations.
- `Sources/soupctl`: board check.

Protocol reference: `docs/espsoup-c5.md`, `docs/rx-controls.md` and `README.md` in the firmware repository.

## Look
- The app is slate. The chosen palette (`Palette`, Tomato by default) means received signal and nothing else. The trace, waterfall, dial and bars all use it. Each palette starts near black; all but Rainbow get steadily lighter.
- Every waterfall row stores its own frequency range, so history stays aligned after tuning.
- The dial shows activity heard since launch. Its levels are relative to the noise, not calibrated.
- Send `GAIN` before `FREQ`. The other order left levels about 25 dB low after TV mode (measured, firmware 0.7.1).

## Rules
- Write from the firmware docs. Do not copy code or artwork from the ESPsoup web app: it has no licence yet.
- Ladle is not affiliated with ESPsoup. Do not use that name for it.
- Bluetooth addresses belong to real people nearby. Network names belong to neighbours too. Hide them in screenshots and video: the switch in Bluetooth mode is on by default.
