# Backup and a new computer
<!-- topic: backup -->
## What to back up
- The originals: these are up to you. JNL does not include them. Keep at least one more copy on another disk.
- The library: all adjustments, ratings, records and albums.

Choose a backup folder under Library in [Settings](app:settings), best on another disk. Every day JNL backs up the library, presets, strip templates, LUTs, albums, copy stand settings and the export queue. To do it at once, choose [Back up now](app:command/backupNow).

<!-- topic: new-computer -->
## Move to a new computer
Libraries are the same on macOS and Windows and can move either way.

1. On the old computer, choose [Back up now](app:command/backupNow) and wait until JNL says that the backup was checked.
2. Copy the backup folder and the originals to the new computer.
3. Install JNL there, choose [Restore from backup folder](app:command/restoreArchive) and pick the folder with the date.
4. Quit JNL and open it again.
5. Choose [Find originals](app:command/findOriginals) and show JNL where the originals are now.

JNL keeps a copy of the current library before it restores one.

<!-- topic: roll-package -->
## Take a single roll with you
To hand one roll to another computer or to archive it, you do not have to move the whole library.

1. Right-click the roll in the sidebar and choose [Package Roll](app:command/packageRoll).
2. “Include Originals…” makes a file that is complete on its own. “Settings Only…” makes a small one, but the other computer needs the same originals.
3. On the other computer, double-click the `.jnlroll` file or drag it into JNL. JNL asks where to put the originals and adds a new roll. It is never mixed with a roll you have.

Adjustments, versions, ratings, notes, shooting records and the LUTs in use are all in the package. Photos in the trash are not. Packages open on macOS and Windows alike. They are ordinary ZIP files, so the originals can be taken out without JNL.

<!-- topic: damaged -->
## The library cannot be opened
JNL asks first and does not overwrite anything. You can restore the latest backup, or open the library read-only and look. The damaged file is kept.
