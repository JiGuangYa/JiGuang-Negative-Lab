# Exposure brackets of one negative

JNL combines two or three whole copies of one negative when a dense scene needs
more than one capture can hold. The source files remain untouched. The generated
16-bit TIFF is a new original and carries its ordered source IDs in the library.

## Measurement and bounds

- Decoders provide full-resolution float32 scene-linear RGB. No display curve or
  development adjustment is applied before registration.
- `SameViewRegistration` is reused for rigid subpixel translation and rotation.
  The overlap is cropped to coordinates present in every accepted source.
- Exposure gains are medians of channel ratios from at least 32 reliable overlap
  samples. Samples near the measured low and high code limits are excluded. The
  three channel medians must agree within 0.16 EV and the robust residual must
  stay below 0.25 EV. A span below 0.35 EV is treated as same exposure.
- Values near black or a clipped peak receive low weight. Normalized samples that
  disagree by more than 35% with the local median are discarded, which avoids
  halos and colour shifts. At least two reliable inputs are counted in the detail
  retention statistic.
- The weighted linear result is multiplied by `1 / max(1, peak)` before writing
  uncompressed 16-bit linear-sRGB TIFF strips. The description records all gains,
  measured relative EV values and the multiplier. Values above display white are
  therefore retained until this documented common normalization.
- Different dimensions, weak or flat signals, clipped frames, incompatible colour
  ratios, local movement, unrelated frames and incomplete files are refused. An
  exclusive hidden stage file is removed after cancellation or a failed write.

The registration and merge are shared by macOS and Windows. Only the platform
adapter that decodes a source differs.
