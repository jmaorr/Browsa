#!/usr/bin/osascript

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Switch to Browsa Tab
# @raycast.mode silent
# @raycast.packageName Browsa
# @raycast.icon 🧭
# @raycast.description Goes to the first open tab whose title or address has these words.
# @raycast.argument1 { "type": "text", "placeholder": "Words in the title or address" }

on run argv
	set wanted to item 1 of argv
	tell application "Browsa"
		repeat with t in tabs
			if title of t contains wanted or URL of t contains wanted then
				switch to t
				return
			end if
		end repeat
	end tell
	return "No open tab has “" & wanted & "”"
end run
