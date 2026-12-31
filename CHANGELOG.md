# Changelog

All notable changes to RetiOS are documented here. Versions match the git tags
and `MARKETING_VERSION` in `project.yml`.

## [Unreleased]

### Added

- **Settings ▸ Licenses** shows the app's notice and the license of every component in it. On the
  Mac it has its own window, opened from Settings ▸ General. The notice now covers Yggdrasil,
  SwiftTerm and ble-reticulum, which it left out.
- **An RPC key setting on the Mac.** Settings ▸ General ▸ Local Daemon fills in the key of the `rnsd`
  on your Mac when you choose its folder, or takes one that you type. Without it the daemon refuses
  the app's calls and logs `RPC auth failed`. The key is kept in the Keychain. An iPhone or iPad
  needs no setting: the app reads its background node's key itself.
- **Slash commands in RRC rooms**, as in NomadNet: `/join`, `/part`, `/me`, `/nick`, `/who`,
  `/list`, `/topic`, `/clear`, `/ping`, and the moderation commands. `/help` lists them all. The
  app used to send most of them to the room as text.
- An RRC hub's page shows its message of the day, and its connection sheet the server's name and
  version.

### Changed

- **The Mac app follows Mac conventions.** Messages and RRC show the list beside the open
  conversation or room, and each hub lists its joined rooms. Settings has toolbar panes and reopens
  on the last one. RNS Logs has its own window, opened from Settings ▸ General. iPhone and iPad keep
  their layouts.
- An RRC room replaces the status `Identified, sending HELLO` with `Waiting for the hub to answer…`
  and `WELCOME timeout` with `The hub didn't answer`.
