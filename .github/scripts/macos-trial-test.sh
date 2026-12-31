#!/usr/bin/env bash
# Installs a VibeLink package on this Mac and uses it like a person would. A failed MUST ends the
# run red; a failed INFO is only written down.
#   macos-trial-test.sh <dmg> <version> <language>
set -uo pipefail
dmg="$1"; version="$2"; language="$3"
mkdir -p out; failed=0
note() { printf '%s\n' "$*" | tee -a out/result.txt; }
result() { # MUST|INFO name exit-code detail
  if [ "$3" = 0 ]; then note "PASS  $2  ${4:-}"; else note "FAIL($1)  $2  ${4:-}"; [ "$1" = MUST ] && failed=1; fi
}
limit() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }
shot() { screencapture -x "out/$1.png" 2>/dev/null || true; }
field() { sed -n "s/^ *\"$1\": \"\(.*\)\".*/\1/p" | head -1; }
# `open` hands on the environment of its caller; the Finder gives a program only this one.
start_app() { env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL="$login_shell" TMPDIR="$TMPDIR" PATH=/usr/bin:/bin:/usr/sbin:/sbin open -a "$app"; }
cpu_of() { top -l 2 -s 10 -pid "$1" -stats cpu | tail -1 | tr -d ' '; }
login_shell="$(dscl . -read "/Users/$USER" UserShell | awk '{print $2}')"
app=/Applications/VibeLink.app; bin="$app/Contents/MacOS"; cli="$bin/vibelink"

cat > windows.swift <<'S'
import CoreGraphics
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in all {
  let owner = w[kCGWindowOwnerName as String] as? String ?? ""
  let layer = w[kCGWindowLayer as String] as? Int ?? 0
  let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
  print("\(owner)|\(layer)|\(b["Width"] ?? 0)x\(b["Height"] ?? 0)|\(b["X"] ?? 0)|\(b["Y"] ?? 0)")
}
S
swiftc -O windows.swift -o windows 2>/dev/null
# A real click: the window draws its own buttons, so there is no element that a script could press.
cat > click.swift <<'S'
import CoreGraphics
import Foundation
let at = CGPoint(x: Double(CommandLine.arguments[1])!, y: Double(CommandLine.arguments[2])!)
for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
  CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: .left)!.post(tap: .cghidEventTap)
  usleep(150000)
}
S
swiftc -O click.swift -o click 2>/dev/null
windows_of() { ./windows | awk -F'|' '$1 ~ /VibeLink/ && $2 == 0 {split($3, s, "x"); if (s[1] > 300) n++} END {print n + 0}'; }
password_window() { ./windows | grep -iE 'SecurityAgent|coreauth|universalAccessAuthWarn' | tr '\n' ' '; }
ready() { # seconds: waits until the command reaches the daemon
  local start=$SECONDS
  while [ $((SECONDS - start)) -lt "$1" ]; do
    limit 12 "$cli" status > out/status.txt 2>&1 && { echo $((SECONDS - start)); return 0; }
    sleep 1
  done
  echo "$1"; return 1
}

note "macOS $(sw_vers -productVersion) $(uname -m), language $language, shell $login_shell"
defaults write -g AppleLanguages "(\"$language\")"; defaults write -g AppleLocale "${language/-/_}"
# An agent that only the shell of the user knows.
mkdir -p "$HOME/only-here"; printf '#!/bin/sh\necho "agent found"\n' > "$HOME/only-here/trialagent"; chmod +x "$HOME/only-here/trialagent"
echo 'export PATH="$HOME/only-here:$PATH"' >> "$HOME/.zprofile"; echo 'export PATH="$HOME/only-here:$PATH"' >> "$HOME/.bash_profile"

