# RetiOS

> **Reticulum is the work of [Mark Qvist](https://github.com/markqvist).**
> RetiOS is a community app built on Swift translations of his Python
> implementations. It isn't an official Reticulum project. For Reticulum
> itself, including the protocol and the reference implementation, see
> [github.com/markqvist/Reticulum](https://github.com/markqvist/Reticulum). See
> [Provenance](#provenance).

> **Credits.** RetiOS's app structure and UX were inspired by
> [Meshtastic-Apple](https://github.com/meshtastic/Meshtastic-Apple), the
> [Meshtastic](https://meshtastic.org) project's iOS/macOS app. Many feature
> ideas came from
> [Reticulum MeshChat](https://github.com/liamcottle/reticulum-meshchat) by
> [Liam Cottle](https://github.com/liamcottle) and
> [MeshChatX](https://github.com/Quad4-Software/MeshChatX) by
> [Quad4-Software](https://github.com/Quad4-Software). The Micron page editor on
> iPhone and iPad uses [Runestone](https://github.com/simonbs/Runestone),
> an MIT-licensed code editor for UIKit by
> [Simon Støvring](https://github.com/simonbs). Thank you to all of their
> authors and contributors.

A native [Reticulum](https://reticulum.network) client for iPhone, iPad, and
Mac, in the spirit of Meshtastic. It does messaging, voice calls, NomadNet
pages, and direct device-to-device mesh, all over an encrypted, serverless
network.

[![CI](https://github.com/SullivanPrell/RetiOS/actions/workflows/ci.yml/badge.svg)](https://github.com/SullivanPrell/RetiOS/actions/workflows/ci.yml)
[![Platforms](https://img.shields.io/badge/platforms-iOS%2018%2B%20%7C%20iPadOS%2018%2B%20%7C%20macOS%2015%2B-blue)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6.0-orange)](https://swift.org)
[![License](https://img.shields.io/badge/license-Reticulum-lightgrey)](LICENSE)

RetiOS lets an Apple device join a Reticulum mesh directly: through a paired
RNode LoRa radio, over BLE between phones, or over TCP or I2P to the wider
network. You own your identity and can move it between devices. The protocol
encrypts all traffic end to end.

RetiOS is the reference app of the ReticulumSwift stack and uses all four
packages:
[ReticulumSwift](https://github.com/SullivanPrell/ReticulumSwift) ·
[LXMFSwift](https://github.com/SullivanPrell/LXMFSwift) ·
[LXSTSwift](https://github.com/SullivanPrell/LXSTSwift) ·
[NomadNetSwift](https://github.com/SullivanPrell/NomadNetSwift).

RetiOS is **experimental**. It hasn't had an independent security review, and
the packages it builds on are experimental too.

## Features

| Section | What it does |
|---------|--------------|
| Messages | LXMF conversations with opportunistic, direct, and propagated delivery. Searchable peer list, contacts, and add-to-contacts from inside a thread. |
| Calls | LXST encrypted voice calls over Reticulum links, with a searchable peer list. |
| NomadNet | Browse Micron pages, star nodes as favorites, and (iPhone/iPad) author the Micron pages your own node serves. |
| RRC | Join RRC chat hubs by hash or from the hubs the mesh announces, and chat in their rooms. |
| Identity | Your identity, LXMF and LXST addresses with QR codes, when each last announced, Announce Now, and the announce interval (5 minutes to 6 months). |
| Interfaces | Add, configure, and monitor interfaces: TCP, I2P, RNode, Yggdrasil, BLE mesh. |
| Tools | Path table with per-path detail, and path lookup (rnpath). |
| Remote Shell | An rnsh client with a full-screen terminal, in Settings (iPhone and iPad). |
| Settings | Propagation-node sync, network settings, and live logs. |

The layout adapts to the device. iPhone shows five tabs (Messages, Calls,
NomadNet, RRC, Settings), opens Identity from the person button at the top of
each tab, and reaches Interfaces and Tools from Settings. iPad and Mac put every
section in a sidebar. On the Mac, Settings lives in the standard
**⌘,** window instead of the sidebar.

RetiOS also has BLE mesh (meshing with nearby RetiOS, Columba and
[ble-reticulum](https://github.com/torlando-tech/ble-reticulum) nodes, with no RNode hardware), RNode
pairing over Bluetooth, a full Yggdrasil node (see [YGGDRASIL.md](YGGDRASIL.md)),
and, on macOS, a daemon-client mode that attaches to a local `rnsd` when one is
running.

### Micron page authoring (iPhone and iPad only)

The NomadNet tab's **Pages** section manages the `.mu` documents a NomadNet
node serves. It creates, renames, duplicates, deletes, imports, and exports
pages stored in Python NomadNet's own `storage/pages` layout, in a folder you
can move anywhere. You pick the folder in Files or Finder, and a
security-scoped bookmark keeps it across launches. The editor pairs a
syntax-highlighted Micron source view with a live preview through the app's own
renderer at Fit, 80, or 132 columns. It also has a linter and sheets that build
links and fields.

The editor uses [Runestone](https://github.com/simonbs/Runestone), which is
UIKit-only, so the Mac app doesn't ship the Pages section.

## Requirements

- Xcode 26+ on macOS to build. The project builds against the iOS 26 SDK.
- iOS 18+ / iPadOS 18+ / macOS 15+ to run.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), which generates the Xcode
  project from `project.yml` (`brew install xcodegen`).
- An Apple Developer account to run on a physical device.
- Read access to [LXSTSwift](https://github.com/SullivanPrell/LXSTSwift), which
  stays private while its license is unresolved: git credentials for the clone,
  and a `~/.netrc` entry for `api.github.com` for its codec binaries.

## Build

```sh
brew install xcodegen
git clone https://github.com/SullivanPrell/RetiOS.git
cd RetiOS
echo YOURTEAMID > .xcode-team   # optional; needed for device and Mac builds
make generate                   # writes RetiOS.xcodeproj (gitignored) + the pinned lockfile
open RetiOS.xcodeproj
```

Use `make generate` instead of a bare `xcodegen generate`. It also installs the
committed `Package.resolved` into the generated project, so you build the same
package versions as CI, and it substitutes your Team ID from the gitignored
`.xcode-team` file. `xcodegen generate` rewrites the project wholesale, so
running it alone resets signing each time.

RetiOS builds with no sibling checkouts. It fetches the four ReticulumSwift
stack packages and [Runestone](https://github.com/simonbs/Runestone) (iOS only)
from their published releases.

More documentation:

- [docs/BUILDING.md](docs/BUILDING.md): build, project generation,
  dependencies, signing, and the local-development override for working on the
  whole stack at once
- [docs/SETUP.md](docs/SETUP.md): Apple Developer setup, certificates,
  TestFlight, App Store
- [docs/TESTING.md](docs/TESTING.md): simulators, devices, the Apple-suite test
  matrix
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): controllers, tabs, and stack
  bring-up
- [CONTRIBUTING.md](CONTRIBUTING.md): development workflow and conventions

## Contact

Report bugs and request features in
[GitHub issues](https://github.com/SullivanPrell/RetiOS/issues).

## Provenance

The four packages RetiOS builds on are translations of Mark Qvist's Python
implementations, not clean-room implementations. Each package's README
describes its provenance. The app code in this repository is written for
RetiOS, and its authors wrote most of it with machine assistance (Claude Code).
Commits made that way carry a `Co-Authored-By: Claude` trailer.

## License

RetiOS is released under the Reticulum License, which forbids using the
software in systems that can purposefully harm human beings or to create
AI/ML/LLM training datasets. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
RetiOS builds on Swift ports of Mark Qvist's Reticulum, LXMF, LXST, and
NomadNet.

The licensing of a built app is unresolved. RetiOS links NomadNetSwift, which
uses the GNU General Public License, version 3 (GPL-3.0) because upstream
NomadNet does, and LXSTSwift, whose upstream LXST is CC BY-NC-ND 4.0 and
doesn't permit sharing adapted material. The terms that govern a distributed
RetiOS binary depend on how those two are settled.

iOS and iPadOS builds link [Runestone](https://github.com/simonbs/Runestone)
(MIT, © 2021 Simon Støvring) and its dependency
[tree-sitter](https://github.com/tree-sitter/tree-sitter) (MIT, © 2018-2023 Max
Brunsfeld) for the Micron page editor. macOS builds link neither.
[NOTICE](NOTICE) has the attribution, and [Package.resolved](Package.resolved)
has the pinned versions.

RetiOS's structure and UX were inspired by the GPL-3.0-licensed
[Meshtastic-Apple](https://github.com/meshtastic/Meshtastic-Apple) app, whose
source was available to the authors during development. A line-by-line
comparison of the two source trees on September 22, 2026 found no shared code
beyond Apple framework delegate signatures and common SwiftUI idioms. See
[NOTICE](NOTICE) for full attribution.
