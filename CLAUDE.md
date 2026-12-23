# CLAUDE.md

- Build with `./build.sh`. It uses the files in the folder. `./build.sh --install` also replaces ~/Applications/Skanneri.app. A build that is not a clean commit of origin/master shows "väliaikainen" and the commit in the window title. An open Skanneri keeps running, and the new version starts at the next launch. `--install --restart` also closes and starts the app, so an open preview is lost.
- Ask before any command that talks to the scanner (`tools/run.sh preview`, a test scan). The user may be scanning.
- Commit on master only when asked, then install. Push only when asked.
- Write comments and commit messages in ASD-STE100 style: one idea per sentence, active voice, imperative commit subject.
- After a detection change, run `tools/check-detect.sh` and `tools/run.sh keep-outer-test`. After a change to the Photos handoff or to the scan of a page, run `tools/run.sh handoff-test` and `tools/run.sh page-scan-test`. After a change to the drags on the boxes, run `tools/run.sh box-editor-test`. After a change to the rules of a page (Sources/Page.swift), run `tools/run.sh page-test`. After a change to the corrected preview, run `tools/run.sh preview-correction-test`. After a change to the check for glitch lines, run `tools/run.sh seam-check-test`. Check UI changes in `tools/livetest.sh`. See `tools/README.md`.
- No real person names in committed files. The previews in `testdata/` stay out of git.
