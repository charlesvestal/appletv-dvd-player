# DVD Player for NAS

An Apple TV app that plays unencrypted DVDs (ISO images and VIDEO_TS folders) from a network share, with menus, angles, subtitles and surround sound. It does not decrypt discs.

- `Apps/AppleTVDVDPlayer`: the tvOS app
- `Packages/DVDKit`: DVD parsing and navigation in Swift
- `Packages/DVDPlaybackCore`: playback and network shares
- `Packages/DVDBridges`: the bridge to FFmpeg

## Build

You need an Apple silicon Mac with Xcode and the tvOS SDK.

```sh
scripts/build-third-party.sh      # downloads and builds FFmpeg
open AppleTVDVDPlayer.xcodeproj   # choose your own team under Signing & Capabilities
```

`scripts/ci-verify.sh` runs the tests and builds the app.

## Libraries

The app uses these libraries under the [GNU LGPL 2.1](Apps/AppleTVDVDPlayer/Resources/LGPL-2.1.txt). None of them is modified.

| Library | Exact source | In the app |
|---|---|---|
| FFmpeg 7.1.3 | [`39ee683`](https://github.com/FFmpeg/FFmpeg/tree/39ee683e8fd1ef6535472c82c54c927520c52d1d) | `FFmpeg.framework` |
| AMSMB2 4.0.3 | [`1726aaa`](https://github.com/amosavian/AMSMB2/tree/1726aaaf7adf63d7d1d2a0c5d1b0e635028215c0) | `AMSMB2.framework` |
| libsmb2 | [`aff9fa6`](https://github.com/sahlberg/libsmb2/tree/aff9fa6ba9f41cfd3c15d184554601ec3f6d8d03) | `AMSMB2.framework` |

FFmpeg is built without its GPL and nonfree parts. The options are in [`scripts/build-third-party.sh`](scripts/build-third-party.sh).

This software is based in part on the work of the Independent JPEG Group.

### Use your own version of a library

- **FFmpeg:** change `FFMPEG_COMMIT` in `scripts/build-third-party.sh`, or edit the source in `.build-third-party/FFmpeg` and delete `.build-third-party/frameworks`. Then run the script again.
- **AMSMB2 and libsmb2:** in `Packages/DVDPlaybackCore/Package.swift`, point the AMSMB2 dependency to your copy.

Build the app in Xcode and install it on your Apple TV with your own Apple account. You may modify the app for your own use and reverse engineer it to debug those changes.

`tools/dvdnav-reference` compares our navigation with libdvdnav on a Mac. libdvdnav is GPL and is not part of the app.

## License

The code in this repository is under the [Mozilla Public License 2.0](LICENSE). You can use it in your own app, including a closed one, but you must share your changes to these files. The libraries above keep their own licenses.
