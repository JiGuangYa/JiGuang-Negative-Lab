# JNL release and CI (macOS and Windows)

JNL 0.19.0 uses separate gates for portable logic, SDK compatibility and macOS 27 runtime behavior. This is necessary because GitHub's stable `macos-26` image can run the shared Foundation-only core, while the current `xcode-27` public-preview image supplies the macOS 27 SDK on a macOS 26 host. The latter can compile JNL but cannot execute an app whose minimum system is macOS 27.

JNL ships both platforms from one commit, one version, one annotated tag and one
GitHub Release. The repository is public, so GitHub-hosted Actions minutes are free.
The `JNL Windows` workflow runs on every push and pull request. The hosted macOS
workflow (`jnl-macos.yml`) runs on pushes and pull requests that change the Swift
package, sources, tests, scripts, docs or the parity registry. The full macOS 27 runtime gate is
still `./scripts/release-preflight.sh --with-public-fixtures` on a macOS 27 Mac.

## CI layers

| Gate | Environment | Required behavior |
| --- | --- | --- |
| Shared core | GitHub-hosted `macos-26`, Swift 6.3.2 | Runs `JNLCoreTests` and `jnl-core-cli self-test` with an explicit macOS 15 deployment triple. No AppKit target is executed. |
| App SDK build | GitHub-hosted `xcode-27` | Confirms a macOS 27 SDK, builds the release app, validates Info.plist and strict ad-hoc signature, then uploads a short-lived CI artifact. |
| Full runtime | Optional self-hosted macOS 27 Apple-silicon runner | Runs the complete diagnostic suite with pinned public fixtures and builds the app. Enable with repository variable `JNL_ENABLE_MACOS27_SELF_HOSTED=true`; required labels are `self-hosted`, `macOS`, `ARM64`, `jnl-macos27`. |
| Windows | GitHub-hosted Windows Server 2025, Swift 6.3.2 (`windows.yml`) | Builds the web UI and every Swift target, runs the shared, Windows and UI tests and the Windows side of the parity check, packages the portable zip and the per-user installer, and on a `v*` tag attaches both to the draft Release. Two runners share the work: one compiles and runs the shared, WIC and bridge tests, the other checks the UI, builds the release and exercises the packaged app. The run is green only when both are. |

The uploaded macOS artifact is ad-hoc signed for CI verification. It is not a Developer ID distribution, is not notarized and should not be described as such.

The optional self-hosted macOS 27 gate never runs for `pull_request` events. The
Windows test and package jobs are read-only; a separate tag-only job receives
`contents: write` solely to attach its verified artifact to an already-created
draft release.

## Local release preflight

The default command is intentionally strict:

```bash
./scripts/release-preflight.sh
```

It verifies:

1. `VERSION`, `CFBundleShortVersionString` and the macOS 27 minimum system metadata agree. The updater orders builds by `CFBundleVersion`, which `build-app.sh` sets from `git rev-list --count HEAD`. Preflight rejects a hand-written `CFBundleVersion` in `Support/Info.plist` and the `APP_VERSION` / `APP_BUILD` test overrides.
2. Git has full history and the worktree is clean. Both preflight (including `--metadata-only`) and update publishing refuse shallow clones because the history boundary changes the count. Use a full clone or fetch the missing history before retrying. `--allow-dirty` only relaxes the worktree check for local diagnostics.
3. On GitHub tag builds, or when `--require-tag` is supplied, HEAD carries the annotated tag `v<VERSION>`. A lightweight tag with this name on HEAD fails even during a local metadata check.
4. Shared unit tests, CLI self-test, macOS integration diagnostics, release app build, output Info.plist and strict ad-hoc signature all complete. Both the tests and the app build first check that the committed `JNLKernels.metallib` matches `JNLKernels.ci.metal` (`./scripts/build-metal-kernels.sh --check`); no Metal Toolchain is needed for that.
5. With `--require-tag` (so always from `package-release.sh`), or with `--require-windows-ci`, a successful `JNL Windows` workflow run exists for the exact HEAD commit. It needs an authenticated GitHub CLI. Inside GitHub Actions this check is skipped, because the workflows are the evidence there.
6. `node scripts/check-parity.mjs --strict` passes: every feature in `parity/features.json` is marked on macOS and on Windows and has a test reference. A feature present on only one platform blocks the release.
7. A clean preflight does not modify tracked or untracked Git state. Ignored scratch/build outputs are allowed.

