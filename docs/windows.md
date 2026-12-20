# JiGuang Negative Lab on Windows

The Windows x64 host runs on Windows 10 and 11 with Microsoft Edge WebView2
Evergreen. Extract the whole zip before running `JiGuangNegativeLabWindows.exe`,
or use the per-user installer. The installer registers Open With without
changing default image associations.

The host and the TypeScript UI are developed in separate batches. A host-only
build can run `--self-test` and `--smoke-screenshot <directory>` without the UI.
A regular launch needs the compiled `ui/index.html` beside the executable.
The Studio endpoint currently reports capabilities only.