hdiutil attach -readonly -nobrowse -mountpoint /tmp/dmg "$dmg" >/dev/null && cp -R /tmp/dmg/*.app /Applications/; hdiutil detach /tmp/dmg >/dev/null
codesign --verify --deep --strict "$app"; result MUST 'signature is intact' $?
[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version" ]; result MUST "version $version" $?
spctl -a -vv "$app" > out/gatekeeper.txt 2>&1; result INFO 'Apple accepts the developer (Gatekeeper)' $? "$(tr '\n' ' ' < out/gatekeeper.txt)"

start_app; opened=$SECONDS
for _ in $(seq 40); do [ "$(windows_of)" -gt 0 ] && break; sleep 0.5; done
[ "$(windows_of)" -gt 0 ]; result MUST 'the window opens' $? "after about $((SECONDS - opened)) s"
cat > screen.swift <<'S'
import CoreGraphics
let b = CGDisplayBounds(CGMainDisplayID()); print("\(Int(b.width)) \(Int(b.height))")
S
swiftc -O screen.swift -o screen 2>/dev/null; screen=$(./screen)
./windows | awk -F'|' -v screen="$screen" '$1 ~ /VibeLink/ && $2 == 0 {split($3, s, "x"); split(screen, d, " "); if (s[1] > 300) {print $3 " at " $4 "," $5 " on " d[1] "x" d[2]; bad = $4 < 0 || $5 < 0 || $4 + s[1] > d[1] || $5 + s[2] > d[2]}} END {exit bad}' > out/place.txt
result MUST 'the whole window is on the screen' $? "$(cat out/place.txt)"
s=$(ready 45); result MUST 'the vibelink command reaches the daemon' $? "after $s s: $(head -c 160 out/status.txt | tr '\n' ' ')"
sleep 6; shot 1-start
p=$(password_window); [ -z "$p" ]; result MUST 'macOS asks for no password' $? "$p"

ws=$("$cli" workspace create --name Proof --folder "$HOME" 2>out/workspace-error.txt | field id); [ -n "$ws" ]; result MUST 'a workspace is made' $? "$(head -c 200 out/workspace-error.txt)"
"$cli" workspace open --workspace "$ws" >/dev/null 2>&1
pane=$("$cli" terminal create --workspace "$ws" --program /bin/zsh 2>out/terminal-error.txt | field id); [ -n "$pane" ]; result MUST 'a terminal is made' $? "$(head -c 200 out/terminal-error.txt)"
read_pane() { limit 15 "$cli" terminal read --workspace "$ws" --pane "$pane" --plain 2>/dev/null; }
type_line() { limit 20 "$cli" terminal send --workspace "$ws" --pane "$pane" --enter --text "$1" >/dev/null 2>&1; }
sees() { for _ in $(seq 20); do read_pane | grep -q "$1" && return 0; sleep 1; done; return 1; }
type_line 'echo "answer $((6 * 7))"'; sees 'answer 42'; result MUST 'a terminal runs a command' $?
type_line 'trialagent'; sees 'agent found$\|agent found[^"]'; result MUST 'a terminal finds a program of the shell PATH' $?
type_line 'printf "\xed\x95\x9c\xea\xb8\x80 %s\n" "$LANG"'; sees '한글'; result MUST 'a terminal shows Hangul' $?
type_line 'ls -la /System/Library | head -20'; sleep 4; shot 2-terminal

# The keyboard: the runner lets osascript press keys on most images.
echo -n 'echo "pasted $((40 + 2))"' | pbcopy
osascript -e 'tell application "VibeLink" to activate' >/dev/null 2>&1; sleep 2
osascript -e 'tell application "System Events" to keystroke "v" using command down' -e 'delay 1' -e 'tell application "System Events" to key code 36' > out/keys.txt 2>&1
sees 'pasted 42'; result INFO 'Cmd+V and Enter work in a terminal' $? "$(head -c 160 out/keys.txt)"; shot 3-paste

pid=$(pgrep -f 'MacOS/app$' | head -1); d=$(pgrep -f 'MacOS/app --daemon' | head -1); sleep 10
note "at rest: window $(cpu_of "$pid")% CPU, daemon $(cpu_of "$d")% CPU, one terminal"

# In the browser of a pane.
"$cli" browser new-tab --workspace "$ws" --pane "$pane" --url https://example.com > out/browser.txt 2>&1; sleep 8
"$cli" browser state --workspace "$ws" --pane "$pane" >> out/browser.txt 2>&1; grep -q 'Example Domain' out/browser.txt; result INFO 'the browser of a pane opens a page' $? "$(grep -m1 -i 'error\|message' out/browser.txt | head -c 200)"
shot 4-browser
"$cli" --json computer capabilities > out/computer.txt 2>&1; result INFO 'computer control answers' $? "$(head -c 200 out/computer.txt)"

# The close button of the window hides it; a click on the icon in the Dock brings it back.
osascript -e 'tell application "VibeLink" to activate' >/dev/null 2>&1; sleep 1
at=$(./windows | awk -F'|' '$1 ~ /VibeLink/ && $2 == 0 {split($3, s, "x"); if (s[1] > 300) {printf "%d %d", $4 + s[1] - 23, $5 + 19; exit}}')
./click $at > out/close.txt 2>&1; echo "clicked at $at" >> out/close.txt
sleep 3; n=$(windows_of); shot 5-closed
if [ "$n" = 0 ]; then start_app; sleep 4; [ "$(windows_of)" -gt 0 ]; result MUST 'a hidden window comes back from the Dock' $?; else result INFO 'the test could close the window' 1 "$(tr '\n' ' ' < out/close.txt | head -c 200)"; fi

sleep 15; ps -o pid,rss,pcpu,command -p "$pid" -p "$d" | tee out/processes.txt
note "at rest: window $(ps -o rss= -p "$pid" | awk '{printf "%.0f MB", $1/1024}') $(cpu_of "$pid")% CPU, daemon $(ps -o rss= -p "$d" | awk '{printf "%.0f MB", $1/1024}') $(cpu_of "$d")% CPU, a page is open in the browser"

# A daemon that died, and a complete second start.
kill -9 "$d"; s=$(ready 45); result INFO 'the open window starts a new daemon after a crash' $? "after $s s"
pkill -f 'MacOS/app' ; sleep 4; pkill -9 -f 'MacOS/app'; pkill -9 -f vibelink-terminal-host; sleep 2
start_app; s=$(ready 45); result MUST 'it starts a second time' $? "after $s s"
"$cli" workspace list 2>/dev/null | grep -q '"Proof"'; result MUST 'the workspace is still there' $?
sleep 5; shot 6-second-start; p=$(password_window); [ -z "$p" ]; result MUST 'no password at the second start' $? "$p"

# An update: the same programs with another signature.
pkill -f 'MacOS/app'; sleep 4; pkill -9 -f 'MacOS/app'; pkill -9 -f vibelink-terminal-host
before=$(codesign -dvvv "$bin/app" 2>&1 | grep '^CDHash'); touch "$app/Contents/Resources/trial"
for f in vibelink vibelink-terminal-host vibelink-computer-host; do codesign -f -s - --preserve-metadata=entitlements -i "com.vibelink.trial.$f" "$bin/$f" 2>/dev/null; done
codesign -f -s - --preserve-metadata=entitlements,identifier "$app" 2>/dev/null
[ "$before" != "$(codesign -dvvv "$bin/app" 2>&1 | grep '^CDHash')" ]; result INFO 'the update has another signature' $?
start_app; s=$(ready 45); result MUST 'it starts after an update' $? "after $s s"
sleep 12; shot 7-after-update; p=$(password_window); [ -z "$p" ]; result INFO 'no password after an update' $? "$p"

ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -iE '^(app|vibelink)' > out/crashes.txt; [ ! -s out/crashes.txt ]; result MUST 'no crash report' $? "$(tr '\n' ' ' < out/crashes.txt)"
find "$HOME/Library/Application Support" "$HOME/.vibelink" -iname '*.log*' -path '*ibe*ink*' -exec sh -c 'echo "== $1"; tail -150 "$1"' _ {} \; > out/logs.txt 2>/dev/null
{ echo "### $(uname -m)"; echo '```'; cat out/result.txt; echo '```'; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit $failed
