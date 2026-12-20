#!/bin/bash
# Real Chrome integration suite. Intentionally separate from offline replays.
set -euo pipefail
cd "$(dirname "$0")"
installed_identity=false
trial_args=()
for argument in "$@"; do
  if [[ "$argument" == "--installed-identity" ]]; then
    installed_identity=true
  else
    trial_args+=("$argument")
  fi
done
set -- "${trial_args[@]}"
identity=${PAWS_SIGN_IDENTITY:-}
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {ids[$2]=1} END {if (length(ids)==1) for (id in ids) print id}')
fi
: "${identity:?Set PAWS_SIGN_IDENTITY to the same identity used for Paws}"
mkdir -p .build
work=$(mktemp -d "$PWD/.build/live.XXXXXXXX")
installed_path="$HOME/Applications/Paws.app"
installed_backup=""
restore_and_clean() {
  if [[ -n "$installed_backup" && -d "$installed_backup" ]]; then
    if [[ -d "$installed_path" ]]; then
      mv "$installed_path" "$work/Paws-used-trial.app" || {
        echo "Could not move the test bundle. Production backup: $installed_backup" >&2
        return 1
      }
    fi
    mv "$installed_backup" "$installed_path" || {
      echo "Could not restore the installed build. Production backup: $installed_backup" >&2
      return 1
    }
    codesign --verify --strict "$installed_path"
  fi
  rm -rf "$work"
}
trap restore_and_clean EXIT
trap 'exit 130' INT TERM
app="$work/Paws.app"
mkdir -p "$app/Contents/"{Resources,MacOS}
cp Info.plist "$app/Contents/"
cp woof.py "$app/Contents/Resources/"
cp ../design/icons/marks/02-high-five.png "$app/Contents/Resources/HighFive.png"
sources=(Sources/Paws/{Intent,Workers,Chrome,SafariMail,Desktop,DesktopController,UniversalAgent,DesktopIntent,Office,WhatsApp,Session,Audio,LivePanel}.swift Tests/Scenarios.swift Tests/Live/*.swift)
# Keep the exact compiled test executable for subsequent trials on the same
# source and compiler. The app bundle is still signed and verified per run.
fingerprint=$({ swiftc --version; shasum -a 256 live-test.sh "${sources[@]}"; } | shasum -a 256 | awk '{print $1}')
mkdir -p .build/live-executables
cached="$PWD/.build/live-executables/$fingerprint"
if [[ ! -x "$cached" ]]; then
  swiftc -swift-version 6 -D LIVE_TRIAL -parse-as-library "${sources[@]}" -o "$work/Paws-live"
  mv "$work/Paws-live" "$cached"
fi
cp "$cached" "$app/Contents/MacOS/Paws"
codesign --force --timestamp=none --sign "$identity" "$app"
codesign --verify --strict "$app"
if [[ "${1:-}" == "--target-binding-fixtures" || "${1:-}" == "--fixture-workflows" ]]; then
  swiftc -swift-version 6 -parse-as-library Tests/Fixtures/TargetWindow.swift -o "$work/TargetFixture"
  for kind in primary secondary; do
    if [[ "$kind" == primary ]]; then fixture_name="Amber Editor"; else fixture_name="Cedar Editor"; fi
    fixture="$work/$kind.app"
    mkdir -p "$fixture/Contents/MacOS"
    cp "$work/TargetFixture" "$fixture/Contents/MacOS/TargetFixture"
    cat > "$fixture/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>TargetFixture</string>
<key>CFBundleIdentifier</key><string>com.vedantxn.paws.fixture.$kind</string>
<key>CFBundleName</key><string>$fixture_name</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
    codesign --force --timestamp=none --sign - "$fixture"
  done
  if [[ "$1" == "--target-binding-fixtures" ]]; then
    set -- --target-binding-fixtures "$work/primary.app" "$work/secondary.app"
  else
    shift
    set -- --universal-benchmark --show-pill --fixture-workflows --fixture-apps "$work/primary.app" "$work/secondary.app" "$@"
  fi
fi
if [[ "$installed_identity" == true ]]; then
  [[ -d "$installed_path" ]] || { echo "Install Paws before testing its permission identity." >&2; exit 1; }
  if ! swift -e 'import AppKit; if NSRunningApplication.runningApplications(withBundleIdentifier: "com.vedantxn.paws").contains(where: { $0.bundleURL?.path == NSHomeDirectory() + "/Applications/Paws.app" }) { exit(1) }'; then
    echo "The installed Paws app is running. Finish the active session before running this trial." >&2
    exit 1
  fi
  codesign --verify --strict "$installed_path"
  installed_backup="$work/Paws-installed-backup.app"
  mv "$installed_path" "$installed_backup"
  ditto "$app" "$installed_path"
  codesign --verify --strict "$installed_path"
  app="$installed_path"
fi
log=$(mktemp "$PWD/.build/trial.XXXXXXXX")
echo "$log"
open -n -W --stdout "$log" --stderr "$log.err" "$app" --args --run-live-trials "$@"
cat "$log"
grep -q '^COMPLETE' "$log"