An ordinary branch build does not require a tag. If HEAD also carries an older tag, it is reported but does not block development; the exact release tag becomes mandatory only with `--require-tag` or a GitHub tag event.

Pinned public fixtures and a private real camera-RAW sample are optional gates:

```bash
./scripts/release-preflight.sh --with-public-fixtures
./scripts/release-preflight.sh \
  --with-public-fixtures \
  --real-raw /absolute/path/to/sample.NEF \
  --require-tag
```

`--with-public-fixtures` downloads and verifies the compact CC0 fixtures before setting `JNL_REQUIRE_PUBLIC_FIXTURE=1`. `--real-raw` fails if the exact file is unavailable and passes it to the existing `JNL_REAL_RAW_SAMPLE` diagnostic path. Private RAW files are never copied into the repository or release archive.

These gates demonstrate decoding and pipeline behavior for the tested files and OS image. They are not a colorimetric certification across camera models, RAW codecs, illuminants or operating-system releases.

## Packaging

`package-release.sh` always requires the pinned public fixtures and an exact
annotated `v<VERSION>` tag, runs the complete strict preflight, and rebuilds the
app before creating the zip. It pins the commit of `v<VERSION>` first and refuses
to run unless HEAD is that commit before and after the preflight; the extracted
app's `JNLSourceCommit` must name it and `JNLSourceDirty` must be absent.
`--real-raw PATH` can make the private camera-RAW
gate mandatory; the old `--with-public-fixtures` and `--require-tag` spellings
remain accepted but are redundant. Release-weakening `--metadata-only` and
`--allow-dirty` are rejected. After packaging, it extracts the archive again,
checks the strict signature and exact version/build metadata, and writes a
separate `.sha256` file. It then wraps the same signed app in the installer disk
image `Build/JiGuang-Negative-Lab-<version>-macOS.dmg`, with its own `.sha256`:

```bash
./scripts/package-release.sh
```

## Installer disk image

`scripts/make-dmg.sh <App.app> <output.dmg>` copies the finished app unchanged
into a compressed disk image together with an `Applications` link and
`安装说明.rtf` (installation, the first-launch “仍要打开” step, updates and
uninstalling, in Chinese and English, generated from
`packaging/dmg/install-guide.html` with the app's version, build and minimum
macOS). The window shows the app, an arrow and the Applications folder on a
background that tells people to drag it across. It then mounts the image
read-only and checks the app's build and strict signature, the link, the guide
and the layout. It needs no Finder and no network, so it runs anywhere
`package-release.sh` does.

The window layout lives in `packaging/dmg/`: `layout.json` (window size, icon
size and positions), `background.tiff` (1× and 2×) and `DS_Store`, the Finder
layout file copied into every image. Regenerate the last two only after
changing the app name, the background or `layout.json`:

```bash
./scripts/dmg-layout.sh "Build/JiGuang Negative Lab.app"
```

Only Finder can create the reference to the background picture, so this one
step mounts a scratch image and has Finder set the picture (the first run asks
for permission to control Finder). `scripts/dmg-ds-store.py` then writes
everything else from `layout.json`, so the window does not depend on the
recording Mac's Finder settings. Check the result by opening a new disk image
in Finder, in both Light and Dark Mode, before committing it.

Before signing, `build-app.sh` writes the full Git commit SHA into
`JNLSourceCommit` in the generated app's Info.plist. A local build also gets
`JNLSourceDirty = true` if Git reports staged, unstaged or untracked changes
at either end of the build, or if HEAD moves during it. These fields are for
release checks only. A Git-free test build using `APP_BUILD` has no commit SHA.

