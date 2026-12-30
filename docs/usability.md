# Usability: what the hand expects

完整的离线章节见 [简体中文使用手册](guide/README.zh-Hans.md) 与 [English user guide](guide/README.en.md)。快捷键、格式和限制表由共享定义生成并随应用提供。

The question behind every row: would somebody who scans, culls and prints film
expect this movement to do that, without reading a manual? Each habit was tried
on the window, compared with what a light table, an enlarger or the usual photo
editors do, and fixed where it felt wrong. The rules live in shared Swift and
are tested in `Tests/JNLStudioTests/HabitTests.swift`; the movements on the
window in `ui/e2e/habits.spec.ts`; the order of quick commands in
`Tests/JNLStudioBridgeTests`, and the whole path with the real engine in
`ui/e2e-real`.

| # | Habit | Found | Now |
|---|---|---|---|
| 1 | Grab a crop edge a few pixels beside the line | The edge jumped to the pointer | It keeps the distance it was grabbed at |
| 2 | Drag a corner of a fixed ratio straight down | Nothing happened: only one axis counted | The crop follows the hand on both axes |
| 3 | Hold Shift or Option / Alt while dragging a free crop | No effect | Shift keeps the shape, Option / Alt the centre, also when pressed late |
| 4 | Drag beside the crop to straighten | Nothing happened | The photo turns with the hand, with a fine grid and the angle |
| 5 | Grab a crop handle on the edge of the picture | Half of it was clipped, a near miss turned the photo | Handles reach over the edge and along the whole side |
| 6 | Esc in the middle of a crop | It kept the crop | It gives the crop up; undo finds it again. Return and a double-click keep it |
| 7 | Arrow keys while cropping | They left the photo | They nudge the frame, faster with Shift |
| 8 | Pick a ratio and drag, or press Esc, at once | On Windows the drag could lose the ratio and Esc could keep it | Commands act in the order they were made |
| 9 | Undo while spotting dust or cropping | The tool closed | The tool stays in the hand |
| 10 | Double-click the photo to check focus | It zoomed to the middle, and to 200 % | The pixels under the pointer at 100 %, the next one shows the whole photo |
| 11 | Wheel or pinch on a face | The middle of the photo grew | The zoom stays around the pointer, and the photo cannot be dragged out of sight |
| 12 | Next frame while zoomed in, to compare sharpness | The zoom was lost | Zoom and place stay |
| 13 | Hold Space to move the photo with a tool open | Space pressed the last button or painted dust | Space is the hand as long as it is down |
| 14 | Hold `\` for a glance at the original | Key repeat flickered, and releasing during a slow decode could leave the original on screen | A tap switches. Release a hold or tap again to return, even while the original loads. |
| 15 | Hold a tool's letter a bit too long | The tool flickered on and off | Repeats are ignored |
| 16 | Press a key that cannot work now | Silence | A short reason: select, convert, relink or wait first |
| 17 | Up and down in the contact sheet | They moved one photo | They move by rows; a short last row ends at its last photo |
| 18 | Double-click a thumbnail | Nothing | The photo opens large in the lightbox |
| 19 | Reject or rate a photo away under a filter | The selection was lost and the arrows started over at the first photo | The neighbour takes its place |
| 20 | Move a photo to the trash and go on | The grid jumped to the start | The next photo is selected |
| 21 | Repeat a rating key by accident | Nothing lost, kept as it was | The same rating stays; a colour key is a switch |
| 22 | Type an exact value, or step it with the arrows | macOS had no field, Windows applied it only on leaving | Click and type; ↑ / ↓ nudge at once, Shift and Option / Alt change the pace, Esc restores |
| 23 | Ctrl / ⌘ F, type, Return | No key for the search; Return stayed in the field | The cursor goes to the search, Esc empties it, Return goes back to the photos |
| 24 | Arrange the panes once | Windows forgot them | Panes, widths and thumbnail size come back |
| 25 | Know how large the dust brush is before painting | Windows showed it only while painting | A ring follows the pointer on both platforms |
| 26 | Grab a tiny dust spot or its source | On Windows only the exact circle counted | 7 and 9 pixels around it count, as on macOS |
| 27 | Move a mask, a chart corner or a dust source | On Windows its centre jumped to the pointer | It stays where it was grabbed |
| 28 | Export, then look for the files | A sentence that also counted earlier exports | It counts this run and leads to the files, or to why some failed |
| 29 | Open the shortcuts page | On Windows a key without a name blanked the window | Every key has a name, and the gestures on the photo are listed |
| 30 | Copy, paste or sync right after an adjustment | The answer vanished after a tenth of a second, when the picture finished rendering | The answer stays; the report of the render waits for the next photo |
| 31 | Click a switch in the inspector while the film is measured again | The analysis above it changed its height, or vanished for a moment on macOS, and the click missed | The last analysis stays until the new one is there; nothing below moves |
| 32 | Export the same photo twice in a row | On Windows the second time said nothing, because the answer was the same | Every action gets its answer, also the same one again |
| 33 | Read the rating under a small thumbnail | On Windows the star lay over the number | The number stands beside the star |
| 34 | Look for a function in the menus | Up to 33 rows in one column, most of them grey, laid over the menu bar on Windows, with labels that only made sense beside their panel | Seven menus named after what they work on, at most 16 rows in groups, one level of submenus, full names; the palette says where a command lives |
| 35 | Check for updates over a slow line | “Checking for updates…” stood there for minutes while 45 MB came in, a break started over on macOS, and asking during the automatic download was refused | The notice shows size, bar and time left, goes on after a break, joins a running download and can be put away |
| 36 | Pull each side of the film frame by hand, on upright, turned and mirrored photos and zoomed in | On macOS the left and top side followed at half speed and trembled, because the drag was measured in the frame that was moving; top and bottom were swapped; on turned photos the sliders named the sides of the scan; only a small grip could be caught; on Windows a portrait photo lay with its lower side under the floating bar | Every side and corner stays under the pointer (0 pt off in 30 steps, no step back), can be caught anywhere, is named as one sees it, and is never covered by a bar |
| 37 | Undo, then at once do something else | The late “Undone” took away the answer to the second action; a preset only answered once the photo was drawn | An action answers at once and its answer is never covered by an earlier one |
| 38 | Set a tilted scan upright, then frame it, crop it, spot dust, place a mask or a sample | Every tool went back to the scan as it was shot: the frame lay askew around an upright picture, or the picture jumped back to its tilt, and what was cut off by straightening could not be reached | The whole scan is turned first. All tools work on the upright picture with an upright frame, the frame shrinks and grows back with the angle, and it can reach every real pixel |
| 39 | Get from a tilted scan to a clean frame | Straighten, open the frame tool, drag four sides, measure again | “Fit to Film Frame” does it in one step and one undo, for one photo or a selection; without clear edges it says so and changes nothing |
| 40 | Straighten a photo that is upright already | — (found while checking row 38) after a turn, the edge of the film could pass for a line in the picture and undo it | The second look gives the same answer as the first |
| 41 | Bend the curve while the history is open | Add a point, then a second one, without looking away | The history stood above the controls and pushed them down by a line with every edit; it now comes last |
| 42 | Pick a tool from the bar under the photo on the Mac | Crop, heal, mask, density, each from another panel | The matching panel opens, as on Windows |
| 43 | Watch an export in the queue window, clear it, close it | Reach the files afterwards | The notice waits until it can be seen; its time ran out behind the window before |

Not changed on purpose: the same rating key twice does not clear the rating,
since culling repeats keys often and a lost rating would go unnoticed; `0`
clears it.
