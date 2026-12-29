# Using a scanner
<!-- topic: scanner -->
## Settings in the scanning software
- Scan as a positive or as raw data. Do not let the software convert the negative.
- Turn off automatic exposure, automatic colour and sharpening.
- Save 16-bit TIFF files. JPEG has only 8 bits, and skies can show steps after strong adjustments.
- Leave a little film edge around each frame.
- If the scanner has an infrared channel, save it in the TIFF. JNL uses it to [remove dust](10-dust.en.md).

If the software has already made a positive, choose [Treat as slide film](app:command/treatAsSlide). Do not develop it again.

<!-- topic: copy-check -->
## Check a copy stand
Select a scan and open **Frame → Corner focus and lighting**, or expand [Negative Density](app:command/negativeHealth). Verify the film aperture first. Keep the holder, perforations and borders outside it. The positions follow the named frame’s rotation and mirror before the final crop. Neither check edits the photo or changes flat-field calibration.

- **Compare roll** looks for the same weaker corner or pair of adjacent corners across at least three different, detailed scans made with the same setup. It compares each corner with the center and opposite corner. Versions of one photo count once. A soft portrait, grain, low resolution, clipping or missing detail may leave too little evidence. Try different subjects with detail across the frame. Check film flatness and camera alignment, then refocus on the grain. A repeated pattern alone cannot identify the cause.
- **Measure as blank** is only for a scan of the empty holder over the light. Select that file and confirm the aperture, setting it manually if needed. The check compares opposite sides across the middle 75% of the aperture. A difference of 0.30 EV or more gives the darker side. Symmetric lens falloff cancels out. Center the light, check the diffuser and measure again. A smooth scene can resemble a blank. Never use a photograph to judge the light.

<!-- topic: strips -->
## Several frames in one scan
Choose [Split film strip](app:command/split). JNL finds the frames; you can also use a template or drag the borders. Splitting only stores where the frames are. The file stays whole.

<!-- topic: formats -->
## Files JNL opens
- RAW: NEF, NRW, CR2, CR3, ARW, DNG, RAF, RW2, ORF, PEF.
- Pictures: TIFF, JPEG, PNG, HEIC, HEIF, BMP.

On Windows, reduced previews of newly imported linear DNG scans show the whole scan before cropping. Earlier imports keep their previous preview area so saved developments stay consistent. Full-size exports still read the whole scan.
