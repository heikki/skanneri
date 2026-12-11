# Skanneri

A small Mac app for the Samsung SL-C48x network scanner. It talks to the scanner directly over TCP port 9400, so it needs no driver. The protocol is in [docs/protocol.md](docs/protocol.md).

## Use

The side bar holds the whole job from top to bottom. At the top, the photos of this session lie as small prints on a strip of film, newest first. Before the first scan, only the film shows. After a scan, the new prints drop in one at a time. A click on a print opens it in Quick Look, where the arrow keys go through the other photos of the session. The bottom line shows the scanner and its state, from Bonjour and from the last job. A click on it tests the connection. The row under the prints has menus for the resolution and the file format. The folder button opens the folder in Finder. The gear opens the other settings: the colour mode, the preview resolution, the folder, the file names and the scanner address.

1. Put the photos on the glass and press **Esikatselu** (⇧⌘P). The app scans the whole bed at 75 dpi. The last page and its boxes go away at once, and the new preview grows as the scanner reads it, with a soft white line at its edge. The scanner paints a white frame of about 2 mm on the edges of the image. The preview cuts it away, so the app background shows there. The detection still sees it. The scanner sends its image in blocks, but the read line moves smoothly, in the preview and in a scan. It starts and slows down softly, and at the end it catches up with the scanner. **Tunnista kuvat** and the rotate buttons beside **Esikatselu** work after the preview.
2. If the page lies sideways on the glass, turn the view with the rotate buttons (⌘L, ⌘R). The saved files turn by the same amount, and the photos get their numbers in reading order.
3. The app finds each photo and its tilt. Vision gives a rough box. Then the app fits a straight line to each paper edge, and to the edge of the picture inside a white frame. A logo, a note or a torn part touches only a few points of an edge, and the fit ignores those points. The tilt comes from the picture edges when the app finds a frame on at least three sides, and from the paper edges if not.
   Vision misses a photo whose white paper lies over the page edge on the white lid. So the app also looks inside the album page with the area outside it painted dark.
   Vision can also find one box around several photos. A box that holds two or more photos, which fill most of it, gives way to those photos. Two photos that touch can give one box around both and a box for only one of them. When a light seam of two photo borders runs between the parts, the app makes a box for the other photo too. A dark photo on a dark page can stay unfound. Draw its box by hand.
   The **Rajaus** slider between the photo list and **Skannaa** sets how close the detected boxes go: from 1 mm inside the picture, through the picture edge and the paper edge, to 5 mm of page around the paper. The boxes in the preview follow the slider at once. A box that you changed by hand stays as it is.
   Fix a box with the mouse: drag inside a box to move it, drag a corner to resize it, drag a side to move only that side, drag on an empty area to draw a new box. The selected row in the side bar shows the angle slider. Delete removes the box. A click on an empty place, or on the selected row, clears the selection.
4. Choose the resolution, then press **Skannaa** (⇧⌘S). The app scans the area around all boxes in one pass, cuts each photo from it, turns it upright and saves it in the folder with a name made of the date and a number, for example `2026-12-09-0031.jpg`. Each date starts at 0001 and continues from the highest number of that date in the folder. The photo list and **Skannaa** show only when there is at least one box. To scan the whole bed, draw a box over it. While the scanner works, the boxes and the settings are locked, and the boxes lose their frames. The photos are slightly out of focus, and each photo comes into focus as the scanner reads it. A light shade and a soft shadow lift the photos from the page, and a soft white line shows where the scanner reads. After the scan, the scanned boxes have no frames. When all boxes are scanned, the photo list and **Skannaa** go away. A click on a row of a scanned photo opens the file in Quick Look. **Tunnista kuvat** starts the same page again; a new preview starts the next page.

The app finds the scanner with Bonjour. If that fails, type its address in the side bar.

## Build

```sh
./build.sh            # builds build/Skanneri.app
./build.sh --install  # copies it to ~/Applications and starts it
```

The icon is in `Resources/AppIcon.icns`. `swift tools/make-icon.swift` draws it again.

The build needs only the Command Line Tools. It cannot use `@State` or other SwiftUI macros, because the Command Line Tools have no SwiftUI macro plugin.

To test without the scanner, open an image of the whole bed as the preview: **Arkisto → Avaa kuva esikatseluksi…** (⌘O), or start the app with `-previewFile <path>`.

## Not verified yet

- The resolution codes for 100, 150 and 200 dpi.
