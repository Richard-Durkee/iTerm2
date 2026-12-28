#!/bin/bash
# Drives a built iTerm2 with AppleScript and prints PASS or FAIL per check.
# For a throwaway CI machine only: it edits the TCC database.
[ "$CI" = true ] || { echo "CI only"; exit 2; }
APP=$1
SUITE=$2
OUT=$PWD/results/$SUITE
mkdir -p "$OUT"

for db in "/Library/Application Support/com.apple.TCC/TCC.db" "$HOME/Library/Application Support/com.apple.TCC/TCC.db"; do
  for client in /bin/bash /usr/bin/osascript /opt/hca/hosted-compute-agent; do
    for target in com.googlecode.iterm2 com.apple.systemevents; do
      sudo sqlite3 "$db" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier_type,indirect_object_identifier,flags) VALUES ('kTCCServiceAppleEvents','$client',1,2,3,1,0,'$target',0);" || echo "TCC insert failed: $client"
    done
  done
done

# Settings for the test suite name: a profile with a hotkey (F19), and tmux windows as tabs.
DP="$HOME/Library/Application Support/$SUITE/DynamicProfiles"
mkdir -p "$DP"
cat > "$DP/hotkey.json" <<'J'
{"Profiles": [{"Name": "HK", "Guid": "tabids-hotkey", "Has Hotkey": true, "HotKey Key Code": 80,
  "HotKey Characters": "\uf716", "HotKey Characters Ignoring Modifiers": "\uf716", "HotKey Modifier Flags": 0}]}
J
# Release builds may not use the suite, so the normal locations get the same settings.
mkdir -p "$HOME/Library/Application Support/iTerm2/DynamicProfiles"
cp "$DP/hotkey.json" "$HOME/Library/Application Support/iTerm2/DynamicProfiles/"
for domain in "$SUITE" com.googlecode.iterm2; do defaults write "$domain" OpenTmuxWindowsIn -int 1; done

"$APP/Contents/MacOS/iTerm2" -suite "$SUITE" > "$OUT/app.log" 2>&1 &
PID=$!
sleep 20
shot() { screencapture -x "$OUT/$1.png"; }
shot launch

# Runs AppleScript from stdin inside a tell block, with a hard time limit.
osa() {
  { echo 'with timeout of 25 seconds'; echo "tell application \"$APP\""; cat; echo 'end tell'; echo 'end timeout'; } > "$OUT/cur.applescript"
  perl -e 'alarm 40; exec @ARGV' osascript "$OUT/cur.applescript" 2>&1
}
note() { echo "NOTE  $1: $2" | tee -a "$OUT/summary.txt"; }
check() { # name, expected regex, actual
  if [[ "$3" =~ ^($2)$ ]]; then echo "PASS  $1: $3"; else echo "FAIL  $1: got [$3] want [$2]"; fi | tee -a "$OUT/summary.txt"
}

# Opens a window with tabs A, B, C, D; each session is named after its letter.
FOUR='
set w to (create window with default profile)
set name of current session of current tab of w to "A"
repeat with n in {"B", "C", "D"}
  tell w to create tab with default profile
  set name of current session of current tab of w to (n as text)
end repeat
delay 1
'
# The first event can bring up macOS's permission prompt. Allow is its default button.
echo 'count of windows' | osa > "$OUT/prime.txt" &
sleep 6
shot prompt
if [ ! -s "$OUT/prime.txt" ]; then
  osascript -e 'tell application "System Events" to key code 36'
  sleep 3
  shot prompt-answered
fi
wait %2 2>/dev/null
note "first event" "$(cat "$OUT/prime.txt")"

check "windows" '[0-9]+' "$(echo 'count of windows' | osa)"

check "example closes A and C" 'B D ' "$(osa <<A
$FOUR
set ids to {}
repeat with i from 1 to 4
  set end of ids to unique ID of current session of tab i of w
end repeat
select tab 3 of w
set t to current tab of w
close tab 1 of w
delay 1
close t
delay 1
set out to ""
repeat with i from 1 to count of tabs of w
  set u to unique ID of current session of tab i of w
  repeat with k from 1 to 4
    if item k of ids is u then set out to out & (item k of {"A", "B", "C", "D"}) & " "
  end repeat
end repeat
return out
A
)"

check "saved session survives an earlier close" 'same' "$(osa <<A
$FOUR
select tab 3 of w
set s to current session of current tab of w
set u to unique ID of s
close tab 1 of w
delay 1
if unique ID of s is u then return "same"
return "different"
A
)"

check "tab id round trip" 'true' "$(osa <<A
$FOUR
set i to id of tab 2 of w
set u to unique ID of current session of tab 2 of w
return (unique ID of current session of tab id i of w) is u
A
)"

