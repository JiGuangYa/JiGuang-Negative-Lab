# Import
<!-- topic: import -->
## Files and folders
Choose [Import film](app:command/importPhotos), or drop a folder on the window.

- With several folders you can make one roll of each, or put everything into one.
- Keep RAW and JPEG pairs together. Both files can be imported. [Find New Photos](app:command/findNewPhotos) prefers RAW when both are present.
- Before adding photos, JNL lists paths already in the library. A renamed copy appears beside its original only after every byte matches. Choose Skip duplicates, Import anyway or restore photos from the trash. Cancel import stops the whole selection, including new photos. Files new to the library stay together even if their contents match.
- You can cancel at any time. The library then stays as it was.

If a folder becomes unavailable while JNL reads it, reconnect the drive or restore read access, then import again. Check the filename in the alert.

JNL remembers where the originals are. It does not copy or move them. If a roll folder is renamed, JNL checks nearby folders within a bounded range and offers “Relink” when the names, sizes and saved file information identify one place. You can always use [Finding originals](topic:relink).

## After an interruption
When you reopen this library, check the filename, count and destination. Choose **Resume import** to check the originals and review duplicates again. JNL remembers your roll or folder grouping and reuses unchanged file information. It reads the current XMP sidecars. **Discard import** clears the request and keeps every original and verified copy. Cancelling also clears the request.

If media are missing, reconnect them in the same location and resume. For card copies, confirm the destinations again. If a file or the destination roll has changed, discard the request and select the files again. Close any other writer before reopening a locked library.

The initial folder search, read-only libraries, storage without file locking, roll packages and Shortcuts actions have no resumable file list. Check the library and restart the original action. If JNL reports a damaged import record, quit and set that named record aside before trying again.

<!-- topic: card -->
## From a memory card
JNL asks whether to copy the files to a disk first. If you do, every file is checked after copying, and JNL tells you when the card can be removed. You can save a second copy at the same time.

If a copy fails, keep the card connected. Check both destinations and retry with the same folders. JNL checks the copies already there and reuses those that match.

If you use the files on the card directly, the photos go offline when the card is removed.

<!-- topic: import-convert -->
## Develop right after importing
Turn on “Remove the mask after importing” under Library in [Settings](app:settings). It is off at first.

<!-- topic: new-photos -->
## More photos in the same folder
Choose [Find New Photos](app:command/findNewPhotos) in the Roll menu. Only photos that are not in the library are added.

<!-- topic: shortcuts-import -->
## Import a folder with Shortcuts
On Mac, add “Import Folder” in Shortcuts and choose a folder. The action links the originals in that folder and its subfolders as one new roll, even if already linked elsewhere, and returns the number of photos saved. Keep the folder in place. If a supported photo cannot be read, no roll is added.

On Windows, choose [Import film](app:command/importPhotos) and select a folder. For several folders, choose to put everything in one roll.
