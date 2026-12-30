# A first positive in five minutes
JNL turns camera copies and scans of film into positives. The originals stay where they are and are never changed, and every step can be undone.

1. In the File menu, choose [Import film](app:command/importPhotos) and pick the folder with your film pictures. You can also drop the folder on the window. One folder becomes one roll.
2. Click a photo and choose [Develop negative](app:command/convert). The orange goes and the negative becomes a positive.
3. If the picture is tilted or shows the film edge, choose [Fit to film frame](app:command/fitFrame).
4. If the colour is off, open [White balance](app:panel/whiteBalance) and move Temperature and Tint. If it is too light or too dark, move Exposure in [Tone](app:panel/tone).
5. With just this photo selected, [Export current photo](app:command/exportSelection) exports only this photo. To finish your first roll, use the option below the photo to develop the remaining negatives and export all the photos. Slides and finished photos keep their edits.
6. Check how many photos and files you will get and where they will go. For full-size JPEGs, the starting settings are sRGB and 95% quality. Extra plans add files. Choose **Add to queue** to start writing, or cancel to keep editing.

You can close the hint. To come back later, open the roll’s menu and choose [Export roll](app:command/exportRoll). If negatives were skipped, choose **Convert first**. Relink any offline originals. To develop the visible photos without exporting, choose [Develop all](app:command/batch).

<!-- topic: window -->
## The window
- Rolls and albums are on the left, then the contact sheet, the photo in the middle and the inspector on the right.
- The inspector has five pages: Develop, Color, Local, Frame and Info.
- If you cannot find something, open [Commands](app:command/palette) and type its name. If you do not know the name, search this guide.
- A blue link in this guide shows the command or the panel it names. It never changes a photo.

<!-- topic: undo -->
## If something goes wrong
- [Undo](app:command/undo) goes back one step. Changes to a whole roll count as one step.
- [Undo](app:command/undo) and [Redo](app:command/redo) name the edit they will change. In Develop, open History to jump between the last 200 steps. A new edit after Undo replaces the steps ahead.
- [Reset adjustments](app:command/reset) removes all adjustments of the photo. A negative turns orange again; just develop it once more.
- [Lock development](app:command/lock) protects a finished photo from every adjustment and roll command.
- To try another look, first choose [Save development snapshot](app:command/saveSnapshot), or [Create virtual copy](app:command/virtualCopy) to keep both.
