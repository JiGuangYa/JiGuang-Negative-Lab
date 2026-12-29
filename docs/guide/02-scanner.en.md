# Using a scanner
<!-- topic: scanner -->
## Settings in the scanning software
- Scan as a positive or as raw data. Do not let the software convert the negative.
- Turn off automatic exposure, automatic colour and sharpening.
- Save 16-bit TIFF files. JPEG has only 8 bits, and skies can show steps after strong adjustments.
- Leave a little film edge around each frame.
- If the scanner has an infrared channel, save it in the TIFF. JNL uses it to [remove dust](10-dust.en.md).

If the software has already made a positive, choose [Treat as slide film](app:command/treatAsSlide). Do not develop it again.

<!-- topic: strips -->
## Several frames in one scan
Choose [Split film strip](app:command/split). JNL finds the frames; you can also use a template or drag the borders. Splitting only stores where the frames are. The file stays whole.

<!-- topic: formats -->
## Files JNL opens
- RAW: NEF, NRW, CR2, CR3, ARW, DNG, RAF, RW2, ORF, PEF.
- Pictures: TIFF, JPEG, PNG, HEIC, HEIF, BMP.

On Windows, reduced previews of newly imported linear DNG scans show the whole scan before cropping. Earlier imports keep their previous preview area so saved developments stay consistent. Full-size exports still read the whole scan.
