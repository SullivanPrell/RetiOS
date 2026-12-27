# Contributing to RetiOS

RetiOS is the reference app for the ReticulumSwift stack. Most protocol logic
lives in the packages ([ReticulumSwift](https://github.com/SullivanPrell/ReticulumSwift),
[LXMFSwift](https://github.com/SullivanPrell/LXMFSwift),
[LXSTSwift](https://github.com/SullivanPrell/LXSTSwift),
[NomadNetSwift](https://github.com/SullivanPrell/NomadNetSwift)); RetiOS is the
SwiftUI experience on top. Protocol bugs usually belong in a package repo.

## Setup

```sh
brew install xcodegen
git clone https://github.com/SullivanPrell/RetiOS.git
cd RetiOS
echo YOURTEAMID > .xcode-team      # optional; simulator-only builds need no team
make generate && open RetiOS.xcodeproj
```

`RetiOS.xcodeproj` is generated and gitignored, so never commit it. Edit
`project.yml` (sources, Info.plist keys, settings) and run `make generate`.

**Always `make generate`, never a bare `xcodegen generate`.** The bare command
writes a literal `${DEVELOPMENT_TEAM}` into the project: XcodeGen substitutes
an environment variable only when it's set, and `.xcode-team` is
read by `scripts/generate.sh`, not by XcodeGen. It also skips installing the
pinned dependency lockfile (see below). Your team ID belongs in the gitignored
`.xcode-team`, not in `project.yml`, which is public.

## Reproducible builds and the package lockfile

Dependency versions are pinned in a committed lockfile, `Package.resolved`
(at the repo root, since the generated `RetiOS.xcodeproj` is gitignored). CI and
every dev machine build the exact same ReticulumSwift-stack versions. `make generate` installs the lockfile into the
generated project, and CI and `make ci` run the same `scripts/ci.sh`, which
enforces it (`-onlyUsePackageVersionsFromResolvedFile`), so a green `make ci`
means a green CI:

```sh
make ci        # reproducible build against the pinned lockfile (iOS Simulator and macOS) — run before pushing
```

To move to newer package versions:

```sh
make update    # resolve the stack to the latest in-range versions, verify the build, rewrite Package.resolved
```

`make update` prints exactly which versions changed; review the diff and commit
`Package.resolved`. Nothing else changes what RetiOS builds against, so a
dependency bump is always a reviewable commit. (Resolution is isolated to a
gitignored `.spm/` cache; binary xcframeworks are reused between runs, so updates
are fast unless a package changed.)

## Working on a package and the app together

Switch `project.yml` to local package paths, or add local packages in Xcode. See
[docs/BUILDING.md](docs/BUILDING.md#developing-the-whole-stack-locally).

## Conventions

- SwiftUI + `@Observable` controllers; keep protocol work in the packages.
- Don't assume iOS. The app builds natively for Mac, not just `Designed for iPad`, and
  has real `#if os(macOS)` branches (daemon probe, AppKit clipboard, etc.).
- A new dependency needs its license text in `RetiOS/Resources/Licenses`, named after the package,
  and an entry in `NOTICE`. Settings ▸ Licenses lists the folder.
- Add Info.plist keys and build settings in `project.yml`, not the generated project.
- Run the [manual test checklist](docs/TESTING.md) for UI-affecting changes, and
  `xcodebuild test` for the unit tests.
- Tests are XCTest, not swift-testing.
- Style: [Google Swift Style Guide](https://google.github.io/swift/).
- Protocol behavior belongs in the packages, which translate the Python reference
  implementations. Don't reimplement it in the app.
- If a tool generated part of a change, say so in the pull request and add a
  `Co-Authored-By` trailer. The pull request's author answers for all of it.

## Style checks

```sh
make fmt      # swift format, license headers
make check    # what CI runs: format, license headers, Vale prose lint
```

Vale lints Swift comments as prose, and finds them by scanning for `//`. A `//` inside
a string literal therefore lints code, and acting on that finding would edit it. After
a comment-only change, confirm the code is unchanged:

```sh
git status --porcelain | awk '{print $NF}' | grep '\.swift$' \
    | xargs python3 .vale/tools/verify_code_unchanged.py
```

## Submitting changes

Branch from `main`, keep commits focused, and describe user-visible behavior.
Contributions are licensed under the [Reticulum License](LICENSE).
