# Build the Mac drag installer

Open **Scubadive-macOS-arm64.dmg**, drag Scubadive to Applications, then eject the disk image. Launch the copy in Applications. If you have an earlier copy open, quit it before replacing it. This installer contains the Mac app only. It leaves audio drivers, settings and pairings alone.

## Package an existing Mac build

Use a Mac with Xcode and Python 3.11 or later with venv and pip. Start with the extracted, notarized Apple silicon archive. Keep `Scubadive.app`, `LICENSE`, `THIRD_PARTY.md`, `qr-license.txt` and `notices/` together. From the repository root, give the script the path to the app and a fresh output directory.

```bash
./scripts/dmg/build.sh /path/to/check/Scubadive.app target/installer
```

The build installs hash-pinned packaging tools in a temporary environment. It uses AppKit and the app’s ocean artwork to render the background at 1× and 2×. The image includes a link to Applications and a hidden `.Licenses` directory. Finder supplies both icons and labels. The script writes the Finder layout directly, without opening a Finder window.

The script checks the app signature, Gatekeeper acceptance and stapled ticket before packaging. It then verifies and mounts the compressed image read-only, checks the two drag targets, icon layout, Retina background and notices, and rechecks the app and its contents. It detaches the image before writing the checksum.

## Outputs

- `Scubadive-macOS-arm64.dmg` contains the verified app.
- `Scubadive-macOS-arm64.dmg.sha256` covers the local disk image.
- `layout.png` previews placement using the system icons. Finder may add the alias badge or hide the app extension.

This command leaves the outer disk image unsigned. Before public distribution, sign and notarize the disk image, staple the ticket, verify the final download and regenerate its checksum. Packaging never uploads the disk image or changes the public download.