- **BLE mesh speaks [ble-reticulum](https://github.com/torlando-tech/ble-reticulum) protocol v2.2**,
  which Columba and Linux nodes use. RetiOS 0.18.0 and earlier use another Bluetooth service, so
  they can't mesh with this version: update every device. Each session sends a random 16-byte ID,
  never the node's Reticulum identity. Android and Linux nodes can't find an iPhone while RetiOS is
  in the background, because iOS then hides the service from other systems.
- A device linked in both directions counts as one BLE mesh peer, where it used to count as two.
- ReticulumSwift 2.1.1, from 1.42.1, LXMFSwift 2.1.0, LXSTSwift 2.0.1 and NomadNetSwift 3.1.0. An
  interface with a network name or passphrase signs every packet each way, which took about 41 ms of
  CPU for each and now takes 0.02 ms (iOS Simulator on an M1 Pro). Stamp searches take about a ninth
  of the CPU. Curve25519 now runs on libsodium, which the app includes.
- A conversation or RRC room opens with its newest 100 messages. **Show Earlier Messages** at the
  top loads 100 more. An open one read its whole history again on each save, about once a second
  while announces arrive. With 5,000 messages, that took about 235 ms on the main thread in a
  conversation and 194 ms in a room. It now takes about 20 ms and 9 ms.

### Fixed

- **An RRC hub's notices and errors never showed.** They now appear in the strip above the chat,
  and an action names who did it.
- A message sent to an RRC room before the hub answered showed as sent, but the hub dropped it.
  The app now says that the hub isn't connected.
- Leaving an RRC room kept its messages in memory and its unread mark.
- A partial in a NomadNet page now starts with the page's own text and background colors.
- Back, forward and reload on a NomadNet page dropped the form fields it was requested with.
- **Callers heard the noise in the room rise between words.** The microphone's automatic gain raised
  silence as well as speech.
- Canceling a message didn't stop a transfer that had already started.
- **As a transport node with one interface, the app didn't relay between two devices on it** that
  could each hear only this one.
- iOS could end the app in the background before it saved its paths and known destinations. They're
  now saved when the app leaves the foreground.
- On the Mac with a shared `rnsd`, Tools ▸ Paths showed only the app's own paths. It now shows the
  daemon's.
- With a shared instance, opening a page or resending a message could freeze the interface while
  the app waited for the daemon.
- As a transport node, the app sent each interface's waiting announces one every 5 seconds. They now
  leave as soon as the announce limit allows.
- As a transport node, the app forwarded other nodes' path requests past the announce limit. They now
  count against it, so a relay on a slow link forwards fewer of them.
- On iPhone and iPad, the app's announce-filter calls never reached the background node. The app
  now uses the node's socket and key, with nothing to set.
- On the Mac, the back button in Settings floated in the middle of the window, and the sidebar's
  status row was a square sheet of glass that cut off the sidebar's rounded corners.
- **An RRC hub on a slow link could fail as unanswered too early.** The app waited 3 s after each
  HELLO. It now waits six times the link's round-trip time, and at least 3 s.
- **Two devices that reached each other only through this one over BLE mesh couldn't open a link**,
  because Transport never relays a link request back out of the interface it arrived on. Each BLE
  peer now has its own interface.
- **Each message sent, received or read made the Messages list read every stored message again.**
  It now reads only the conversation that changed. With 20,000 stored messages, a refresh took
  650 ms of CPU and peaked at 114 MB before, and takes 3 ms and 14 MB after. Launch and deleting a
  message still read them all.
- Tools ▸ Paths formatted every hash on the main thread with `String(format:)` every 3 s, about
  73 ms for 5,000 paths. It now uses ReticulumSwift's `Data.hexString`.

## [0.18.0] - attachments, identity backup and served pages

### Added

- **Photos and files in messages.** The paperclip in a conversation's compose bar attaches a
  photo or a file. Photos go as JPEG, scaled to 1280 px on the long side, in `FIELD_IMAGE`; files
  go in `FIELD_FILE_ATTACHMENTS`, with names packed as `str` as Python peers write them. The bar
  won't send more than a recipient's default 1000 KB limit (`LXMRouter.py:73`, `:2319`). Sent
  bubbles show what they carried, and a resend keeps the attachments. Messages sent through the
  background node carry them too.
- **Identity backup.** Identity ▸ Backup exports the identity as Python's identity file, the
  private key bytes `Identity.to_file` writes (`Identity.py:1016-1028`), and imports one. An
  imported identity takes over at the next launch, and the old identity's ratchets are dropped.
- **Serve your pages (iPhone and iPad).** Pages ▸ Serve These Pages hosts the Pages folder as a
  NomadNet node while RetiOS is open: each page at `/page/<path>`, NomadNet's placeholder when
  there's no `index.mu`, and a `.allowed` list honored (`Node.py:65-158`, `:288-316`). The
  node announces its name 6 s after starting, then on the announce interval. Executable pages,
  `/file/` and `/media` aren't served.
- **RRC rooms that stay connected.** The connection button in a hub or room lists the hub's joined
  rooms, each with a switch. On iPhone and iPad, the background node stays in the rooms you turn on
  while RetiOS is closed, and the app picks up what was said when it opens. The node then stays
  connected while the phone sleeps, which uses more battery. On every device, RetiOS keeps trying
  to reach the hub of a room you turn on. It used to stop after a failed connection.
- **Full-screen browser (iPhone).** The button at the end of the address bar hides the title,
  sections, address and tab bar, and leaves Back and Exit Full Screen over the page.

### Changed

- On iPhone, Forward, Identify and Favorite moved from the browser's address bar into its menu,
  so the address has room.
- Remote Shell has its own row in Settings ▸ Connectivity instead of a segment in RNS Tools, and
  the terminal's Disconnect button is a smaller red outline.
- An `rrc@` link opens the room it names in the RRC tab, or the hub's rooms when it names none.
  It used to stop at the hub list.
- The Discovered hub list keeps the 100 newest hubs across launches. It used to start empty.

### Fixed

- A NomadNet page on another node loads the first time. Closing the previous node's link marked the
  new page as out of date, so it arrived and was dropped, and loading never ended until you
  submitted the address again.
- The background node uses less memory while RetiOS is suspended (ReticulumSwift 1.42.1). Traffic
  waiting for the app could take it past the 50 MB or so that iOS allows. It also remembers fewer
  packets and path requests.
- A page whose link doesn't open, or that gets no answer over a link left open from before, is
  tried once more over a new path and link. A form that may have been sent isn't sent again. While
  the browser waits for a path, it asks again every 7 s.
- A conversation or RRC room opens with its newest message above the text field. It used to open
  short of the end, with the newest messages behind the text field and the tab bar.
- The tab bar hides while a conversation or RRC room is open, and while the keyboard is up.
- When the keyboard opens over a conversation that's scrolled up, the messages move up with the text
  field. They used to stay behind the keyboard, or jump to the newest.
- Messages no longer show in the strip below an iPhone conversation's text field.
- Boxes and quotes wider than the screen on a NomadNet page are redrawn to fit it, with their text
  wrapped inside the borders. The borders used to wrap onto extra lines. Tables and drawings that
  can't narrow without losing text or their shape scroll sideways.
- Wrapped lines of an indented paragraph on a NomadNet page keep its indent.
- **New Message** and the NomadNet **Peers** list no longer freeze the app when it knows thousands of
  peers. Each announce made them read every peer again. The **Peers** list shows the 500 newest
  nodes, and its search finds the rest.
- The Pages menu (New Page, Import, Choose Pages Folder and Serve These Pages) appears on iPhone
  and iPad, beside the NomadNet title. It sat in a navigation bar the tab hides, so once a page
  existed there was no way to add another.
- Micron form fields inside a table or a loaded partial are submitted, as NomadNet walks every
  widget on the page (`Browser.py:403-445`). They used to be drawn and not sent.
- A message whose save failed is retried on a timer, from 0.4 s doubling to 60 s. It used to wait
  for the next received message.

## [0.17.0] - path detail, path lookup and a remote shell

### Added

- **Path detail.** Click a row in Tools ▸ Paths to see its hops, next hop, interface, when it was
  last heard, used and expires, and the stamp value and link cost its announce carried.
- **Path lookup.** Tools ▸ Lookup replaces Ping and runs rnpath's lookup: it requests the path,
  names the interfaces the request went out on, shows the wait against rnpath's timeout, then
  shows the path's detail or says no answer came.
- **Remote shell (rnsh), iPhone and iPad.** Tools ▸ Shell connects to a server running
  `rnsh -l` and opens a full-screen terminal (SwiftTerm) with a Disconnect bar above it. The Mac
  app has no Shell tab. The app's identity hash sits beside the destination
  field with a copy button, since the server has to allow it with `rnsh -l -a`. Needs
  ReticulumSwift 1.42.0 (`RNSHClient`).

### Changed

- On the Mac, an RRC hub's connection state is the window subtitle instead of a label in the
  toolbar.
- Hubs joined by hash show a short hash until they send their name, then take that name. They
  used to show the full hash in angle brackets and never pick up the name.
- Mac lists no longer stripe their rows, so a short list no longer fills the window with bands.

### Removed

- Tools ▸ Announces (the Peers tabs list announces with names) and Tools ▸ Visualizer.

## [0.16.0] - contact pages, and a background node that sleeps with the phone

### Added

- **Contact pages.** Tap a contact in Messages ▸ Contacts to see its identity hash and each
  address it has announced, and to set an alias. The page's Message row opens the thread.

### Changed

- **The background node disconnects while your phone sleeps**, to save battery. It reconnects,
  announces your address and syncs from your propagation node when the phone wakes. Messages can
  arrive late, and calls made while it sleeps are missed without a banner.

### Fixed

- **Messages waited until you sent one** after the phone slept, often in Low Power Mode, even
  with the app open. Opening the app now reconnects the background node and announces your
  address.

## [0.15.1] - less battery in the background

### Changed

- The background node no longer runs AutoInterface. iOS blocks its multicast on a signed build,
  so it found no one and only used power.
- The app doesn't ask iOS for background refreshes while the background node runs. The node
  already syncs and posts banners.
- The app builds on ReticulumSwift 1.41.1.

### Fixed

- **The path count started at zero** each time the app opened, however long the background node
  had run. Settings, Paths, Ping and the network map now show the node's paths.
- The network map showed no destinations on TCP and Backbone interfaces.
- **The app could run two CPU cores without stopping** after iOS suspended and resumed it without
  the background node. ReticulumSwift 1.41.1 stops this.
- The background node queued data for the suspended app without a limit. It now holds 4 MiB.

## [0.15.0] - Reticulum keeps running while RetiOS is closed

### Added

- **A background node.** Settings ▸ Background Node runs Reticulum in the app's network
  extension, so your interfaces stay connected and peers keep a path to you after iOS suspends
  or closes the app. The app attaches to it as a local client when it opens. iOS runs one VPN at
  a time, so the node shares that slot with the Yggdrasil node. iOS restarts it after a reboot,
  a crash or a network change.
- **Messages arrive while RetiOS is closed.** With the background node on, it receives LXMF
  messages, posts the banner, announces your address and syncs from your propagation node
  hourly. The app picks up what arrived when it opens.
- **A missed-call banner** when someone calls while the app is closed. It doesn't name the
  caller.
- **Resend with Fresh Path.** Long-press a sent message that wasn't confirmed delivered. The
  app drops the peer's path, asks for a new one, and sends the message again.
- **Saved interfaces can be edited**, type included, from their row or their page. One Add
  Interface sheet adds every kind, and an interface's page lists its stats as labelled rows.

### Changed

- Settings is grouped by task: This Node, Connectivity, Messaging, Advanced, Debug and About.
- The VPN entry in iOS Settings names what the tunnel runs.
- The app builds on ReticulumSwift 1.41.0.

### Fixed

- **Tapping a notification banner froze the app, then closed it.** The app now imports
  messages off the main thread and calls the notification handlers on the main thread.
- **The app's connection to the background node didn't come back** after the node restarted,
  for example when Wi-Fi dropped. It now redials, then announces your addresses to the node
  again (ReticulumSwift 1.41.0).

## [0.14.0] - RRC gets its own tab, and Identity shows every address

### Added

- **An RRC tab** on iPhone, and an RRC section in the iPad and Mac sidebar. Its + button joins a
  hub by hash at any time. Before, the only way to join was the button shown when you had no hubs
  at all. A **Discovered** list shows the hubs the mesh has announced, searchable by name or hash,
  each with a Join button, like the Peers lists in Messages and Calls.
- **An Identity screen** lists your identity hash and your LXMF and LXST addresses. Each has Copy
  and a QR code. The announced addresses show when they last went out, an Announce Now button and
  their announce switch. On iPhone it opens from the person button at the top of every tab. On
  iPad and Mac it's in the sidebar.
- **Periodic re-announce.** The app used to announce only at launch, when you switched announcing
  on, or when you asked. Now it also re-announces each enabled address once the interval has
  passed, as NomadNet does. The interval runs from 5 minutes to 6 months and defaults to 6 hours.
- **An RRC room keeps its join and leave lines in a strip above the chat.** The strip is at most
  three lines tall, shows the latest three, and scrolls on its own. The app discards those lines
  when you leave the room. Chat history stays.
- **A hub opens a room list** with unread, mention and member-count markers, then the rooms the
  hub lists. A room switches rooms from its title menu and shows its members in an inspector.
  The Join sheet lists hubs heard on `rrc.hub` announces. Hubs ask for room lists and member names
  on their own. (#97)

### Changed

- RRC channels moved from the NomadNet tab to the RRC tab. An RRC link on a NomadNet page opens
  the RRC tab.
- The Announce controls moved from Settings and the sidebar footer to the Identity screen.
- The app builds on ReticulumSwift 1.38.0, LXMFSwift 1.20.2, LXSTSwift 1.11.1, and NomadNetSwift
  2.3.1.

### Fixed

- **Join and leave lines that arrived in the same millisecond showed as one line.** All but the
  first were dropped as duplicates.
- **A hub you left could come back.** A message already on its way when you left re-created the
  hub's row in the channel list.
- **A hub whose saved state was lost stayed on "Connecting…" forever**, and Join Room did nothing.
  Opening it now adds the hub again.
- Every room's messages showed in one list, a hub joined by hash kept its hash as its title, and
  the compose bar put two `#` signs before the room name. (#97)

## [0.13.1] - NomadNet pages wrap correctly again

### Fixed

- **NomadNet pages wrap at the window's width again.** In 0.13.0, a page's text could wrap in a
  narrow column and scramble ASCII art. It happened on macOS, and could happen on iOS.
- **Block characters in ASCII art meet without bright seams**, which 0.13.0 added.

## [0.13.0] - You can select and copy text on NomadNet pages

### Added

- **You can select and copy text on NomadNet pages**, on iOS and macOS. A selection runs across
  lines, links, and tables. It stops at a form field, an image, or a collapsible heading. With
  VoiceOver on, pages keep a separate element per line, and their text isn't selectable.

## [0.12.0] - NomadNet pages show Nerd Font icons, and calls stop their audio threads

### Changed

- **NomadNet pages draw in UbuntuSansMono Nerd Font Mono** instead of the system monospaced font,
  on iOS and macOS. It's still monospaced, so ASCII art and space-aligned columns line up, and
  pages that use Nerd Font icons now show them. Text still scales with Dynamic Type. The app
  bundles the regular, bold, italic, and bold italic faces, about 10 MB.

### Fixed

- **The NomadNet identify button shows your saved choice as soon as you open a node.** After a
  relaunch it read "anonymous" until a page loaded, so a node that was slow or unreachable looked
  as if the choice had been lost. The app did keep the choice, and identified with it.
- **A call could leave an audio thread running until you quit the app.** It happened when you hung
  up during a codec switch, or when the other side repeated its connecting signal. The app uses
  LXSTSwift 1.10.1, which fixes both.

## [0.11.0] - An RNode over BLE survives iOS ending the app, and the app builds in Swift 6

### Changed

- **RetiOS needs iOS 18 or macOS 15.** It ran on iOS 17 and macOS 14 before. ReticulumSwift
  1.34.1, LXMFSwift 1.18.0, NomadNetSwift 2.2.0, and LXSTSwift 1.8.0 moved to that floor.
- **The app and the Yggdrasil extension build in the Swift 6 language mode**, so the compiler
  checks their data races. Building needs Xcode 26 (Swift 6.2). The packages move to
  ReticulumSwift 1.35.0, LXMFSwift 1.19.0, NomadNetSwift 2.3.0, and LXSTSwift 1.9.0.
- The notification delegate uses the `async` forms of `willPresent` and `didReceive`.

### Removed

- **The Enforce stamps and Stamp every link request switches.** ReticulumSwift 1.33.0 follows RNS
  1.6.2, which turns both on, and its config can only turn them on, so the switches did nothing.
  Settings saved with them still load.

### Added

- **An RNode over BLE survives iOS ending the app.** When the system ends RetiOS while an RNode
  is connected or connecting, a Bluetooth event from it relaunches the app in the background. The
  app starts the stack and brings the RNode interface back up with the radio settings it last
  connected with. A force-quit still ends the link: iOS doesn't relaunch an app the user quit.

### Fixed

- Xcode can provision the app again. The Mac entitlements named a team-prefixed App Group,
  which the developer portal refuses; the Mac app now uses `group.dev.sprell.retios`, as iOS
  and the Yggdrasil extension do.
- A second `StackController.bringUp` during a bring-up waits for it. Before, it returned with no
  transport, and the launch task that made it skipped wiring calls, NomadNet, and the radios.

## [0.10.0] - Every NomadNet link works, calls wait for an announce, and the Mac app is sandboxed

### Added

- **Every NomadNet link type acts as NomadNet does.** `#name` scrolls to that anchor, and a bare
  `#` jumps to the next heading. A page loaded with an `anchor` field opens at that anchor.
  `lxmf@` opens the conversation in Messages. `rrc@` and `rrc://` join the room, asking first
  when the hub is new, and open Channels. `p:` refreshes the named partials.
- **Partials load in place** on their own link and refresh on their interval, as NomadNet does.
- **`/file/` links download** to the app's caches and offer a share sheet. The name is cleaned as
  NomadNet cleans attachment names.
- **Page colors.** `#!fg=` and `#!bg=` set the page's text and background.
- **Collapsible sections.** A `` `-> `` or `` `+> `` heading shows its fold glyph and hides or
  shows its section when tapped, starting collapsed or open as the page says (Browser.py:1127-1178).
  A field in a collapsed section still submits its value.
- **Page images load.** An `` `( `` image is fetched from its node's `/media` handler, as
  NomadNet's browser fetches it (Browser.py:953-996), and drawn within its `w=` and `h=` cells
  with its alignment and section indent. Its alt text shows until it loads, or if it can't.
  A jump to an anchor in a collapsed section opens the section (Browser.py:1193-1202).
- **Multi-row fields.** A `WxR` text field shows R rows.

### Changed

- **The Mac app runs in the App Sandbox**, as the Mac App Store requires. On its first sandboxed
  launch macOS moves the Reticulum storage and identity, the message store, NomadNet pages and
  RRC hubs, and settings into the app's container, so the address and history carry over. A pages
  folder picked outside the container may have to be picked again.
- Micron pages draw in a monospaced font, so ASCII art and space-aligned columns line up.
- A page and the next one from the same node share one link, so a node script's `link_id` stays
  the same. Turning identify on or off opens a new link.
- RetiOS builds on NomadNetSwift 2.1.0, for each row's section depth.
- The page editor's lint knows `` `+> ``, `` `-> `` and `` `( `` lines, flags a malformed image
  line, and treats a link with more than three parts, or with no URL, as dropped whole, as the
  parser does (MicronParser.py:1055, :221-227).
- RetiOS builds on ReticulumSwift 1.32.1. A resource's first wait for parts is as long as
  Python's, a retry asks only for parts the receiver will keep, and a second announce made
  before the stamp was ready no longer goes out 2.5 s late.
- RetiOS builds on LXSTSwift 1.7.0, whose calls wait for a path before dialling.

### Fixed

- **A first call to a peer whose announce hadn't arrived failed, and only the retry connected.**
  The call now asks for the announce and waits for it. LXSTSwift 1.7.0's `Telephone.call` then
  waits for the call destination's path, as Python's does (`Telephony.py:835-840`), so the call
  runs off the main thread. Ending a call while it waits cancels it.
- **NomadNet waits as long as NomadNet for a path.** The wait is now
  `max(timeout + first hop, medium path timeout)`, Python's `path_timeout` (Browser.py:1539-1540).
- **NomadNet requests no longer give up after 10 s.** They take the link's RTT-based default,
  at least 11.25 s, as NomadNet's do (Browser.py:2012).
- **A link that closes before its page loads says why.** A link stamp that took too long to
  compute, an establishment timeout, and a node closing the link each get their own message.

## [0.9.1] - NomadNet pages load, and Micron forms send what NomadNet sends

### Fixed

- **NomadNet pages load again.** RetiOS builds on ReticulumSwift 1.31.1, which grinds a link
  request's stamped key on every core. A NomadNet node announces a link cost of 17.8 by default,
  and on one core the phone often ran out the 15 s limit before the page request went out.
- **NomadNet forms send what NomadNet sends.** A `*` link submits every field. A checkbox sends
  its own value, only when checked, and checked boxes that share a name send their values joined
  with commas. An empty text field is still sent. Before, a `*` link sent nothing and a checkbox
  sent `true` or `false`.
- **`nnn@`, `lxmf@`, `rrc@` and `p:` links no longer request a page that doesn't exist.** An
  `nnn@` link opens the node. The others, and `#anchor` and `rrc://` links, show that RetiOS
  can't open them yet.
- **Micron pages render closer to NomadNet.** A table draws as a box, with its Micron markup
  parsed. A line with styled words wraps as one paragraph. Background colors and section
  indentation show, and `gNN` greys match urwid's percentage.

### Changed

- RetiOS builds on ReticulumSwift 1.32.0. A resource transfer times each stage as Python RNS
  does, so a lost part on a TCP link costs well under a second, not 30 s. A second announce in
  the same second waits 2.5 s instead of being dropped by peers. Channel messages retry as late as
  Python's do.

## [0.9.0] - background mail, and a Mac app that keeps running

### Added

- **Messages arrive while the app is in the background.** iOS runs no App Store app
  continuously, so RetiOS asks iOS for background refreshes. Each one starts Reticulum if needed
  and collects mail from the propagation node, within the roughly 30 s iOS allows. iOS decides how
  often the app wakes. Without a propagation node, messages still arrive only while the app is
  open or an RNode or the BLE mesh keeps it awake.
- **The Mac app keeps Reticulum running with no window open.** Closing the window no longer
  stops the stack, and App Nap no longer slows its timers. Quit the app to stop it.

### Changed

- RetiOS builds on LXMFSwift 1.15.0. As with Python LXMF, an incoming message over 1000 KB is
  refused.
- RetiOS builds on LXSTSwift 1.6.0. A caller hears ringback and the busy tone. An unanswered call
  ends after the ring or wait time instead of ringing on.
- RetiOS builds on ReticulumSwift 1.31.0. Receiving a large file or page takes about a quarter
  of the CPU it did, and its memory stays bounded however large it is. A link's traffic stays on
  the interface that opened it.
- RetiOS builds on LXMFSwift 1.16.0. A message sent through a propagation node shows as sent,
  not delivered, once the node holds it, as in Python LXMF.
- RetiOS builds on NomadNetSwift 2.0.0. A NomadNet page reads numbers, tables, fields and
  headings as NomadNet 1.5.1 does.

### Fixed

- **RetiOS says so when it can't open its message store.** It fell back to a store in memory and
  printed one line, so the app's history vanished from view and nothing that session was kept,
  with nothing on screen. It now shows an alert at launch and logs the error. The store on
  disk is left alone. The store also opens through a versioned schema, `RetiOSSchemaV1`, and a
  migration plan, so the next model change can migrate instead of failing.
- A stored hash with a stray character no longer decodes as a different hash. `Data(hexString:)`
  skipped every non-hex character, so `ab-cd` read as `abcd`. It now uses ReticulumSwift's
  strict `RNIDEncoding.hexDecode`. The input fields still filter keystrokes as before.
- **End and Decline leave a call that never started.** The screen stayed on Calling or Incoming
  when you pressed either before RetiOS placed the call or after the call failed to open a link.
- Reopening the Mac window, or iOS rebuilding the scene, no longer sets up calls, NomadNet,
  BLE mesh and RNode a second time.
- **Mac forms group their rows and label each field once.** The New Call, New Message, Add Contact,
  Join Channel, Add Interface, I2P and Yggdrasil sheets and the Identity screen laid their rows
  out in columns, and number fields showed their label twice. The BLE Mesh and RNode screens now
  match the other settings screens, and the BLE Mesh control is a switch. iOS looks the same.

## [0.8.0] - stamp and gravity settings, for RNS 1.6.1

### Added

- **Stamps & Gravity settings.** Settings ▸ Network ▸ Stamps & Gravity sets what a Python
  config file sets in `[stamps]`: enforcement, stamping every link request, the costs required of
  announces, path requests and link requests, the values of this device's own stamps, and the
  stamp timeouts. It also sets `default_gravity` and the messaging address's stamp value. Changes
  take effect the next time Reticulum starts.
- **Per-interface gravity and stamp costs.** Adding a TCP gateway or Yggdrasil peer takes its
  `gravity`, `destination_cost` and `pr_cost`. Saved interfaces from earlier versions keep the
  defaults.
- RetiOS wants NomadNet node and RRC hub announces when it starts, as NomadNet does.
- **Each interface opens to its `rnstatus` details.** Tap an interface to see the block Python's
  `rnstatus -A` prints for it: status and gravity, mode, rate, IFAC network and size, announce
  rates, traffic, and clients or peers. It refreshes every 2 s and never shows an IFAC passphrase.

### Changed

- RetiOS requires ReticulumSwift 1.29.0, LXMFSwift 1.14.0, NomadNetSwift 1.5.2 and LXSTSwift
  1.5.3, which match RNS 1.6.1, LXMF 1.3.1, NomadNet 1.5.1 and LXST 0.6.1. RNS 1.6.1 stamps
  announces and path requests by default, so they leave once a stamp is generated.

### Fixed

- **Typing no longer stalls when many messages are stored.** The Messages list re-read every
  stored message on each save the app made, including the peer save each announce makes. With
  20,000 messages and one announce a second, that held the main thread for about 2.7 s of every
  10 s. The list now loads off the main thread, and only after a save that changes a message.
- **List rows stay readable at the largest text sizes.** A row's date or Browse button moves to
  its own line at accessibility text sizes. Before, it squeezed the name to one character and
  wrapped mid-word.
- **Delete swipe actions are red.** An app-wide tint had turned them the accent blue.
- **Removing the I2P interface removes it for good.** Remove cleared only the TCP gateway list, so
  the saved I2P settings brought the interface back at the next launch, and stopping i2pd on the
  main thread froze the screen. Remove now deletes the saved I2P settings and stops i2pd in the
  background.
- **Interface status dots follow the interface.** The list redrew only when an interface was
  added or removed, so a gateway that dropped kept its green dot. Each dot now rereads the
  interface's state every 2 s.

## [0.7.3] - sent messages keep their ID, and a hostile packet can't stop the app

### Fixed

- **A sent message is stored under its LXMF message ID.** The app read the ID before LXMFSwift
  packed the message, so every sent message got a random ID instead. A note to yourself showed
  twice, because the received copy didn't match the sent one. A send that throws no longer leaves
  a message stuck as outbound.
- **Saved and added TCP and Backbone gateways start off the main thread.** With the
  ReticulumSwift fix, `start()` waits for the initial dial, up to 5 s for a peer that never
  answers. At launch the app starts the saved gateways together, and sends its delivery announce
  once each has connected or failed. Before, that announce went out while the gateways were still
  dialling, and they dropped it.
- **A Backbone gateway that was down when the app started connects once it's back.**
  ReticulumSwift 1.27.0 redials a refused Backbone peer every 5 s, as Python does. Before, it
  stayed offline until the network changed.
- **A gateway that never answers is retried about every 10 s.** Each dial now gives up after 5 s,
  as Python's do, and the next one starts 5 s later. Before, each dial waited out the system's
  connection timeout.
- **A message sent while a delivery pass runs goes out when that pass ends.** Before, it waited
  up to 4 s for the next pass. LXMFSwift 1.12.0 fixes this.
- **An integer past `Int.max` no longer stops the app.** An announce, an RRC packet, a call
  signalling packet or a resource advertisement carrying one ended the app. Each package now skips
  or refuses it.
- **A received resource stops at 64 MiB decompressed.** A few kilobytes on the wire could hold
  hundreds of megabytes of memory.
- **A TCP connection recovers after a lost frame boundary.** It dropped every later packet until
  it reconnected.

### Changed: under the hood

- **Packages:** ReticulumSwift 1.27.0, LXMFSwift 1.12.0, LXSTSwift 1.5.2, NomadNetSwift 1.5.1.

## [0.7.2] - sending never waits for a stamp, and quiet links stay open

### Fixed

- **Sending to a peer that requires stamps no longer stalls the app.** LXMFSwift 1.11.0
  computes the stamp in the background, as Python LXMF does, and sends the message once the
  stamp is ready. This was the known issue in 0.7.1.
- **Quiet links to Python and Go nodes stay open.** The app encrypted its link keepalives,
  which Python and Go nodes send and expect in the clear. They never answered, so a link with
  nothing to send closed about 15 seconds after its last data. ReticulumSwift 1.25.0 sends
  keepalives as Python does.
- **Calls ▸ Peers stops re-reading every stored peer on each peer save.** It fetches only
  its call peers' rows. With 5,033 stored peers and about one save a second, typing in its
  search field cost 445 ms of main-thread time per 10 s, and 7 ms after. A peer whose LXMF
  announce arrives after the list shows still gets its name and contact action.
- **Messages ▸ Peers stops re-reading every stored peer on each peer save.** It lists the
  500 peers heard most recently, and its search finds any stored peer. With about 5,000
  stored peers and one save a second, the open list cost 712 ms of main-thread time per
  10 s, and 70 to 106 ms after.

### Changed: under the hood

- **Packages:** ReticulumSwift 1.25.0, LXMFSwift 1.11.0.

## [0.7.1] - messages reach MeshChatX, and typing keeps up

### Fixed

- **Messages reach MeshChatX.** The app never learned a peer's stamp cost, so every message
  went out without a stamp. Peers that require one, MeshChatX by default, dropped it without
  telling you. LXMFSwift 1.10.1 learns the cost from announces and path responses.
- **Typing no longer lags.** Under announce traffic the Messages list re-read every stored
  peer once a second on the main thread, even while you were on another tab. Typing anywhere
  stalled, more so the more peers the app had heard. It now reads only the peers you have
  conversations with.
- **A failed send keeps your message.** Sending to a peer whose keys hadn't arrived asked the
  network for them and cleared the text anyway. The text now stays until the message is
  queued.
- **Lists no longer jump while scrolling.** On iOS 26 the tab roots' large titles sat blurred
  under the top bar, and the bar resized as you scrolled. The tab roots go back to the pinned
  titles and in-page search of v0.6, which undoes the system titles and search from 0.7.0.
- **Search fields sit at the top** in Public Directory and RNS Logs. iOS 26 put them at the
  bottom, where the directory's field covered the rows and blocked pull to refresh, and the
  log's covered the newest lines.

### Changed: under the hood

- **Packages:** LXMFSwift 1.10.1.

### Known issues

- Sending to a peer that requires stamps computes the stamp before the message goes out. The
  app stops responding for about a tenth of a second on a Mac, longer on a phone. A later
  LXMFSwift moves this work off the main thread.

## [0.7.0] - HIG audit fixes, and calls that keep their sound

### Changed: behaviour you notice

- **Calls start on the earpiece.** A Speaker button switches to the loudspeaker, and the
  screen turns off while the phone is at your ear. Recents survive a relaunch and show the
  caller's contact name.
- **A call keeps its sound after an interruption.** A phone call, Siri, or connecting AirPods
  stopped the audio engine, and the call stayed connected with no sound. LXSTSwift 1.5.1
  restarts it.
- **RNode radios need settings you enter.** The RNode screen has Radio Settings: frequency,
  bandwidth, spreading factor, coding rate, and transmit power. There is no default frequency,
  because the legal one depends on where you are. Connect stays off until you enter one.
  Before this the app sent an all-zero configuration and showed Connected anyway.
- **Deleting a conversation asks first.**
- **Notifications.** The app asks for permission when onboarding finishes, not at first
  launch. A message for the conversation you have open shows no banner. Notifications group
  by conversation.
- **Message bubbles** show the date as well as the time. Touch & hold a bubble to copy it.
- **iPhone tabs use the system title and search field.** Large titles collapse as you scroll.
  The Mac keeps its search field in the page.
- **iPad.** Rotating or resizing keeps the section you were in, and the sidebar can be
  hidden. The network graph stops pulsing when Reduce Motion is on.
- **Interfaces.** Two interfaces can no longer share a name, which made Remove stop the wrong
  one. The Yggdrasil sheet has Cancel and Save. Rows name the kind of connection, such as TCP
  gateway or LoRa radio, not the class.
- **BLE mesh waits for Bluetooth** to come back instead of switching itself off. With
  Bluetooth permission denied, it no longer claims to be meshing, and links to Settings.
- **Channels can join more than one room** on a hub, from Join Another Room.
- **Pages** no longer says that peers can browse pages on this device. The app doesn't host
  pages yet; you write them here and export them to a node.

### Removed

- **The Map tab and the location permission.** The tab showed only your own position, and
  the permission text promised location sharing the mesh doesn't have. Interfaces is now ⌘4
  and Tools ⌘5.

### Fixed

- An incoming call on any tab but Calls produced no banner and no sound.
- Calling back an inbound Recents entry failed, saying their announce had not been received.
- The next announce from a contact overwrote the nickname you gave them.
- A message that failed to save was lost. The network doesn't resend a delivered message, so
  the app now keeps it and saves it again.
- White text on the accent color measured under the 4.5:1 contrast minimum. Sent bubbles and
  unread badges use a darker accent.

### Changed: under the hood

- **Interface passphrases move into the Keychain**, once, on first launch. They stay out of
  backups, so after restoring to a new device you enter them again.
- **On macOS the Reticulum directory moves** from `~/Documents` to
  `~/Library/Application Support/dev.sprell.retios/reticulum`, once. It holds the identity
  key, and Documents is often synced to iCloud. If the move fails the old directory stays, so
  your address doesn't change.
- The unused `fetch` and `network-authentication` background modes are gone.
- **Packages:** ReticulumSwift 1.24.0, LXMFSwift 1.10.0, LXSTSwift 1.5.1 and NomadNetSwift
  1.5.0. Building needs read access to the private LXSTSwift repository.

## [0.5.0] - messages show delivered only once the recipient proves it

### Changed: under the hood

- **ReticulumSwift 1.8.0 and LXMFSwift 1.3.0.** Between them they close thirteen
  defects found by the 2026-07-29 audit and while fixing it, including three that
  affected this app directly: paper messages (the QR share sheet) carried the
  message in cleartext; a link whose MTU had been negotiated upward could not send
  any packet at all, so large NomadNet pages never loaded; and
  ordinary link teardown could crash the app.

- **Interface identity.** The stack now routes by the interface object instead of
  its name. Saved paths whose interface identity changed are dropped on first
  launch after upgrading and relearned from announces, so expect the first minute on
  a new build to rediscover peers.

### Changed: behaviour you notice

- **A message is marked delivered only when the recipient's device proves it
  received it.** Until now the checkmark appeared the instant the message was
  handed to the network, before anything had left the device. A message dropped by
  the next hop showed as delivered, and the recipient never saw it.

  Messages now sit in a "sending" state for as long as
  the network takes, and the checkmark means the message
  arrived. On a slow or lossy link that wait can be several seconds. If no proof
  comes back, the message returns to the queue and is retried, which now shows as
  a "queued for delivery" clock.

  This can look like a regression, because messages that
  used to be confirmed instantly no longer are. The old confirmation didn't mean
  the message had arrived. ReticulumSwift `bugs/014`.

## [0.4.0] - 2026-07-29

### Fixed

- **The app did not reconnect to the mesh after the laptop slept.** Reported
  against 0.3.9, and fixed in the library: ReticulumSwift set no TCP keepalive on
  the interfaces it dials, because `NWConnection`'s defaults have it off where
  Python RNS sets `SO_KEEPALIVE` plus the probe timers on every socket it opens.
  A peer that vanished without sending FIN, because its laptop slept or a NAT
  dropped its mapping, therefore left the connection `.ready` forever: no
  event fired, the interface kept reporting `Up`, and everything sent through it
  was silently discarded. `TCPClientInterface` also had no reconnect at all, so
  even a clean disconnect took the interface permanently offline with nothing in
  the log.

- **Configured TCP interfaces were invisible in status output.** Every
  `TCPClientInterface` named itself with the form Python reserves for a
  server-spawned sub-interface, which `rnstatus` hides. Interfaces
  that were online and passing traffic didn't appear in any status
  report, in either implementation. Fixing the name also aligns `Interface.hash`
  (which is `fullHash` of the display name) with a Python daemon on the same
  network.

Both are ReticulumSwift `bugs/013`, which also covers four more:
the utilities ignoring `$HOME`, `UDPInterface` hardcoding `0.0.0.0` instead of
its configured `listen_ip`, a spawned client publishing a non-RNS type name, and
a half-decoded HDLC frame surviving into a reconnected session.

### Changed

- Package versions: ReticulumSwift 1.5.0 → 1.7.0. That also brings in 1.6.0,
  which added the nine `rn*` command-line utilities to the library.

## [0.3.9] - 2026-07-26

### Changed

- Package versions: ReticulumSwift 1.4.3 → 1.5.0, LXMFSwift 1.1.4 → 1.2.0,
  LXSTSwift 1.1.4 → 1.2.0. The I2P shutdown fix below depends on 1.5.0, which
  makes `I2PInterface.start()` throw and refuses to
  re-initialise i2pd's process-global router. Those releases also fix
  multi-segment (>1 MB) resource transfers, which were broken end to end: large
  NomadNet file fetches and large LXMF messages could not complete, and a split
  request or response silently delivered only its last segment.
- Sidebar status bar puts the announce controls above the status row, in both
  layout branches.

### Fixed

- **Quitting on macOS crashed the app when I2P was configured.** RetiOS never
  stopped the Reticulum stack: `StackController.tearDown()` had no callers, and
  SwiftUI offers no termination hook, so ⌘Q went straight from
  `-[NSApplication terminate:]` to `exit()`. That runs the C++ static
  destructors of everything linked in, including the embedded i2pd's router
  singletons, while a dozen i2pd threads were still using them, and one of them
  reliably lost the race (`SIGSEGV` in `i2p::tunnel::Tunnels::ManagePendingTunnels`).
  i2pd also never shut down cleanly, so its netDb went
  unflushed and its leaseSets were left stale on the I2P network. There is now a
  macOS application delegate that stops the stack before the process exits, off
  the main thread so the quit doesn't beachball, with an 8-second deadline after
  which the process leaves anyway. (iOS is unaffected, because the system kills the
  app and a killed process runs no destructors.)
- **I2P settings appeared to save but did nothing until the next launch.**
  `saveI2PConfig` was documented as restarting the interface and only ever wrote
  to `UserDefaults`. Restarting it in place isn't possible, because i2pd's
  router is process-global and can't be re-initialised once shut down. The
  behaviour stays, and Interfaces ▸ I2P Network now shows
  "Relaunch to apply" after an edit, with a sheet that explains why.
- **A failed I2P start was silent.** It was invoked with `try?`, so the interface
  stayed registered and looked live while nothing was connected. Failures are now
  logged and the dead interface is deregistered.
- **Removing the I2P interface froze the UI.** It stopped the interface inline on
  the main thread, and stopping that one shuts down the whole embedded router.
  The row now goes away immediately and i2pd shuts down in the background.

## [0.3.8] - 2026-07-24

### Added

- **Tree-sitter syntax highlighting in the Pages (Micron) editor**,
  replacing the previous tint-based approximation, via a new
  `TreeSitterMicron` grammar package dependency. Also adds an announce entry
  to the sidebar navigation.

### Changed

- **BLE mesh connection arbitration now compares a random per-session nonce
  instead of the advertised device name** to decide which side of a pairing
  dials out. A longer device name could be silently dropped from the BLE
  advertisement (CoreBluetooth
  has almost no headroom left for a local name once the mesh's 128-bit service
  UUID is also advertised), which broke the election. A short, random, per-session
  value fits. A persistent identifier would fit too, but it would make a durable BLE
  tracking fingerprint.

## [0.3.7] - 2026-07-23

### Added

- **Search on every peer list.** Messages, Calls, and NomadNet peers all filter
  on display name and on a partial destination hash, case-insensitively.
- **Add as contact in context.** A peer who isn't yet a contact can be added
  from inside their conversation, and from a call, without going via the peer list.
- **Star in the NomadNet URL bar.** It favorites the node currently being viewed;
  starred nodes appear under NomadNet ▸ Favorites.

### Changed

- **NomadNet ▸ Pages is now iPhone/iPad only.** The Micron page manager and
  editor are no longer built for macOS: the editor is built on
  [Runestone](https://github.com/simonbs/Runestone), which is UIKit-only, and
  RetiOS ships a native (non-Catalyst) Mac app. `NomadSection.pages` does not
  exist as a case on macOS, so the section picker cannot offer it.

## [0.3.6] - 2026-07-23

### Added

- **Micron page manager and editor**: a fifth NomadNet section, Pages, for
  the `.mu` documents a NomadNet node serves: create, rename, duplicate, delete,
  import, and export, stored in Python NomadNet's own `storage/pages` layout in a
  folder that can be relocated anywhere (held across launches by a security-scoped
  bookmark). The editor pairs a syntax-highlighted source view with a live preview
  through the app's real Micron renderer at Fit / 80 / 132 columns, and adds a
  Micron lexer, a linter (unknown commands, malformed links and fields, bad
  colors, unclosed style toggles, over-deep headings), and link/field builder
  sheets.

### Build

- **Runestone 0.5.2** added as an **iOS-only** dependency (XcodeGen
  `destinationFilters: [iOS]`), pulling in tree-sitter 0.20.9. Both are MIT; see
  [NOTICE](NOTICE).
- **`make generate` no longer unsigns the project.** The Team ID now comes from
  the gitignored `.xcode-team` file via `scripts/generate.sh`, instead of living
  only in the gitignored `project.pbxproj` that XcodeGen rewrites wholesale.

## [0.3.5] - 2026-07-23

- iOS compose bar, Ping on macOS, and an aggregated network visualizer.

## [0.3.4] - 2026-07-22

- macOS UI pass: native window toolbar, HIG list styling, and a screenshot
  harness (`make mac-screens`) for reviewing Mac layout.

## [0.3.3] - 2026-07-22

- Fixed an RNode zombie interface; pinned ReticulumSwift 1.4.3.

## [0.3.2] - 2026-07-22

- UI responsiveness: migration to `@Observable`, off-main-thread SwiftData
  ingest, and async QR generation.

## [0.3.1] - 2026-07-21

- Fixed handling of large pages and messages; NomadNet login toggle; UI polish.

## [0.3.0] - 2026-07-21

- RetiOS can run a full Yggdrasil node through the
  `YggdrasilTunnel` packet-tunnel extension, with Reticulum running over it as
  ordinary TCP/Backbone-over-IPv6. See [YGGDRASIL.md](YGGDRASIL.md).

## [0.2.3] - 2026-07-20

- ReticulumSwift 1.4.0 (NomadNet page-loading fix).

## [0.2.2] - 2026-07-20

- Picked up the tri-test parity fixes: ReticulumSwift 1.3.4, LXMFSwift 1.1.4,
  NomadNetSwift 1.1.2.

## [0.2.1] - 2026-07-19

- LXSTSwift 1.1.4 (Codec2 mode-header fix).

## [0.2.0] - 2026-07-19

- Pinned every dependency to a published release with a committed
  `Package.resolved`. CI and dev machines now build the same versions.

## [0.1.0] - 2026-07-19: first public release

A native Reticulum client for iPhone, iPad, and Mac, built on the ReticulumSwift
stack, after an Apple HIG sweep.

- Messages: LXMF conversations with opportunistic / direct / propagated
  delivery, contacts, unread tracking, and propagation-node sync.
- Calls: LXST encrypted voice calls over Reticulum links.
- NomadNet: Micron page browser, RRC chat rooms / channels with hub
  reconnect, and a node directory.
- Map: early map tab.
- Interfaces / Tools: interface management, path table, announces, path
  ping, and a network visualizer.
- Settings: identity management, propagation-node configuration, and live logs.
- BLE mesh: phone-to-phone meshing with no RNode hardware required.
- RNode: pairing and communication with RNode LoRa radios over Bluetooth.
- macOS: native Mac app; auto-attaches to a local `rnsd` daemon when present.

## Known limitations

- I2P inbound (`connectable`) listening is not yet implemented (outbound works).
- An interface's detail screen shows a different IFAC signature on each 2 s refresh,
  because ReticulumSwift signs it again each time. The IFAC key itself doesn't change.
- Micron page authoring (NomadNet ▸ Pages) is iOS/iPadOS only.
- On signed device builds, AutoInterface's link-local multicast discovery is
  unavailable, because the app doesn't request the multicast entitlement: that keeps
  builds from depending on Apple's separate approval. TCP and Yggdrasil are unaffected.
