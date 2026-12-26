# The `.jnlroll` format, version 1

A roll package holds one roll of film in one file, to take it to another
computer or to keep it for good. It is an ordinary ZIP file: `unzip`, Finder and
Windows Explorer open it, and the originals in it are the original files, byte for
byte.

```text
roll.json                   the roll, its photos and their settings
looks/<uuid>.json           each LUT these photos or their snapshots use
originals/<path>            the original files, when they were included
manifest.json               what is in the package, with checksums
```

- **ZIP.** Every entry is stored, not compressed. Names are UTF-8. A package over
  4 GB uses ZIP64; a single original has to be smaller than 4 GB.
- **`manifest.json`** has `format` (`"jnlroll"`), `version` (`1`), `name`,
  `created`, `photos` (their number) and `entries`: `path`, `bytes`, `sha256`
  in lower-case hexadecimal, and `modified` for originals. Dates are seconds since
  1 January 2001 UTC, as in `library.json`. A reader refuses a higher `version`.
- **`roll.json`** has `roll`, written like a roll in `library.json`, and `files`,
  which gives the path of the original for the id of each photo. It is the path below
  `originals/`, also when the originals are not included. The `url` of a photo means
  nothing here.
- **Left out:** folders of the computer it was made on, where photos were
  exported to, and photos in the trash.
- **Paths** use `/`, never begin with one and have no empty, `.` or `..` part. Characters
  and names Windows cannot store are replaced when the package is written. No two paths
  differ only in case.

## Reading

JNL treats a package like any file from the internet. It checks the directory
before anything else: at most 20,000 entries, all inside the file, none overlapping,
none compressed, only safe paths. `manifest.json` may have 16 MB, `roll.json` 128 MB, all
LUTs together 256 MB. Files are read and written in pieces of 1 MB and compared
with their SHA-256; only picture files are unpacked, into a new folder. If anything is
wrong, the library stays as it was and the folder is removed.

A package becomes a new roll with new ids. Originals that are not in it are looked for
beside the package and among the photos of the library, then in a folder the user
chooses; what is still missing can be found later like any offline original.

## Checking a package without JNL

```sh
unzip roll.jnlroll -d roll
shasum -a 256 roll/originals/*
```

The numbers are those in `manifest.json`.
