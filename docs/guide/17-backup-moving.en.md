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

<!-- topic: damaged -->
## The library cannot be opened
JNL asks first and does not overwrite anything. You can restore the latest backup, or open the library read-only and look. The damaged file is kept.
