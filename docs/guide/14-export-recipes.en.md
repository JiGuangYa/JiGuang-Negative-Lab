# Export recipes

**File › Export current photo…** supports JPEG, TIFF and PNG, 8/16-bit output, and sRGB, Display P3 or Adobe RGB. JPEG is always 8-bit. The long edge is limited to 256–30,000 pixels. JNL never enlarges an original.

An export recipe stores format, depth, colour space, size, sharpening, border, filename template and metadata. Tokens include `{name}`, `{roll}`, `{stock}`, `{seq}`, `{date}`, `{rating}`, `{camera}`, `{iso}`, `{frame}`, `{shot}`, `{sleeve}`, `{developer}` and `{push}`.

**Export with Previous Settings** reuses the last confirmed recipe and folder. The export queue pauses when a disk is full, a folder is offline or writing is denied. After fixing the folder, continue the queue. Replacement writes a complete temporary file first and keeps the old file when writing fails.

JPEG and TIFF exports can write the shooting date to EXIF and XMP. A web album is local HTML, uses no network and contains no location data.
