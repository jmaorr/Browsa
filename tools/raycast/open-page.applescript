#!/usr/bin/osascript

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Open in Browsa
# @raycast.mode silent
# @raycast.packageName Browsa
# @raycast.icon 🧭
# @raycast.description Opens an address in a new tab.
# @raycast.argument1 { "type": "text", "placeholder": "example.com" }

on run argv
	set address to item 1 of argv
	if address does not start with "http" then set address to "https://" & address
	tell application "Browsa" to open page address
end run
