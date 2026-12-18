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
- `page-test` tests the rules of a page without the app: the reading order in each turn, the locks, the rows, the stack, a detection, a found photo, a refit, a turn, a delete and a new crop margin.
- `preview-correction-test` tests the corrected preview on a made-up page: the found corrections, the boxes on top of each other, and the reuse of the last image.
- `page-scan-test` scans a made-up page with the simulated scanner and saves its photos: the window, the blocks, the size and turn of each photo, the corrections, the photos that wait for Photos and the check for glitch lines with its log.
- `seam-check [--raw] <image>...` looks for thin glitch lines in saved photos and prints each line: its row, angle, strength and score. Without `--raw` it tries angles from -3 to 3 degrees, because a saved photo is turned straight. The app runs the same check on the raw scan at 0 degrees and writes the result and the time of each block to `~/Library/Logs/Skanneri/scans.log`.
- `seam-check-test` tests the check on a made-up image: a clean copy, a copy with two rows moved sideways and a region without the line.
- `scan-test <address> <dpi> <x mm> <y mm> <width mm> <height mm> <out.jpg> [slow seconds]` scans an area, prints the wait and read time of each block and the glitch lines of the raw scan, and saves the scan. With slow seconds it waits after each block, so the scanner stops during the scan. It talks to the scanner, so ask first.
- `time-detect [--runs <count>] <preview>...` prints the time of each step of the detection: the grey image, the rectangles at each scale with and without the edge fit, the foreground mask and the whole detection. Each time is the median of the runs.
- `time-fit --save <rough.txt> <preview>...` saves the rough boxes of Vision at each scale. `time-fit [--runs <count>] <rough.txt>` then times the edge fit alone on these boxes and prints each fitted box with all its bits. Compare the output of two versions of the edge fit with `diff`: a speedup must not change one bit.
- `jitter <preview> [margin]` runs the detection on copies shifted by parts of a pixel. A box size that changes shows a fragile fit.
- `preview <address> <out.jpg>` takes a 75 dpi preview. It talks to the scanner, so ask first.

The app writes each preview that it takes to `~/Library/Caches/local.skanneri/last-preview.jpg`, at the preview resolution of the settings. Copy it to `testdata/` to check the detection on the page that the user sees. This needs no scanner.

`livetest.sh [arguments]` builds a test copy of the app (`~/Library/Caches/local.skanneri.livetest/Live.app`, own bundle id) and starts it in the background. The script copies the preview to the same folder, so the test copy does not read the Documents folder. Arguments: `-previewPath <jpg>`, `-simulate YES` (a new preview from the loaded preview with the simulated scanner), `-simulateScan YES` (a scan of the found boxes with the simulated scanner; the app saves the photos to `-out` as a real scan does), `-recentScans 3,6` (scans that saved 3 and 6 files, all the preview), `-openSettings YES`, `-waitForPhotos YES` (with `-recentScans`: the photos of the last scan wait for the Photos button, which then does not touch the library), `-scannedPage YES` (all found photos are scanned and wait for Photos; a click on a photo opens its caption field). The script makes `-previewPath` and `-out` absolute, so a path from the current folder or from the repository works. Without boxes, `-simulateScan` shows a message and does not stop the app. Capture it with `swift window-ids.swift <pid>` and `screencapture -o -x -l <window>`. `join-images.swift` puts captures side by side.

`make-icon.swift` draws the app icon.

