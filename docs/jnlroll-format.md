# `.jnlroll` roll packages

JNL roll packages are ordinary ZIP files with a small, documented layout. The
archive uses ZIP **store** entries only, so a reader never has to allocate an
unbounded decompression buffer.

```text
manifest.json                 format, version, entries and checksums
roll.json                     one FilmRoll, with relative source paths
looks/<uuid>.json              LUTs referenced by the roll or its snapshots
originals/<relative-path>      optional original bytes
```

`manifest.json` has `format: "jnlroll"` and `version: 1`. Each listed entry
contains its byte count and a JNL checksum. Readers reject newer versions,
absolute paths, `..` path components, duplicate entries, unsupported compression,
entries over 128 MiB, archives over 512 MiB and checksum mismatches. A package
never contains an absolute path or an original unless the exporter explicitly
selected **Include originals**. Import always creates a new roll and new asset
IDs. Existing files and archives are never overwritten.
