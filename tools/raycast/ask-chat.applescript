#!/usr/bin/osascript

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Ask Browsa Chat
# @raycast.mode silent
# @raycast.packageName Browsa
# @raycast.icon 🧭
# @raycast.description Asks a question in a new chat tab.
# @raycast.argument1 { "type": "text", "placeholder": "Question" }

on run argv
	tell application "Browsa" to ask chat (item 1 of argv)
end run
