"""Set the date on Photos items by id. WRITES to the library.

usage: python3 -I set_dates.py < dates.tsv     (lines: photos_id <TAB> YYYY-MM-DD HH:MM:SS, local time)

For files with no embedded date (scans, PNGs, screenshots), Photos shows the file date after import;
set the decided date here, using the ids import.py logged. 100 items per AppleScript call.
"""
import subprocess
import sys

SET_DATE = """
on run argv
  tell application "Photos"
    repeat with i from 1 to count of argv by 2
      set {y, mo, d, s} to my parts(item (i + 1) of argv)
      set dt to current date
      set day of dt to 1
      set year of dt to y
      set month of dt to mo
      set day of dt to d
      set time of dt to s
      set date of media item id (item i of argv) to dt
    end repeat
  end tell
end run
on parts(t)
  set AppleScript's text item delimiters to " "
  set {y, mo, d, s} to text items of t
  return {y as integer, mo as integer, d as integer, s as integer}
end parts
"""


def main():
    args = []
    for line in sys.stdin:
        if not line.strip():
            continue
        pid, when = line.rstrip("\n").split("\t")
        day, clock = when.split(" ")
        y, mo, d = map(int, day.split("-"))
        h, mi, s = map(int, clock.split(":"))
        args += [pid, f"{y} {mo} {d} {h * 3600 + mi * 60 + s}"]  # day set to 1 first so Feb 30 can't roll over
    for i in range(0, len(args), 200):
        res = subprocess.run(["osascript", "-e", SET_DATE, *args[i:i + 200]], capture_output=True, text=True)
        if res.returncode != 0:
            sys.exit(f"setting dates failed after {i // 2} items: {res.stderr.strip()}")
    print(f"dates set on {len(args) // 2} items")


if __name__ == "__main__":
    main()