The resulting archive is still ad-hoc signed. A future public distribution process must separately add Apple Developer ID signing, hardened-runtime/entitlement review, notarization submission and stapling, with independent verification.

## Publishing an update

Installed copies (0.19.0 and later) update themselves from
`https://apps.jiguang.fun/updates/negative-lab/update.json`. After packaging,
keep the generated `.sha256` beside the zip and run the local checks first.

```bash
./scripts/publish-update.sh --check-only [release-notes.txt]
```

Local checks require a matching SHA-256 for that exact zip and exactly one
top-level `.app`, including hidden entries in the count. The archived app must
pass strict code signature verification across all architectures and nested
code. If the app in `Build/` has a Team ID, its team must also sign the archived
app with an Apple-issued certificate. The bundle ID must match
`CFBundleIdentifier` in `Support/Info.plist`. The version, string build number
and minimum system version must agree with the app in `Build/`. The manifest
takes `minimumSystemVersion` from the archived app's `LSMinimumSystemVersion`.

The local annotated `v<VERSION>` tag must resolve to the exact commit recorded
in the archived app's `JNLSourceCommit`. Its full-history commit count must
match the build as well, since two commits can have the same count. HEAD can
move after packaging. If the SHA is missing or different, or `JNLSourceDirty`
is present, repackage from a clean checkout of the tagged commit with the
updated build script.

The next local check compares the login keychain's Ed25519 public key with
`UpdateConfiguration.publicKey` and looks for that exact literal in the
archived app's main executable. The last one requires the disk image and its
matching `.sha256`, mounts the image read-only and confirms that its app has
the same code directory hash and Info.plist as the app in the zip. Check-only mode stops here without contacting
the server, signing an archive, uploading files or changing the website repository.
To publish the reviewed update, run the command without the flag.

```bash
./scripts/publish-update.sh [release-notes.txt]
```

This repeats all local checks and requires a higher build than the published
one. It then signs the zip, uploads it as
`JiGuang-Negative-Lab-<version>-<build>.zip` to
`root@apps.jiguang.fun:/var/www/updates/negative-lab/` and verifies the SHA-256 of
the staged disk image. After both uploads succeed, it renames the image to
`JiGuang-Negative-Lab.dmg` for the website, then renames the manifest to
`update.json`. It checks the served build, zip contents, installer SHA-256 and
Content-Length. Publishing there is independent of the
GitHub Release. How updates install, testing against another feed and backing
up the signing key are in [Automatic updates](auto-update.md).

## Publishing the Windows update

Installed Windows copies update themselves from
`https://apps.jiguang.fun/updates/negative-lab-windows/update.json`. The feed
serves the signed Inno installer that the tag workflow built and attached to the
Release, never a local build. Run the offline checks first:

```bash
./scripts/publish-windows-update.sh --check-only [release-notes.txt]
```

They download `JiGuang-Negative-Lab-<version>-Windows-x64-Setup.exe`, the
portable zip and both `.sha256` files from the Release `v<version>` (draft or
published), and require:

- an annotated `v<VERSION>` tag and a successful `JNL Windows` run for its commit;
- both files matching their checksums;
- the installer's version resource matching `VERSION`, and its build matching the
  tag commit's full-history count (the macOS build number for the same commit);
- the Windows key, the macOS key and the release Keychain key agreeing, and that
  key being compiled into the packaged `JiGuangNegativeLabWindows.exe`.

Check-only mode stops there without signing, contacting the update server or
uploading. Without the flag the script also requires a higher build than the one
published, signs the installer with the same Keychain Ed25519 key as the macOS
update (`packaging/windows/feed.mjs`), uploads it as
`JiGuang-Negative-Lab-<version>-<build>-Windows-x64.exe` to
`root@apps.jiguang.fun:/var/www/updates/negative-lab-windows/`, stages a copy for the
website and checks its SHA-256, renames that copy to `JiGuang-Negative-Lab-Setup.exe`
and `update.json` into place, and checks what the server serves. `--installer PATH` uses a local
installer with the same file name instead of the Release download, and
`UPDATE_SSH_TARGET`, `UPDATE_REMOTE_DIR` and `UPDATE_FEED_URL` point the script at
a test feed such as `/var/www/updates/negative-lab-windows-e2e/` (delete it after
the test).

