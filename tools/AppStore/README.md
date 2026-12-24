# App Store screenshots

Run from the repository root on a Mac with Xcode and an available iOS simulator. Use a dedicated test simulator because the test runner installs a temporary version of DuelFantasy on it.

```sh
xcrun simctl list devices available
tools/AppStore/capture.sh "$SIMULATOR_UDID" "$HOME/Desktop/DuelFantasy-Screenshots"
```

Use an empty output directory. Each device folder contains seven numbered portrait PNGs in carousel order. The export verifies the dimensions, color mode, opacity and sequence against the [App Store screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/). Review the images before uploading them.

## How it works

The script exports the committed app at HEAD into a temporary directory. It uses a blank host and a single simulator test to lay out the app's SwiftUI components at the target widths. It renders the artwork and each view hierarchy together at the requested pixel dimensions. The frames use fictional profiles, players, uniforms and game data. The screenshots show selected portions of the screens, with surrounding navigation omitted where needed.

- `StoreScreens.swift` controls the featured UI, sample contests and headline copy.
- `StoreRoster.swift` supplies the sample players. The three `.inc` files expose sections of the builder, box score and player sheet only in the temporary app. Keep these in sync with the app when those layouts change.
- `StoreArtwork.swift` draws the typography, sports illustrations and frames.
- `StoreCapture.swift` sets the screen order, sizes and layout widths. `Validate.swift` checks the exported files.

For faster iteration, set `DUEL_CAPTURE_WORK` to an absolute path to a dedicated scratch directory. Reuse it only for the same Git revision. `DUEL_PACKAGES` can point to an existing matching Xcode package checkout. The script uses the current files in this tools directory so artwork can be previewed before committing it.
