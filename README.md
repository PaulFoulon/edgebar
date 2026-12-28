# EdgeBar

A free macOS app for the Corsair XENEON EDGE touch screen.

Official macOS support for the XENEON EDGE is very limited. EdgeBar aims to make the Edge as pleasant as possible to
use on a Mac.

![The EdgeBar window](.github/screenshot.png)

> **Experimental project**, tested only on macOS 26.6 with one XENEON EDGE. Use it at your own risk
> (see [Warning](#warning)).

Not affiliated with or endorsed by Corsair. XENEON and CORSAIR are trademarks of Corsair.

## Download

**[Download the latest version](https://github.com/PaulFoulon/edgebar/releases/latest/download/EdgeBar.zip)**
(Mac with Apple silicon, macOS 13 or later)

1. Move EdgeBar to your Applications folder (Safari unzips the download for you; otherwise double-click
   `EdgeBar.zip` first).
2. Open it. The first time, macOS blocks it: go to System Settings → Privacy & Security and click *Open Anyway*.
3. Allow EdgeBar in System Settings → Privacy & Security → Accessibility.

**Updates**: EdgeBar checks for new versions by itself, or when you click the round arrows at the top right of its
window. It asks before installing, then restarts on the new version, keeping your settings and permissions.

## Features

- **Display settings**: brightness, contrast, sharpness, colors, and three presets.
- **Firmware copies**: before each change to the display chip, EdgeBar saves its firmware on your Mac. For each version, it keeps
  the original copy and the one before the last change. The Firmware page and the reset window can put them back.
- **Automatic rotation**: the picture turns with the screen.
- **Touch**: tap, click and drag right on the Edge. Two-finger scroll and right-click with the open-source touch
  firmware included in the app.
- **Edge below your Mac**: the mouse, trackpad or Wacom pen moves down onto the Edge as if the two screens touched,
  and the Dock stays at the bottom of the main screen, even with the Edge below it.
- **Window zones**: move a window onto the Edge and it fits next to the windows already there (filling a free space, or
  a third, a half or two thirds of the Edge), at full height; resize a window on the Edge and its edge snaps to the
  thirds, the half and the other windows. The Edge shows the result before you let go.
- **Menu bar hidden on the Edge**: apps on the Edge get its full height; the menu bar stays on the MacBook (a MacBook with
  a notch, with the Edge as the only other display).
- **Nexus World**: download, update and launch an animated world on the Edge ([separate program](src/Resources/NexusWorld-NOTICE.txt)).
- **Boot logo**: show your own image when the Edge starts, or put the Corsair logo back.
- **Sharp picture**: fixes the slightly blurry picture of some units.
- **Firmware page**: click a chip's version to see what is installed and what can be installed or put back. Choose a file and
  EdgeBar recognizes it: Corsair's updater, a touch panel firmware or a copy.
- **Touch panel firmware**: install the open-source firmware ([source](src/touch-firmware/README.md)), or put Corsair's back from
  Corsair's own updater. You can also install your own `.bin` file, at your own risk.
- **Corsair firmware update** (experimental): update an older Edge from your Mac with Corsair's own firmware updater,
  which you provide. You tick what to install: microcontroller, display chip, touch panel. The microcontroller cannot go back
  to its previous version.

## Warning

EdgeBar is an experimental project, tested only on macOS 26.6 with one XENEON EDGE. Use it at your own risk: it is
not made or supported by Corsair, and it may void your warranty.

- Changing the boot logo or fixing the picture rewrites the screen's memory. Do not unplug the Edge or let the Mac
  sleep while it works. Before each write, EdgeBar saves a copy of the screen's memory on your Mac
  (`~/Library/Application Support/EdgeBar/Firmware copies`), so it can be written back if something goes wrong.
- Going back to Corsair's touch firmware needs Corsair's firmware updater (a Windows program that EdgeBar only reads),
  which EdgeBar does not include: download it before you install another firmware.
- EdgeBar only goes online to check for updates.

## Uninstall

Quit EdgeBar and move it to the Trash. To remove everything, also delete `~/Library/Application Support/EdgeBar` and
the EdgeBar files in `~/Library/Logs`.

## License

EdgeBar is free software under the GNU General Public License v3 or later (see [LICENSE](LICENSE)). It includes
OpenTabletDriver (LGPL-3.0, see `src/otd-edge/`) and Sparkle (MIT, see `src/sparkle/`); some register names of the
touch panel firmware come from WCH (Apache-2.0, see `src/touch-firmware/`).
