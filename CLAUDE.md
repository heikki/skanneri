# CLAUDE.md

- Build with `./build.sh`. `./build.sh --install` replaces ~/Applications/Skanneri.app and restarts it, so an open preview is lost.
- Ask before any command that talks to the scanner (`tools/run.sh preview`, a test scan). The user may be scanning.
- Commit on master only when asked, then install. Push only when asked.
- Write comments and commit messages in ASD-STE100 style: one idea per sentence, active voice, imperative commit subject.
- After a detection change, run `tools/check-detect.sh` and `tools/run.sh keep-outer-test`. Check UI changes in `tools/livetest.sh`. See `tools/README.md`.
- No real person names in committed files. The previews in `testdata/` stay out of git.

Open: the top-left photo of `testdata/album4-75dpi.jpg` is found only in part. The head speed between photos far apart is not measured.
