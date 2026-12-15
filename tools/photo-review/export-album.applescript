on run argv
set albumName to item 1 of argv
set dest to POSIX file (item 2 of argv)
tell application "Photos"
set ms to media items of album albumName
set out to ""
repeat with m in ms
set out to out & (id of m) & tab & (filename of m) & tab & ((date of m) as «class isot» as string) & linefeed
end repeat
export ms to (dest as alias) without using originals
return out
end tell
end run
