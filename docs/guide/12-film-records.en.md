# Shooting records
<!-- topic: records -->
## Write down every frame
The [Frame log](app:command/frameLog) holds date, aperture, shutter, lens, place and note for each frame.

- “Fill Down” repeats a cell in all frames below; frame numbers count up.
- If you copied the film from its end, choose “Count down from the end”.
- “Fill missing dates” fills only empty dates.
- Choose “Import CSV or GPX…” or drop a single local file on the table. CSV, TSV and text tables need column names. Rows match by frame number, or by film order when unnumbered. Empty fields are filled directly. If values conflict, review them before replacing anything.

You can also fill in a single photo on the [Info page](app:panel/record).

## Match places from GPX
1. Enter the date and time shown on the camera for each frame. To limit the roll, select several photos before opening the log.
2. Choose a UTF-8 GPX 1.0 or 1.1 file with timed track points or waypoints. The limit is 8 MB and 50,000 points. Each time needs Z or an explicit UTC offset.
3. Enter the camera’s UTC offset in minutes. For UTC+05:30 enter 330, for UTC−04:00 enter −240. Update the preview. The written times stay as they are.
4. Check each frame against the first point in the same minute. JNL uses its name or coordinates. It skips missing or repeated frame times, overlapping segments and gaps. It never interpolates or looks up a place online.
5. Uncheck unwanted rows. Locked frames stay untouched. Replacing existing values requires turning on “Replace existing values”. Cancel with Escape or apply the checked changes in one undoable step.

GPX places stay in the library. They are omitted from CSV, exported photos and web albums. A place you type yourself is an ordinary exportable note.

<!-- topic: record-use -->
## What records are good for
- You can search for them and use them in smart albums.
- They are written into exported files, so the date is the day of the picture and not of the copy.
- A contact sheet can print frame number, date and film stock.
- The [Film yearbook](app:command/yearbook) counts how much you shot each year, and which films and lenses you used most.
