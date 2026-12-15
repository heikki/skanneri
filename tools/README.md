# Tools

`run.sh <tool> [arguments]` builds `tools/<tool>.swift` with the detection sources into `build/tools` and runs it.

- `detect` prints the boxes of each preview. `check-detect.sh` runs it on `testdata/*.jpg` and compares with `detect-baseline.txt`. Pass `--update` after a change that you checked.
- `draw-boxes <preview> <out.png> [margin]` draws the Vision boxes in red and the final boxes in green.
- `score [--quick] [preview...]` compares the detection with the checked boxes in `detect-truth.txt`, also on shifted and lighter or darker copies. `VERBOSE=1` prints each box. `--picture` compares the picture edges inside the white frames with `picture-truth.txt`.
- `find-at <preview> <x> <y>` finds the photo at a point, as a double click on the preview does. `find-at --score <previews>` clicks five points in each true photo and counts the clicks that find it within 2 mm and 5 mm.
- `draw-truth <folder> <previews>` draws the checked paper boxes of `detect-truth.txt` in green with numbers, the checked picture boxes of `picture-truth.txt` in blue, and the detected boxes as red dashes.
- `fit-box <preview> <x> <y> <width> <height> [angle]` fits the edges near a box that you give. Use it to find the true box of a missed photo.
- `keep-outer-test` tests the box filter with made-up boxes.
- `handoff-test` tests the handoff of scanned photos to Photos: the waiting list, the captions in the files, the copies and edits, and the list over a restart. It uses a library that does not touch Photos.
- `box-editor-test` drives the box editor with drags given as view points: draw, select, move, resize, turn, the double clicks, the pointers, and the locks during a scan.
- `preview-correction-test` tests the corrected preview on a made-up page: the found corrections, the boxes on top of each other, and the reuse of the last image.
- `page-scan-test` scans a made-up page with the simulated scanner and saves its photos: the window, the blocks, the size and turn of each photo, the corrections and the photos that wait for Photos.
- `jitter <preview> [margin]` runs the detection on copies shifted by parts of a pixel. A box size that changes shows a fragile fit.
- `preview <address> <out.jpg>` takes a 75 dpi preview. It talks to the scanner, so ask first.

The app writes each preview that it takes to `~/Library/Caches/local.skanneri/last-preview.jpg`, at the preview resolution of the settings. Copy it to `testdata/` to check the detection on the page that the user sees. This needs no scanner.

`livetest.sh [arguments]` builds a test copy of the app (`build/Live.app`, own bundle id) and starts it in the background. Arguments: `-previewPath <jpg>`, `-simulate YES` (a new preview from the loaded preview with the simulated scanner), `-simulateScan YES` (a scan of the found boxes with the simulated scanner; the app saves the photos to `-out` as a real scan does), `-recentScans 3,6` (scans that saved 3 and 6 files, all the preview), `-openSettings YES`, `-waitForPhotos YES` (with `-recentScans`: the photos of the last scan wait for the Photos button, which then does not touch the library), `-scannedPage YES` (all found photos are scanned and wait for Photos; a click on a photo opens its caption field). The script makes `-previewPath` and `-out` absolute, so a path from the current folder or from the repository works. Without boxes, `-simulateScan` shows a message and does not stop the app. Capture it with `swift window-ids.swift <pid>` and `screencapture -o -x -l <window>`. `join-images.swift` puts captures side by side.

`make-icon.swift` draws the app icon.

`photo-groups.swift <out> <folder>...` groups scanned photos that probably come from the same shooting session. It compares Vision feature prints, the print size to a part of a mm, the corner type (round or square) and the colour cast, and joins the photos with average linkage. It writes `groups.txt`, `neighbours.txt`, `measures.tsv`, a contact sheet for each group and `rows-*.jpg` with one group in each row. `THRESHOLD` sets the largest distance in a group (0.9 works on albums 4 and 5). `PHYSICAL` sets the weight of the size and corners. `LINKAGE=complete` uses the largest distance between groups. `DPI` sets the scan resolution when the file says 72 dpi (default 1200). `OVERVIEW=1` writes all photos on sheets in name order. `type-*.jpg` shows each print type: its groups in rows, then the photos without a group in row 0. Use these sheets to check the groups by eye. Build it with `swiftc -O -parse-as-library tools/photo-groups.swift -o build/tools/photo-groups`. To get the photos, export an album from Photos to a folder.

`photo-review/index.html` is the review page for the groups. It shows the albums on a time line by decade and year, and the loose photos of each decade. You can rename, merge and delete albums, move and reorder photos by drag or by the context menu, and collect photos into a new album. The page reads `data.json`, `thumbs-*.json` and `big-*.json` from its folder, and it keeps the changes in the database of the published page. These data files hold the photos and their captions, so they stay out of git. `photo-review/export-album.applescript <album> <folder>` exports an album from Photos and prints the id, the file name and the date of each photo.
