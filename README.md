# <img src="Resources/icon.png" alt="" width="40" align="top">&ensp;Skanneri

A Mac app that scans photo albums on a Samsung SL-C48x network scanner. It finds each photo on the page, scans them all in one pass and saves each one upright, to a folder or to Photos.

The app talks to the scanner directly over TCP port 9400, so it needs no driver. The protocol is in [docs/protocol.md](docs/protocol.md). The UI is in Finnish.

![Skanneri](screenshot.png)

## Setup

Requires an Apple silicon Mac with macOS 26 or later, Xcode 26 or later, and a Samsung SL-C48x on the same network. The Command Line Tools alone are not sufficient, because the app uses the SwiftUI macros.

```sh
./build.sh                      # build build/Skanneri.app
./build.sh --install            # build the files in the folder and copy the app to ~/Applications
./build.sh --install --restart  # also close and start the app
```

## Use

1. Put the photos on the glass and press **Esikatselu** (⇧⌘P). The app scans the whole bed and finds the photos.
2. If the page lies sideways, turn the view with the rotate buttons (⌘L, ⌘R).
3. Check the boxes. Drag a box to move it, drag a corner or a side to resize it, drag outside a corner to tilt it, and drag on an empty area to draw a new box. **Kuvien tunnistus** in the settings sets how close the boxes go to the photos.
4. Choose the resolution and press **Skannaa** (⇧⌘S). The app scans all boxes in one pass and saves each photo upright, with a name such as `2026-12-09-0031.jpg`. Each photo row can also restore faded colours.

The app finds the scanner with Bonjour. If that fails, type its address in the settings.

To test without the scanner, open an image of the whole bed as the preview: **Arkisto → Avaa kuva esikatseluksi…** (⌘O).

To sort the scanned photos into albums by shooting session, use [Kuvalajittelija](https://github.com/heikki/kuvalajittelija). It reads the scans from Photos, groups them, and makes the albums in Photos.

How the app finds the photos is in [docs/detection.md](docs/detection.md). The test tools are in [tools/README.md](tools/README.md).
