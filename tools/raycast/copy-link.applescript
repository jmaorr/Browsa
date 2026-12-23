#!/usr/bin/osascript

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Copy Link of Browsa Tab
# @raycast.mode silent
# @raycast.packageName Browsa
# @raycast.icon 🧭
# @raycast.description Copies the address of the tab in front, as a Markdown link.

tell application "Browsa" to set t to active tab
if t is missing value then return "No tab in front"
tell application "Browsa" to set the clipboard to "[" & (title of t) & "](" & (URL of t) & ")"
return "Copied"
