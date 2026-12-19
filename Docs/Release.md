**Universal Mac app for macOS 14 or later.** Includes Apple silicon and Intel builds in one disk image.

1. Download the `.dmg` under **Assets**.
2. Open the disk image and drag **Portside** to **Applications**.
3. Eject the disk image and open Portside from Applications.

This community build uses an ad hoc signature and has no Apple notarization. macOS may block the first launch. Review [Apple’s guidance for downloaded apps](https://support.apple.com/en-us/102445) or [build from source](https://github.com/voiddev-in/Portside#build-and-run).

To check the download, save the adjacent `.sha256` file in the same directory as the DMG and run `shasum -a 256 -c Portside-*-universal.dmg.sha256` there.

### Included

- Project start and stop controls with filterable logs
- Local TCP listeners, processes, CPU and memory usage
- On-demand startup controls and a floating permission guide
- A menu bar shortcut for saved services
