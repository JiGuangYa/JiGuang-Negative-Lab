# JNL release and macOS CI

JNL 0.17.0 uses separate gates for portable logic, SDK compatibility and macOS 27 runtime behavior. This is necessary because GitHub's stable `macos-26` image can run the shared Foundation-only core, while the current `xcode-27` public-preview image supplies the macOS 27 SDK on a macOS 26 host. The latter can compile JNL but cannot execute an app whose minimum system is macOS 27. A Linux gate runs the same shared core on swift-corelibs-foundation, within the account's free allowance.

> **Only the free gates are on (since 2026-10-18).** This repository is
> private, so every GitHub-hosted run draws on the account's included Actions
> minutes (GitHub Pro: 3,000 per month, with macOS minutes counting ×10 and
> Windows ×2). With the $0 spending limit nothing is charged; GitHub instead
> stops starting hosted jobs for the rest of the month. The macOS and Windows
> workflows are disabled on GitHub and their files kept. Re-enabling them
> (`gh workflow enable jnl-macos.yml` / `gh workflow enable jnlcore-windows.yml`)
> is free only if the repository becomes public.
>
> What still runs:
>
> - **JNLCore Linux** (`jnlcore-linux.yml`): GitHub-hosted, Linux minutes
>   count ×1 and a run takes a few minutes.
> - **JNL macOS 27 self-hosted** (`jnl-macos27-self-hosted.yml`): runs on
>   the owner's own Mac and uses no minutes. It only runs once
>   [a runner is registered](#free-self-hosted-macos-27-runner).
> - `./scripts/release-preflight.sh --with-public-fixtures` on a macOS 27 Mac:
>   the release gate.
>
> The included minutes are shared by every runner type. When a month's
> allowance is used up, the Linux job is not started either: it fails at once
> with "The job was not started because recent account payments have failed
> or your spending limit needs to be increased". That is a quota message, not
> a test result. The allowance renews at the start of the next billing month
> (see Settings → Billing & plans). October 2026's allowance ran out by
> 2026-10-16, mostly on macOS runs, so the first Linux run on 2026-10-19 was
> refused this way.
>
> The tagged-release steps below that wait for the macOS and Windows runs or
> the Windows archive cannot complete. Publish a macOS-only release instead.

## CI layers

| Gate | Environment | Required behavior |
| --- | --- | --- |
| Shared core (Linux, **on**) | GitHub-hosted `ubuntu-latest`, official `swift:6.3.2-noble` image pinned by digest | `scripts/test-core-linux.sh`: runs `JNLCoreTests`, `jnl-core-cli self-test` and a PPM `analyze`/`develop` smoke test on swift-corelibs-foundation. On Linux, `Package.swift` contains only `JNLCore`, `JNLCoreCLI` and `JNLCoreTests`. |
| Shared core (macOS, off) | GitHub-hosted `macos-26`, Swift 6.3.2 | Runs `JNLCoreTests` and `jnl-core-cli self-test` with an explicit macOS 15 deployment triple. No AppKit target is executed. |
| App SDK build (off) | GitHub-hosted `xcode-27` | Confirms a macOS 27 SDK, builds the release app, validates Info.plist and strict ad-hoc signature, then uploads a short-lived CI artifact. |
| Full runtime (self-hosted, free) | Optional self-hosted macOS 27 Apple-silicon runner | `jnl-macos27-self-hosted.yml` runs the complete diagnostic suite with pinned public fixtures and builds the app. Enable with repository variable `JNL_ENABLE_MACOS27_SELF_HOSTED=true`; required labels are `self-hosted`, `macOS`, `ARM64`, `jnl-macos27`. |
| Windows (off) | GitHub-hosted Windows Server 2022, Swift 6.3.2 | Keeps the existing shared-core/WIC/native-preview build independent from macOS CI. |

The uploaded macOS artifact is ad-hoc signed for CI verification. It is not a Developer ID distribution, is not notarized and should not be described as such.

The optional self-hosted macOS 27 gate has no `pull_request` trigger, so
pull-request code never runs on a persistent machine. The
Windows test/build job is read-only; a separate tag-only job receives
`contents: write` solely to attach its verified artifact to an already-created
draft release.

## Free Linux gate

`jnlcore-linux.yml` runs for pull requests, pushes to `main` and manual
dispatch (`gh workflow run jnlcore-linux.yml --ref <branch>`). It only starts
when one of `Package.swift`, `Sources/JNLCore/**`, `Sources/JNLCoreCLI/**`,
`Tests/JNLCoreTests/**`, `scripts/test-core-linux.sh` or the workflow itself
changes. Pushes that only touch docs, the app or other scripts don't start
it, and a newer run on the same pull request or branch cancels the older one.
A branch push without a pull request is not tested automatically; this avoids
running each pull-request commit twice.

The job runs in the official Swift image, so the runner's own Ubuntu release
(`ubuntu-latest` moves to Ubuntu 26 from October 2026) does not change the
toolchain. The same check can be reproduced on any Docker host:

```bash
docker run --rm -v "$PWD:/jnl:ro" -w /jnl swift:6.3.2-noble ./scripts/test-core-linux.sh
```

It uploads no artifacts or caches, so it adds no Actions storage. When the
pinned image is updated, take the new digest from Docker Hub
(`swift:<version>-noble`) and keep the toolchain in step with the macOS and
Windows workflows.

## Free self-hosted macOS 27 runner

Jobs on self-hosted runners use no Actions minutes. (GitHub announced a
$0.002/minute platform charge for self-hosted runners in private repositories
from March 2026, then postponed it. Check the Actions billing page before
relying on this.) Registering the owner's Mac turns the full runtime gate on:

1. In the repository, open **Settings → Actions → Runners → New self-hosted
   runner**, choose **macOS / ARM64**, and run the download commands it shows
   (they include the runner version and its SHA-256 check) in a directory
   outside the checkout, e.g. `~/actions-runner`.
2. Configure it with the extra label. `self-hosted`, `macOS` and `ARM64` are
   added automatically:

   ```bash
   cd ~/actions-runner
   ./config.sh \
     --url https://github.com/JiGuangYa/JiGuang-Negative-Lab \
     --token <token shown on that page> \
     --name "$(scutil --get LocalHostName)" \
     --labels jnl-macos27 \
     --unattended
   ```

3. Run it in the foreground with `./run.sh`, or install it as a per-user
   launch agent that starts at login: `./svc.sh install && ./svc.sh start`.
   The Mac needs macOS 27, Swift/Xcode as for local development, and network
   access for the pinned public fixtures.
4. Turn the gate on: `gh variable set JNL_ENABLE_MACOS27_SELF_HOSTED --body true`.

From then on, each push that touches the app, core, scripts, docs or release
metadata runs `release-preflight.sh --with-public-fixtures` on that Mac,
in the runner's own `_work` checkout; `gh workflow run
jnl-macos27-self-hosted.yml --ref <branch>` starts it by hand. If the Mac is asleep or offline, the job
waits in the queue and fails after 24 hours; it is not moved to a hosted
runner. To stop: `gh variable delete JNL_ENABLE_MACOS27_SELF_HOSTED`, then
`./svc.sh stop && ./svc.sh uninstall` and
`./config.sh remove --token <removal token from the Runners page>`.

Use this runner only for this private repository. A self-hosted runner runs
whatever a pushed workflow tells it to with the owner's user account.

## Local release preflight

The default command is intentionally strict:

```bash
./scripts/release-preflight.sh
```

It verifies:

1. `VERSION`, `CFBundleShortVersionString`, numeric `CFBundleVersion` and the macOS 27 minimum system metadata agree.
2. The Git worktree is clean. `--allow-dirty` is an explicit diagnostic-only override.
3. On GitHub tag builds, or when `--require-tag` is supplied, HEAD carries exactly `v<VERSION>`.
4. Shared unit tests, CLI self-test, macOS integration diagnostics, release app build, output Info.plist and strict ad-hoc signature all complete.
5. A clean preflight does not modify tracked or untracked Git state. Ignored scratch/build outputs are allowed.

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
app before creating the zip. `--real-raw PATH` can make the private camera-RAW
gate mandatory; the old `--with-public-fixtures` and `--require-tag` spellings
remain accepted but are redundant. Release-weakening `--metadata-only` and
`--allow-dirty` are rejected. After packaging, it extracts the archive again,
checks the strict signature and exact version/build metadata, and writes a
separate `.sha256` file:

```bash
./scripts/package-release.sh
```

The resulting archive is still ad-hoc signed. A future public distribution process must separately add Apple Developer ID signing, hardened-runtime/entitlement review, notarization submission and stapling, with independent verification.

## Strict tagged-release order

The Windows tag job only attaches its verified archive to an existing Release.
The GitHub default branch can lag behind the release branch. GitHub CLI also
documents that an annotated tag must be pushed before `gh release create`; if
the tag is absent, the CLI creates a different remote tag rather than pushing
the local annotated object. Use this order:

1. Commit all release changes, push the reviewed branch (not the tag), and wait
   for the branch workflows to pass on the exact commit: JNLCore Linux on its
   pull request, the self-hosted macOS 27 gate if a runner is registered, and
   the macOS and Windows workflows while they are enabled.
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
     "Build/JiGuang-Negative-Lab-$version-macOS.zip" \
     "Build/JiGuang-Negative-Lab-$version-macOS.zip.sha256"
   ```

4. Confirm the draft is queryable, still draft, points at the reviewed tag and
   already contains the macOS zip and its checksum:

   ```bash
   gh release view "v$version" --json isDraft,targetCommitish,assets
   ```

5. Wait for the macOS and Windows workflows triggered by `v$version`. Confirm
   both runs are green, the remote tag resolves to `release_sha`, and the draft
   now contains both the macOS and Windows zip files plus both `.sha256`
   companions. Recompute both hashes before publishing. Do not publish merely
   because the branch workflows passed.
6. Publish only after those checks. Cache cleanup comes after all assets have
   been verified, because `clean-dev-cache.sh --all` deletes `Build/`:

   ```bash
   gh release edit "v$version" --draft=false --latest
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
