#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
COLLECTOR_SOURCE="$SCRIPT_DIR/../collector/collector.py"
OUTPUT_BUNDLE="${AGENT_PET_OUTPUT_BUNDLE:-$HOME/Applications/狸奴.app}"
if [[ "${OUTPUT_BUNDLE:t}" != "狸奴.app" && "${OUTPUT_BUNDLE:t}" != "Agent Pet.app" ]]; then
  print -u2 "Output must be named 狸奴.app"
  exit 1
fi
# Keep locally signed installations and their credential service intact.
if [[ -L "$OUTPUT_BUNDLE" || -d "$OUTPUT_BUNDLE/Contents/XPCServices" ]]; then
  print -u2 "Existing installation uses a custom bundle. Set AGENT_PET_OUTPUT_BUNDLE to a separate path."
  exit 1
fi
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp/}agent-pet.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
APP_BUNDLE="$STAGE_DIR/狸奴.app"
CONTENTS="$APP_BUNDLE/Contents"

if [[ ! -f "$COLLECTOR_SOURCE" ]]; then
  print -u2 "Missing collector: $COLLECTOR_SOURCE"
  exit 1
fi

mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

mkdir -p "$CONTENTS/Resources/en.lproj" "$CONTENTS/Resources/zh-Hans.lproj"
printf '%s\n' 'CFBundleDisplayName = "Linu";' 'CFBundleName = "Linu";' > "$CONTENTS/Resources/en.lproj/InfoPlist.strings"
printf '%s\n' 'CFBundleDisplayName = "狸奴";' 'CFBundleName = "狸奴";' > "$CONTENTS/Resources/zh-Hans.lproj/InfoPlist.strings"
cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleDisplayName</key><string>狸奴</string>
  <key>CFBundleExecutable</key><string>AgentPet</string>
  <key>CFBundleIdentifier</key><string>local.agentpet.desktop</string>
  <key>CFBundleIconFile</key><string>AgentPet.icns</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>狸奴</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>local.agentpet.task</string>
    <key>CFBundleURLSchemes</key><array><string>agentpet</string></array>
    <key>CFBundleTypeRole</key><string>Viewer</string>
  </dict></array>
  <key>CFBundleShortVersionString</key><string>0.12.10</string>
  <key>CFBundleVersion</key><string>78</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

MACOSX_DEPLOYMENT_TARGET=13.0 swiftc \
  -target "$(uname -m)-apple-macosx13.0" \
  -parse-as-library -O \
  -framework Security -framework AppKit -framework ApplicationServices -framework SwiftUI -framework UserNotifications \
  "$SCRIPT_DIR/LinuUsage.swift" \
  "$SCRIPT_DIR/SoulCore.swift" \
  "$SCRIPT_DIR/PetSoul.swift" \
  "$SCRIPT_DIR/TaskAssistant.swift" \
  "$SCRIPT_DIR/TokenTracker.swift" \
  "$SCRIPT_DIR/AgentPet.swift" \
  "$SCRIPT_DIR/AnswerInbox.swift" \
  "$SCRIPT_DIR/ClaudeDesktopAX.swift" \
  "$SCRIPT_DIR/ClaudeDesktopTaskState.swift" \
  "$SCRIPT_DIR/ClaudeProjectThread.swift" \
  "$SCRIPT_DIR/DeskArt.swift" \
  "$SCRIPT_DIR/Dashboard.swift" \
  "$SCRIPT_DIR/DispatchSummary.swift" \
  "$SCRIPT_DIR/Lanes.swift" \
  "$SCRIPT_DIR/LocalNotifier.swift" \
  "$SCRIPT_DIR/LookPicker.swift" \
  "$SCRIPT_DIR/ManualResolutionStore.swift" \
  "$SCRIPT_DIR/PanelBox.swift" \
  "$SCRIPT_DIR/PanelKit.swift" \
  "$SCRIPT_DIR/PanelTheme.swift" \
  "$SCRIPT_DIR/PetEntryView.swift" \
  "$SCRIPT_DIR/PetFigure.swift" \
  "$SCRIPT_DIR/PetInteraction.swift" \
  "$SCRIPT_DIR/PetLook.swift" \
  "$SCRIPT_DIR/PetPlay.swift" \
  "$SCRIPT_DIR/PetWhisper.swift" \
  "$SCRIPT_DIR/PetMotion.swift" \
  "$SCRIPT_DIR/PetSkins.swift" \
  "$SCRIPT_DIR/PetTaskCard.swift" \
  "$SCRIPT_DIR/PixelPet.swift" \
  "$SCRIPT_DIR/PixelText.swift" \
  "$SCRIPT_DIR/SkinLibrary.swift" \
  "$SCRIPT_DIR/TaskStore.swift" \
  "$SCRIPT_DIR/ThoughtStore.swift" \
  "$SCRIPT_DIR/WorkGoalProjection.swift" \
  "$SCRIPT_DIR/WorkGoals.swift" \
  "$SCRIPT_DIR/WorkGoalDetails.swift" \
  "$SCRIPT_DIR/WorkPage.swift" \
  "$SCRIPT_DIR/WorkEventVisibility.swift" \
  "$SCRIPT_DIR/WorkStore.swift" \
  -o "$CONTENTS/MacOS/AgentPet"

MACOSX_DEPLOYMENT_TARGET=13.0 swiftc \
  -target "$(uname -m)-apple-macosx13.0" \
  -parse-as-library -O -swift-version 6 -strict-concurrency=complete \
  "$SCRIPT_DIR/TopicLabeler.swift" \
  -o "$CONTENTS/MacOS/TopicLabeler"

