# Contact sheets and printing
<!-- topic: contact-sheet -->
## Contact sheets
[Export contact sheet](app:command/contactSheet) puts a roll on a page, as in the darkroom.

- There are 5×7 and 6×6 layouts for 35mm and a 3×4 layout for 120 film.
- The paper is A4 or 8×10 inches, black or white.
- It can show frame number, film stock, date and file name, and draw the sprocket holes.
- Save it as a file or print it directly.

<!-- topic: print -->
## Print photos
[Print Photos](app:command/printPhotos) puts one photo on each page and turns the page as needed. “Fit paper” shows the whole photo. “Fill” cuts off what does not fit. Printer, paper and copies are chosen in the print window of the system.

The printer driver looks after the colours, so they may differ from the screen. Try a small print first.

### Combine frames

Select two to six developed photos. Choose **Edit** → [Combine Frames](app:command/composeFrames). You can also start in [Print Photos](app:command/printPhotos) or in the output submenu on a selected photo. All originals must be online.

Use the arrow buttons to move a frame earlier or later, or focus a button with Tab and press Space. Choose a row or a column. A row matches heights and a column matches widths, without enlarging the smallest frame. Each crop, rotation and development stays intact. The gap is a percentage of that common side. Set it to zero for touching edges.

Check the pixel dimensions under the preview. A source can have up to 80 megapixels, subject to the computer’s limit. The combined picture can have up to 48 megapixels and a 30,000 px long edge. If full size is too large, choose a shorter edge.

- **Export Picture** queues one new JPEG or 16-bit TIFF in the chosen colour space. Choose a folder. JNL adds a number if the name is taken. The file contains no source metadata. Cancel or retry in the export queue. It keeps the order and edits you chose. If a scan or calibration changes, combine the frames again.
- **Print** fits the whole picture on one sheet with the chosen margin. The printer receives sRGB. Neither action changes the roll or the individual photos.

<!-- topic: web-album -->
## Web albums
[Export web album](app:command/webAlbum) makes a page your friends can open in any browser, as a folder or as a single HTML file you can send.
