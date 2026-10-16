# JNL public film fixtures

JNL does not depend on private photographs for release validation. The fixture
catalog in `manifest.json` pins two CC0 sources from Wikimedia Commons:

- a real 16-bit Kodak Ektar 100 negative scan with an infrared fourth channel;
- a 16-bit ColorChecker scene used as deterministic synthetic-negative ground
  truth.

Run `./scripts/fetch-public-fixtures.sh` to download the compact 960 px files
into the ignored `Tests/.fixture-cache` directory. Wikimedia periodically
re-renders these thumbnails and refreshes their PNG metadata (`tIME`, `tEXt`,
`eXIf`) without changing the image, so each preview is pinned by
`pixelSHA256`: a SHA-256 of the decoded, unfiltered scanlines computed by
`scripts/png-pixel-digest.py` (Python standard library only). A download that
does not decode to exactly the pinned pixels never replaces the local cache. Run with
`--full` only for manual/nightly memory testing of the two roughly 160 MB
originals; those immutable originals keep exact byte-count and SHA-1 pins.

The real Ektar scan is a uniform medium-density grain sample. It validates TIFF
decode, precision, orange-mask statistics, infrared-alpha isolation and memory;
it is not a color-rendering reference. Color accuracy is tested with a
deterministic negative synthesized from the pinned ColorChecker scene.