ICON_BUILDER="$STAGE_DIR/GenerateIcon"
MACOSX_DEPLOYMENT_TARGET=13.0 swiftc \
  -target "$(uname -m)-apple-macosx13.0" \
  -O -framework AppKit \
  "$SCRIPT_DIR/GenerateIcon.swift" \
  -o "$ICON_BUILDER"
ICONSET="$STAGE_DIR/AgentPet.iconset"
"$ICON_BUILDER" "$ICONSET"
iconutil -c icns -o "$CONTENTS/Resources/AgentPet.icns" "$ICONSET"

# Full Xcode compiles this catalog in CI. The local build keeps working with
# Command Line Tools; the traditional .icns remains available as a fallback.
ASSETS_CAR="${AGENT_PET_ASSETS_CAR:-$SCRIPT_DIR/prebuilt/Assets.car}"
if [[ -f "$ASSETS_CAR" ]]; then
  python3 "$SCRIPT_DIR/validate_asset_catalog.py" "$ASSETS_CAR"
  cp -X "$ASSETS_CAR" "$CONTENTS/Resources/Assets.car"
  plutil -insert CFBundleIconName -string AppIcon "$CONTENTS/Info.plist"
fi

cp -X "$COLLECTOR_SOURCE" "$CONTENTS/Resources/collector.py"
cp -X "$SCRIPT_DIR/../collector/token_tracker.py" "$CONTENTS/Resources/token_tracker.py"
# Optional local integration, selected explicitly at build time.
if [[ -n "${LINU_CONTACT_SOURCE:-}" ]]; then
  cp -X "$LINU_CONTACT_SOURCE" "$CONTENTS/Resources/contact_stats.py"
fi
cp -X "$SCRIPT_DIR/../collector/topic_context.py" "$CONTENTS/Resources/topic_context.py"
cp -X "$SCRIPT_DIR/../collector/topic_labels.py" "$CONTENTS/Resources/topic_labels.py"
cp -X "$SCRIPT_DIR/../collector/triage.py" "$CONTENTS/Resources/triage.py"
cp -X "$SCRIPT_DIR/../collector/live_evidence.py" "$CONTENTS/Resources/live_evidence.py"
cp -X "$SCRIPT_DIR/../collector/codex_frame.py" "$CONTENTS/Resources/codex_frame.py"
cp -X "$SCRIPT_DIR/../collector/running_codex.py" "$CONTENTS/Resources/running_codex.py"
cp -X "$SCRIPT_DIR/../collector/mac_codex.py" "$CONTENTS/Resources/mac_codex.py"
cp -X "$SCRIPT_DIR/../collector/work_items.py" "$CONTENTS/Resources/work_items.py"
ditto --norsrc --noextattr "$SCRIPT_DIR/../skins" "$CONTENTS/Resources/skins"
rm "$CONTENTS/Resources/skins/cut_sheets.py"
if [[ -f "$SCRIPT_DIR/../README.md" ]]; then
  cp -X "$SCRIPT_DIR/../README.md" "$CONTENTS/Resources/SETUP.md"
else
  cp -X "$SCRIPT_DIR/README.md" "$CONTENTS/Resources/SETUP.md"
fi
chmod 755 "$CONTENTS/MacOS/AgentPet"
chmod 755 "$CONTENTS/MacOS/TopicLabeler"
plutil -lint "$CONTENTS/Info.plist"
xattr -cr "$APP_BUNDLE"
codesign --force --sign - "$CONTENTS/MacOS/TopicLabeler"
codesign --force --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
mkdir -p "${OUTPUT_BUNDLE:h}"
rm -rf "$OUTPUT_BUNDLE"
ditto "$APP_BUNDLE" "$OUTPUT_BUNDLE"
xattr -cr "$OUTPUT_BUNDLE"
xattr -d com.apple.FinderInfo "$OUTPUT_BUNDLE" 2>/dev/null || true
xattr -d 'com.apple.fileprovider.fpfs#P' "$OUTPUT_BUNDLE" 2>/dev/null || true
codesign --verify --deep --strict "$OUTPUT_BUNDLE"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ "${AGENT_PET_SKIP_REGISTRATION:-0}" != 1 ]]; then
  if [[ ! -x "$LSREGISTER" ]]; then
    print -u2 "Launch Services registration tool is unavailable"
    exit 1
  fi
  "$LSREGISTER" -f "$OUTPUT_BUNDLE"
  AGENT_PET_BUNDLE="$OUTPUT_BUNDLE" swift -e '
    import AppKit
    import CoreServices
    import Foundation
    let expected = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AGENT_PET_BUNDLE"]!).standardizedFileURL
    let url = URL(string: "agentpet://task")!
    if NSWorkspace.shared.urlForApplication(toOpen: url)?.standardizedFileURL != expected {
      let status = LSSetDefaultHandlerForURLScheme("agentpet" as CFString, "local.agentpet.desktop" as CFString)
      guard status == noErr else {
        fputs("Could not set agentpet URL handler (\(status))\n", stderr)
        exit(1)
      }
    }
    guard NSWorkspace.shared.urlForApplication(toOpen: url)?.standardizedFileURL == expected else {
      fputs("Launch Services did not resolve agentpet to \(expected.path)\n", stderr)
      exit(1)
    }
  '
fi
print "Built $OUTPUT_BUNDLE"