check "closed tab is an error" 'error -[0-9]+' "$(osa <<A
$FOUR
select tab 3 of w
set t to current tab of w
close t
delay 1
try
  return "found " & (unique ID of current session of t)
on error number n
  return "error " & n
end try
A
)"

check "position, whose, repeat, create, split" '4 1 4 5 2' "$(osa <<A
$FOUR
set a to count of tabs of w
set b to count of (sessions of tab 2 of w whose name contains "B")
set c to 0
repeat with t in tabs of w
  set c to c + (count of sessions of t)
end repeat
tell w to set nt to (create tab with default profile)
set d to count of tabs of w
tell current session of nt to split vertically with default profile
delay 1
return "" & a & " " & b & " " & c & " " & d & " " & (count of sessions of nt)
A
)"
shot basics

SE="tell application \"System Events\" to tell (first process whose unix id is $PID)"
note "menu Window > Tab" "$(osascript -e "$SE to get name of menu items of menu 1 of menu item \"Tab\" of menu 1 of menu bar item \"Window\" of menu bar 1" 2>&1)"

check "undo close keeps other references" 'same 4' "$(osa <<A
$FOUR
activate
select tab 3 of w
set t to current tab of w
set u to unique ID of current session of t
close tab 1 of w
delay 1
$SE to click menu item "Undo Close" of menu 1 of menu bar item "Shell" of menu bar 1
delay 3
if (unique ID of current session of t) is u then return "same " & (count of tabs of w)
return "different"
A
)"
shot undo

# A tab that moves to another window: old references fail, a new one works.
check "move to a new window" 'old: error -[0-9]+, new: same, left: 3' "$(osa <<A
$FOUR
activate
select tab 3 of w
set t to current tab of w
set u to unique ID of current session of t
$SE to click menu item "Move Tab to New Window" of menu 1 of menu item "Move Tab" of menu 1 of menu item "Tab" of menu 1 of menu bar item "Window" of menu bar 1
delay 3
try
  set r to "old: found " & ((unique ID of current session of t) is u)
on error number n
  set r to "old: error " & n
end try
set nt to current tab of current window
if (unique ID of current session of nt) is u then
  set r to r & ", new: same"
else
  set r to r & ", new: different"
end if
return r & ", left: " & (count of tabs of w)
A
)"
shot move

# Hotkey window.
check "hotkey window tab reference" 'same' "$(osa <<'A'
set w to (create hotkey window with profile "HK")
delay 2
tell w to create tab with default profile
tell w to create tab with default profile
select tab 2 of w
set t to current tab of w
set u to unique ID of current session of t
close tab 1 of w
delay 1
if unique ID of current session of t is u then return "same"
return "different"
A
)"
shot hotkey

# tmux integration. The tmux tabs are in the window that was not there before.
BEFORE=$(echo 'id of every window' | osa)
osa <<A
set w to (create window with default profile)
tell current session of w to write text "$(command -v tmux) -L $SUITE -CC new -s $SUITE"
return id of w
A
sleep 6
for i in 1 2 3; do tmux -L $SUITE new-window -t $SUITE; sleep 2; done
shot tmux
note "windows before tmux" "$BEFORE"
note "windows with tmux" "$(osa <<'A'
set out to ""
set allIds to id of every window
repeat with i in allIds
  set j to i as integer
  set out to out & j & ":" & (count of tabs of window id j) & " "
end repeat
return out
A
)"
check "tmux tab reference" 'same, left: 3' "$(osa <<A
set old to {$BEFORE}
set found to missing value
set allIds to id of every window
repeat with i in allIds
  set j to i as integer
  if old does not contain j and (count of tabs of window id j) is 4 then set found to j
end repeat
if found is missing value then return "no tmux window with 4 tabs"
set w to window id found
select tab 3 of w
set t to current tab of w
set u to unique ID of current session of t
-- Closing a tmux tab from a script asks whether to kill or hide it, so tmux closes it here.
do shell script "$(command -v tmux) -L $SUITE kill-window -t $SUITE:0"
delay 3
if unique ID of current session of t is u then return "same, left: " & (count of tabs of w)
return "different"
A
)"
shot tmux-after
note "tmux windows left" "$(tmux -L $SUITE list-windows -t $SUITE 2>&1 | wc -l)"

kill -0 $PID && note "app" "still running" || note "app" "EXITED"
tmux -L $SUITE kill-server
{ echo "### $SUITE"; cat "$OUT/summary.txt"; } >> "$GITHUB_STEP_SUMMARY"
kill $PID
sleep 3
kill -9 $PID 2>/dev/null
! grep -q '^FAIL' "$OUT/summary.txt"
