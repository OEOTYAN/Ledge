#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Ledge"
BUNDLE_ID="${LEDGE_BUNDLE_ID:-io.github.oeotyan.Ledge}"
CONFIGURATION="${BUILD_CONFIGURATION:-release}"
OUTPUT_APP="$ROOT_DIR/outputs/$APP_NAME.app"
INSTALLED_APP="$HOME/Applications/$APP_NAME.app"
AGENT_PLIST="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
LOG_DIR="$HOME/Library/Logs/$APP_NAME"
cd "$ROOT_DIR"

stop_app() {
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  for _ in {1..20}; do
    pgrep -x "$APP_NAME" >/dev/null || return 0
    sleep 0.1
  done
}

install_login_agent() {
  [[ -d "$INSTALLED_APP" ]] || { echo "Run $0 run first" >&2; exit 1; }
  mkdir -p "$(dirname "$AGENT_PLIST")" "$LOG_DIR"
  cp "$ROOT_DIR/script/LaunchAgent.plist" "$AGENT_PLIST"
  /usr/bin/plutil -replace ProgramArguments -json "[\"/usr/bin/open\",\"-g\",\"$INSTALLED_APP\"]" "$AGENT_PLIST"
  /usr/bin/plutil -insert StandardOutPath -string "$LOG_DIR/launchd.out.log" "$AGENT_PLIST"
  /usr/bin/plutil -insert StandardErrorPath -string "$LOG_DIR/launchd.err.log" "$AGENT_PLIST"
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST"
  launchctl enable "gui/$(id -u)/$BUNDLE_ID"
  echo "Login agent: $INSTALLED_APP"
}

case "$MODE" in
  launch|--launch)
    stop_app
    open -n -g "$INSTALLED_APP"
    exit 0
    ;;
  install-login|--install-login|install-service|--install-service)
    install_login_agent
    exit 0
    ;;
  uninstall-login|--uninstall-login|uninstall-service|--uninstall-service)
    launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
    rm -f "$AGENT_PLIST"
    exit 0
    ;;
  service-status|--service-status|login-status|--login-status)
    [[ -f "$AGENT_PLIST" ]] && plutil -extract ProgramArguments json -o - "$AGENT_PLIST" || true
    launchctl print "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null | sed -n '1,18p' || true
    pgrep -x "$APP_NAME" || true
    exit 0
    ;;
  run|build|--verify|verify|--debug|debug|--logs|logs|--telemetry|telemetry|--fixture|fixture)
    ;;
  *)
    echo "Usage: $0 [run|build|launch|install-login|uninstall-login|service-status|--verify|--debug|--logs|--telemetry|--fixture]" >&2
    exit 2
    ;;
esac

swift build -c "$CONFIGURATION"
BUILD_BINARY="$(swift build -c "$CONFIGURATION" --show-bin-path)/$APP_NAME"
mkdir -p "$ROOT_DIR/outputs"
STAGING_DIR="$(mktemp -d "$ROOT_DIR/outputs/.stage.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGED_APP="$STAGING_DIR/$APP_NAME.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$BUILD_BINARY" "$STAGED_APP/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/script/Info.plist" "$STAGED_APP/Contents/Info.plist"
if [[ ! -f "$ROOT_DIR/script/AppIcon.icns" && -f "$ROOT_DIR/script/generate_icon.swift" ]]; then
  swift "$ROOT_DIR/script/generate_icon.swift" "$ROOT_DIR/script"
fi
if [[ -f "$ROOT_DIR/script/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/script/AppIcon.icns" "$STAGED_APP/Contents/Resources/AppIcon.icns"
fi
/usr/bin/plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$STAGED_APP/Contents/Info.plist"

SIGN_IDENTITY="${LEDGE_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | sed -nE 's/^[[:space:]]*[0-9]+\) ([A-F0-9]{40}) ".*"$/\1/p' | head -n 1)"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="-"
  echo "No development certificate available; ad-hoc builds require renewed Accessibility authorization." >&2
fi
codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none "$STAGED_APP"
codesign --verify --strict "$STAGED_APP"

if [[ "$MODE" != "build" && "$MODE" != "fixture" && "$MODE" != "--fixture" ]]; then stop_app; fi
rm -rf "$OUTPUT_APP"
ditto "$STAGED_APP" "$OUTPUT_APP"
if [[ "$MODE" == "build" ]]; then
  echo "$OUTPUT_APP"
  exit 0
fi

if [[ "$MODE" == "fixture" || "$MODE" == "--fixture" ]]; then
  FIXTURE_APP="$ROOT_DIR/outputs/LedgeFixture.app"
  rm -rf "$FIXTURE_APP"
  ditto "$OUTPUT_APP" "$FIXTURE_APP"
  mv "$FIXTURE_APP/Contents/MacOS/$APP_NAME" "$FIXTURE_APP/Contents/MacOS/LedgeFixture"
  plutil -replace CFBundleExecutable -string "LedgeFixture" "$FIXTURE_APP/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string "$BUNDLE_ID.fixture" "$FIXTURE_APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "LedgeFixture" "$FIXTURE_APP/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string "Ledge Test" "$FIXTURE_APP/Contents/Info.plist"
  plutil -replace LSUIElement -bool false "$FIXTURE_APP/Contents/Info.plist"
  codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$FIXTURE_APP"
  open -n "$FIXTURE_APP" --args --fixture
  exit 0
fi

mkdir -p "$HOME/Applications"
rm -rf "$INSTALLED_APP"
ditto "$OUTPUT_APP" "$INSTALLED_APP"
if [[ -f "$AGENT_PLIST" ]]; then
  install_login_agent
  sleep 0.3
  stop_app
fi

case "$MODE" in
  --debug|debug)
    lldb -- "$INSTALLED_APP/Contents/MacOS/$APP_NAME"
    ;;
  --logs|logs)
    open -n -g "$INSTALLED_APP"
    log stream --info --style compact --predicate "process == '$APP_NAME'"
    ;;
  --telemetry|telemetry)
    open -n -g "$INSTALLED_APP" --args --diagnostics "$LOG_DIR/state.json"
    log stream --info --style compact --predicate "subsystem == '$BUNDLE_ID'"
    ;;
  --verify|verify)
    open -n -g "$INSTALLED_APP" --args --diagnostics "$LOG_DIR/state.json"
    sleep 1
    pgrep -x "$APP_NAME"
    ;;
  run)
    open -n -g "$INSTALLED_APP"
    ;;
esac