## Strict tagged-release order

The Windows tag job only attaches its verified archive to an existing Release.
The GitHub default branch can lag behind the release branch. GitHub CLI also
documents that an annotated tag must be pushed before `gh release create`; if
the tag is absent, the CLI creates a different remote tag rather than pushing
the local annotated object. Use this order:

1. Commit all release changes, push the reviewed branch (not the tag), and wait
   for both the macOS and Windows branch workflows to pass on the exact commit.
2. Record the full commit SHA, create the annotated tag locally, and run the
   strict package command while the worktree is clean:

   ```bash
   version=$(tr -d '[:space:]' < VERSION)
   release_sha=$(git rev-parse HEAD)
   git tag -a "v$version" -m "JiGuang Negative Lab $version"
   ./scripts/package-release.sh
   ```

3. Push only the reviewed branch's annotated tag, verify the remote tag resolves
   to `release_sha`, then immediately create the draft Release with
   `--verify-tag`. The tag workflow is allowed to start at this point; its
   release-upload job retries while the draft propagates.

   ```bash
   git push origin "refs/tags/v$version"
   test "$(git rev-list -n 1 "v$version")" = "$release_sha"
   test "$(git ls-remote origin "refs/tags/v$version^{}" | cut -f1)" = "$release_sha"
   gh release create "v$version" \
     --draft \
     --verify-tag \
     --title "JiGuang Negative Lab $version" \
     --notes-file /absolute/path/to/reviewed-release-notes.md \
     "Build/JiGuang-Negative-Lab-$version-macOS.dmg" \
     "Build/JiGuang-Negative-Lab-$version-macOS.dmg.sha256" \
     "Build/JiGuang-Negative-Lab-$version-macOS.zip" \
     "Build/JiGuang-Negative-Lab-$version-macOS.zip.sha256"
   ```

4. Confirm the draft is queryable, still draft, points at the reviewed tag and
   already contains the macOS disk image, the macOS zip and their checksums:

   ```bash
   gh release view "v$version" --json isDraft,targetCommitish,assets
   ```

5. Wait for the macOS and Windows workflows triggered by `v$version`. Confirm
   both runs are green, the remote tag resolves to `release_sha`, and the draft
   now contains the macOS zip, the Windows portable zip
   (`JiGuang-Negative-Lab-<version>-Windows-x64.zip`) and the Windows installer
   (`JiGuang-Negative-Lab-<version>-Windows-x64-Setup.exe`), each with its
   `.sha256` companion. Recompute every hash before publishing. Do not publish merely
   because the branch workflows passed.
6. Publish only after those checks, then publish both update feeds from the
   same tag. Cache cleanup comes last, because `clean-dev-cache.sh --all` deletes
   `Build/`:

   ```bash
   gh release edit "v$version" --draft=false --latest
   ./scripts/publish-update.sh /absolute/path/to/update-notes.txt
   ./scripts/publish-windows-update.sh /absolute/path/to/update-notes.txt
   ./scripts/clean-dev-cache.sh --all
   ```

## Cache cleanup

The default cleanup retains the historical behavior and removes project build/runtime/fixture caches. Potentially useful SwiftPM metadata and local release products require explicit options:

```bash
./scripts/clean-dev-cache.sh --swiftpm
./scripts/clean-dev-cache.sh --build-products --keep-fixtures
./scripts/clean-dev-cache.sh --all
```

`--build-products` deletes only the repository's exact `Build/` directory, including local `.app` and zip artifacts. None of these modes deletes the JNL library database or source negative files.
