# Ladle
A native Mac app for ESP32-C5 boards running ESP-SDR / ESPsoup firmware 0.7.1, or the [Ladle firmware](https://github.com/atomic14/ladle-firmware). "Ladle" is a working name.

    ./make-app.sh && open build/Ladle.app     build and run (needs Xcode)
    swift test                                unit tests, no board needed
    swift run -c release soupctl 5            check every mode on a connected board, 5 s each

Only one program can use the board at a time: quit Ladle before using Chrome, and disconnect Chrome before using Ladle.

Tuning: scroll or click the big digits, drag the dial or the plot, or double-click a signal. Cmd-L types a frequency, Cmd-arrows step 1 MHz (add Shift for 20).
Wi-Fi: how busy every 2.4 and 5 GHz channel is, with the networks this Mac can see. Names need Location access and are hidden until you switch them on.
The tag button in Spectrum labels signals by their shape and place. Click a tag for the reason. It is a judgement, not a decode. With the Ladle firmware, ✓ means the board also decoded Wi-Fi packets there: tune to the middle of a channel to get it.
The palette button changes the signal colours.
Keys: Cmd-1 to Cmd-5 change mode, Space pauses. See SPEC.md for the design.

Licence: MIT, see [LICENSE](LICENSE). The firmware is separate and GPL-3.0.
