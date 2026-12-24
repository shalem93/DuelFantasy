#!/bin/bash
# Export a clean simulator-only copy. No capture code is linked into the app that ships.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)
: "${1:?Pass a simulator UDID and a new output folder}"
: "${2:?Pass a new output folder}"
mkdir -p "$2"
dest=$(cd "$2" && pwd)
if [[ -n "$(ls -A "$dest")" ]]; then echo "Output directory must be empty" >&2; exit 1; fi
work=${DUEL_CAPTURE_WORK:-$(mktemp -d)}
mkdir -p "$work/src"
if [[ ! -e "$work/src/DuelFantasy.xcodeproj" ]]; then
  git -C "$root" archive HEAD | tar -xf - -C "$work/src"
  git -C "$root" rev-parse HEAD > "$work/base"
fi
[[ $(cat "$work/base") = "$(git -C "$root" rev-parse HEAD)" ]] || { echo "Use a fresh capture directory for a new revision"; exit 1; }
cd "$work/src"
xcrun simctl bootstatus "$1" -b
install_if_changed() {
  if ! cmp -s "$1" "$2"; then cp "$1" "$2"; fi
}
# A blank simulator host avoids starting auth, telemetry or background work.
cat > "$work/GameOnApp.swift" <<'HOST'
import SwiftUI
@main struct GameOnApp: App {
    var body: some Scene { WindowGroup { Color.clear } }
}
HOST
install_if_changed "$work/GameOnApp.swift" DuelFantasy/GameOnApp.swift
# The store view only calls these sections on an in-memory model, bypassing
# normal on-appear network requests, account state, timers and draft saving.
for view in DFSPlayerDetailView DFSLineupBuilderView DFSLiveContestView; do
  git -C "$root" show "HEAD:DuelFantasy/$view.swift" |
    awk '!seen && /^    var body: some View \{/ {
      print "    var body: some View { storeContent }"
      sub("var body:", "@ViewBuilder private var interactiveBody:")
      seen = 1
    } {print} END {if (!seen) exit 1}' > "$work/$view.swift"
  cat "$here/$view.inc" >> "$work/$view.swift"
  install_if_changed "$work/$view.swift" "DuelFantasy/$view.swift"
done
# Use the same portrait renderer with local uniforms for the fictional roster.
git -C "$root" show HEAD:DuelFantasy/PlayerIdentity.swift |
  sed '/private var uniform: PlayerIdentity? {/a\
        if let kit = StoreRoster.uniform(for: playerID) { return kit; }
' > "$work/PlayerIdentity.swift"
install_if_changed "$work/PlayerIdentity.swift" DuelFantasy/PlayerIdentity.swift
install_if_changed "$here/StoreRoster.swift" DuelFantasy/StoreRoster.swift
for file in StoreCapture StoreScreens StoreArtwork; do
  install_if_changed "$here/$file.swift" "GameOnTests/$file.swift"
done
flags=()
if [[ -n "${DUEL_PACKAGES:-}" ]]; then flags+=(-clonedSourcePackagesDirPath "$DUEL_PACKAGES" -disableAutomaticPackageResolution); fi
xcodebuild -project DuelFantasy.xcodeproj -scheme DuelFantasy -destination "platform=iOS Simulator,id=$1" \
  -derivedDataPath "$work/derived" ${flags[@]+"${flags[@]}"} TEST_TARGET_NAME=DuelFantasy CODE_SIGNING_ALLOWED=NO \
  -parallel-testing-enabled NO -only-testing:DuelFantasyTests/StoreCapture test | tee "$work/capture.log"
while read -r tag file; do
  [[ "$tag" = STORE_PNG ]] || continue
  name=$(basename "$(dirname "$file")")
  mkdir -p "$dest/$name"
  cp "$file" "$dest/$name/"
done < "$work/capture.log"
[[ $(find "$dest" -type f -name '*.png' | wc -l) -eq 35 ]] || { echo "Incomplete capture" >&2; exit 1; }
xcrun swift "$here/Validate.swift" "$dest"
echo "Exported screenshots to $dest"
