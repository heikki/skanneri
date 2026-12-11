# Skanneri

A small Mac app for the Samsung SL-C48x network scanner. It talks to the scanner directly over TCP port 9400, so it needs no driver. The protocol is in [docs/protocol.md](docs/protocol.md).

## Requirements

- An Apple silicon Mac with macOS 14 or later.
- The Command Line Tools. Xcode is not necessary.
- A Samsung SL-C48x on the same network.

## Build and install

```sh
./build.sh            # builds build/Skanneri.app
./build.sh --install  # builds the last commit and copies it to ~/Applications; an open app runs on
./build.sh --install --restart  # also closes and starts the app
```

## Use

1. Put the photos on the glass and press **Esikatselu** (⇧⌘P). The app scans the whole bed at 75 dpi and finds the photos.
2. If the page lies sideways, turn the view with the rotate buttons (⌘L, ⌘R).
3. Check the boxes. Drag a box to move it, drag a corner or a side to resize it, and drag on an empty area to draw a new box. Delete removes the selected box. The **Rajaus** slider sets how close the boxes go to the photos.
4. Choose the resolution and press **Skannaa** (⇧⌘S). The app scans all boxes in one pass and saves each photo upright, with a name such as `2026-12-09-0031.jpg`.

The app finds the scanner with Bonjour. If that fails, type its address in the settings (the gear in the side bar).

To test without the scanner, open an image of the whole bed as the preview: **Arkisto → Avaa kuva esikatseluksi…** (⌘O).

How the app finds the photos is in [docs/detection.md](docs/detection.md).
