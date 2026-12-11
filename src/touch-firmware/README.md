# Touch panel firmware (open source)

Firmware written from scratch for the WCH CH57x chip of the XENEON EDGE touch panel. It replaces the Corsair firmware
without reusing a single byte of it: it reads the touch controller (I²C) and sends the touches to the host (USB HID).

## Status

- **v0.4** (`v0.4-libre`) has been in daily use on a XENEON EDGE since 11 December 2026.
- EdgeBar bundles it as [`src/Resources/touch-firmware-v0.4.bin`](../Resources/touch-firmware-v0.4.bin)
  (SHA-256 `c6ff7656638f28d976afb5e130e93e6de7c5c0f205c8ab76517ee3a9255d4a91`) and installs it.
- The build is reproducible: `build.sh final` gives exactly that image (riscv64-elf-gcc 16.2.0).

| Version | Date | Change |
|---|---|---|
| v0.4 | 11 Dec 2026 | USB names in English: `Touch panel (open-source)` by `EdgeBar` (code unchanged) |
| v0.3 | 9 Dec 2026 | first version in daily use (USB names in French) |

## What it does

- Touch with up to 10 fingers (touch controller at I²C address `0x2C`).
- One-finger mouse by default; multi-touch when the host asks for it (EdgeBar does, and so does Windows).
- A rescue path over USB (vendor interface, `51 FB` commands) that works even if touch hangs, so the panel can always
  be rewritten. The chip's IAP bootloader (`0x0000`–`0x0FFF`) is never rewritten: the image starts at `0x1000`.

## USB identity

The firmware keeps the USB identity of the original panel, `27C0:0859`, so that EdgeBar, macOS, Windows and the rescue
path recognize the panel as before.

## Build and test

```bash
src/touch-firmware/tests/run.sh       # 182 tests on the Mac, no access to the screen
src/touch-firmware/build.sh final     # the image, in src/touch-firmware/build/
```

Requirement: `brew install riscv64-elf-gcc`. No WCH library and no Corsair file: all the code is in this folder.
EdgeBar's `.github/build.sh` also rebuilds the firmware when this compiler is installed, and checks that the result is
identical to the bundled image.

## Changing the firmware

`build.sh` has four targets. Try a change in this order:

| Target | What it does |
|---|---|
| `probe` | writes the bootloader marker and restarts, nothing else: proves the rescue path |
| `usb-trial` | clock, USB and rescue path, no touch |
| `trial` | the full firmware |
| `final` | the full firmware, without automatic return (the image EdgeBar installs) |

Trial images go back to the bootloader by themselves (after 30 s, or at the 4th start) unless the host confirms them,
so a broken trial image cannot lock the panel. Install an image with EdgeBar's option to write another file, at your
own risk: EdgeBar contains no Corsair firmware, so without a copy of your current firmware you cannot go back to it.

## Files

| Folder | Content |
|---|---|
| `src/logique/` | touch controller, HID reports, rescue path, diagnostics |
| `src/materiel/` | chip registers, start-up, USB, software I²C, EEPROM, timer |
| `src/main.c` | start-up order and main loop |
| `tests/` | tests on the Mac, against simulated USB, I²C and flash controllers |

## Known limitations

- After the firmware is written, the Edge's picture may stay black, and touch then does not respond. Unplugging every
  cable of the Edge and plugging them back in brings both back (seen with v0.3 and v0.4).
- The serial number is fixed (`FL0001`), like the original firmware's, which is also a constant. It only matters to
  tell apart two identical panels plugged into the same computer.
- USB driver: a few rare cases are not handled yet (data toggles after `SET_CONFIGURATION` or `CLEAR_FEATURE(HALT)`,
  `SET_REPORT` longer than 64 bytes, a rare race at bus reset). No symptom was seen in about 27,000 reports.
- Hardening still to do: a watchdog before the reset loop, and USB switched off at start-up.

## License

GNU GPL v3 or later (see [LICENSE](LICENSE)). The register names and addresses in `src/materiel/ch57x.h` come from WCH's evaluation
kit (Apache-2.0, see [LICENSE-Apache-2.0.txt](LICENSE-Apache-2.0.txt)). The image contains only this code: no Corsair
file and no WCH library.
