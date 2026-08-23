# JNL public film fixtures

JNL does not depend on private photographs for release validation. The fixture
catalog in `manifest.json` pins two CC0 sources from Wikimedia Commons:

- a real 16-bit Kodak Ektar 100 negative scan with an infrared fourth channel;
- a 16-bit ColorChecker scene used as deterministic synthetic-negative ground
  truth.

Run `./scripts/fetch-public-fixtures.sh` to download the compact 960 px files
into the ignored `Tests/.fixture-cache` directory. Every download is checked by
both byte count and SHA-256 before it replaces the local cache. Run with
`--full` only for manual/nightly memory testing of the two roughly 160 MB
originals.

The real Ektar scan is a uniform medium-density grain sample. It validates TIFF
decode, precision, orange-mask statistics, infrared-alpha isolation and memory;
it is not a color-rendering reference. Color accuracy is tested with a
deterministic negative synthesized from the pinned ColorChecker scene.
