# Develop negatives with jnl

The app includes one command-line executable. Installation leaves PATH unchanged.
Use the path to your own copy of the app if you moved it.

On macOS, in Terminal or a shell script

```sh
jnl="/Applications/JiGuang Negative Lab.app/Contents/MacOS/jnl"
"$jnl" --version
"$jnl" presets
"$jnl" develop "scans" --out "prints" --roll --format tiff --depth 16
```

On Windows, in PowerShell

```powershell
$jnl = "$env:LOCALAPPDATA\Programs\JiGuang Negative Lab\jnl.exe"
& $jnl --help
& $jnl presets
& $jnl develop "scans" --out "prints" --roll --format tiff --depth 16
```

For a portable Windows installation, use `jnl.exe` beside the app executable.

## Commands

```text
jnl --version
jnl --help
jnl presets [--json]
jnl develop --help
jnl develop INPUT… --out FOLDER [--preset NAME|FILE] [--format jpeg|tiff]
    [--depth 8|16] [--color-space sRGB|displayP3|adobeRGB1998]
    [--long-edge N] [--quality N] [--suffix TEXT] [--roll] [--overwrite] [--json]
```

Give one or more files or folders. Quote paths containing spaces. Prefix a relative filename starting with a dash with `./`. Folders are searched recursively for supported photos. Of a RAW + JPEG pair in a folder, only the RAW is developed. The camera JPEG stays protected even with `--suffix= --overwrite`. Each platform uses its own app decoder, including camera RAW support. macOS uses Core Image and the app’s Metal kernels. Windows uses WIC, LibRaw and the portable renderer. Availability depends on camera model and installed codecs.

- Each negative is developed independently by default. With `--roll`, all inputs form one roll. JNL first measures the whole roll and then applies the same film base, roll white and automatic balance as a fresh app batch with default settings. Frames with their own verified border keep it. A roll needs enough comparable frames to lend a base or white.
- Use `jnl presets` to see built-in and saved preset names. Quote a name containing spaces, or pass a single-preset file exported by JNL. A file path takes precedence over a name. Missing or ambiguous presets and unavailable LUTs are errors. The command reads saved presets from the app’s presets.json or `JNL_PRESETS_PATH`. A referenced LUT comes from the app’s color-looks.json or `JNL_COLOR_LOOKS_PATH`. It never opens the photo library or writes to these catalogues.
- `--out` selects one folder for all results. JNL creates it as needed. For example, `frame.nef` becomes `frame-JNL.jpg`. Use `--suffix "-print"` to change the suffix. Use `--suffix=` to keep the original stem, even in shells that drop empty arguments. Use up to 48 letters, digits, spaces, hyphens or underscores with no surrounding whitespace.
- JPEG defaults to 8 bits, sRGB and quality 95. `--quality` accepts whole numbers from 10 to 100 for JPEG only. TIFF defaults to 16 bits and Display P3 and also accepts 8 bits. Use `--color-space` to change the profile. `--long-edge` limits the longer side to 256–30000 pixels without enlarging the image. Omit it for full resolution.
- An existing output is a failure unless `--overwrite` is set. JNL never replaces an input or a file already produced in this run. It writes beside the destination and publishes the complete file with a rename. Ctrl-C cancels pending work and removes the temporary file when the encoder returns. Finished exports remain in place.

## Scripts

`jnl presets --json` returns an array of objects with `name` and `builtIn`. With `jnl develop --json`, read stdout one JSON object per line. Use the input path to match each result, since failures during roll analysis can arrive first. A successful photo carries `output`; a failed one carries `error`. The final line gives counts. All diagnostics go to stderr.

```jsonl
{"input":"scans/frame.nef","ok":true,"output":"prints/frame-JNL.jpg"}
{"input":"scans/damaged.jpg","ok":false,"error":"No readable photo found."}
{"total":2,"succeeded":1,"failed":1}
```

Paths in actual results are absolute. Exit status is 0 on complete success, 1 for a failed photo or operational error, 2 for invalid arguments and 130 for cancellation. Invalid arguments produce one diagnostic line before processing begins.

Read stdout through the summary. If you redirect both streams, drain them concurrently so a full pipe cannot block the command. When a reader closes stdout early, the next write stops the batch with status 1. As with Ctrl-C, finished files remain in place, including any export completed just before the pipe closed.
