#!/usr/bin/env bash
# Generates GrokNotesIOS.xcodeproj (gitignored) from project.yml using XcodeGen.
#
# Optional overrides (without modifying project.yml):
#   GROKNOLA_TEAM_ID=XXXXXXXXXX
#   GROKNOLA_IOS_BUNDLE_ID=com.example.groknola.ios
#   ./scripts/generate-ios-project.sh --open
set -euo pipefail
cd "$(dirname "$0")/.."

OPEN_XCODE=0
for arg in "$@"; do
  case "$arg" in
    --open) OPEN_XCODE=1 ;;
    -h|--help)
      echo "Usage: [GROKNOLA_TEAM_ID=...] [GROKNOLA_IOS_BUNDLE_ID=...] $0 [--open]"
      exit 0
      ;;
    *)
      echo "error: unknown option '$arg'" >&2
      exit 1
      ;;
  esac
done

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is not installed." >&2
  echo "Install it with Homebrew: brew install xcodegen" >&2
  exit 1
fi

PROJECT="GrokNotesIOS.xcodeproj"
mkdir -p build/ios

xcodegen generate --spec project.yml

PBXPROJ="$PROJECT/project.pbxproj"
if [ -n "${GROKNOLA_TEAM_ID:-}" ]; then
  python3 - "$PBXPROJ" "$GROKNOLA_TEAM_ID" <<'PY'
import re, sys
path, team = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()
text = re.sub(r'DEVELOPMENT_TEAM = "?5WSQ84GF3U"?;', f"DEVELOPMENT_TEAM = {team};", text)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY
  echo "Applied DEVELOPMENT_TEAM override: $GROKNOLA_TEAM_ID"
fi

if [ -n "${GROKNOLA_IOS_BUNDLE_ID:-}" ]; then
  python3 - "$PBXPROJ" "$GROKNOLA_IOS_BUNDLE_ID" <<'PY'
import re, sys
path, bundle_id = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()
text = re.sub(r'PRODUCT_BUNDLE_IDENTIFIER = "?com\.neverfield\.groknola\.ios"?;', f"PRODUCT_BUNDLE_IDENTIFIER = {bundle_id};", text)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PY
  echo "Applied PRODUCT_BUNDLE_IDENTIFIER override: $GROKNOLA_IOS_BUNDLE_ID"
fi

echo "Generated $PROJECT"
echo "Open in Xcode: open \"$PROJECT\""

if [ "$OPEN_XCODE" = 1 ]; then
  open "$PROJECT"
fi
