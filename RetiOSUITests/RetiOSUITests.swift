//===----------------------------------------------------------------------===//
// Copyright (c) 2026 RetiOS contributors.
//
// Licensed under the Reticulum License. See LICENSE in the repository root for
// the full license text, and NOTICE for attribution of the upstream project
// this file is derived from.
//
// SPDX-License-Identifier: LicenseRef-Reticulum
//===----------------------------------------------------------------------===//

import XCTest

/// UI tests that launch the real app and drive it through the accessibility API.
///
/// `@Environment(SomeModel.self)` traps at runtime when a scene doesn't inject the model. It still
/// compiles, and unit tests never build a scene, so only reaching a screen proves that it works. On
/// macOS the Preferences window is a separate scene with its own environment.
///
/// ## Platforms
///
/// The iOS Simulator grants the test runner accessibility access, so these run unattended and in
/// CI.
///
/// macOS needs a one-time Accessibility grant. Without it `xcodebuild test` fails after 60 s with
///
///     Application 'dev.sprell.retios' has not loaded accessibility
///
/// Grant it to the terminal under System Settings ▸ Privacy & Security ▸ Accessibility, or run from
/// Xcode, which prompts the first time. macOS also needs a signable bundle. A local run can drop
/// the entitlements, which only disables Yggdrasil:
///
///     xcodebuild test -scheme RetiOS -destination 'platform=macOS,arch=arm64' \
///       -only-testing:RetiOSUITests \
///       CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual CODE_SIGN_ENTITLEMENTS=
///
/// ## Not tested
///
/// Nothing here taps **Scan** on the RNode screen on macOS, because that raises the system
/// Bluetooth dialog. The iOS Simulator has no Bluetooth radio, so the same tap there reports
/// "Bluetooth unavailable".
final class RetiOSUITests: XCTestCase {

  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  // MARK: - Launch

  private func launchApp(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    // `-key value` launch arguments land in UserDefaults' argument domain, which outranks
    // everything else, so these skip onboarding and keep the app off the network. XCTest relaunches
    // the app for every test method, and none of these assertions need a live mesh. See
    // `StackController.isOfflineUITestRun`.
    app.launchArguments +=
      [
        "-hasCompletedOnboarding", "YES",
        "-stackOffline", "YES",
      ] + extra
    app.launch()
    return app
  }

  /// The app brings up a real Reticulum stack on launch, so the first frame
  /// can lag.
  ///
  /// Waits for any of the top-level destinations to exist.
  @discardableResult
  private func waitForMainUI(_ app: XCUIApplication, timeout: TimeInterval = 60) -> Bool {
    let anchor = app.staticTexts["Messages"].firstMatch
    return anchor.waitForExistence(timeout: timeout)
  }

  // MARK: - Smoke

  func testAppLaunchesAndShowsMainUI() {
    let app = launchApp()
    XCTAssertTrue(
      waitForMainUI(app),
      "main UI never appeared.\n\(app.debugDescription)")
    XCTAssertEqual(app.state, .runningForeground)
  }

  // MARK: - The trap path

  /// Reaching the RNode screen at all is the assertion: a missing
  /// `@Environment(RNodeScannerController.self)` injection kills the app here
  /// rather than failing gracefully.
  func testRNodeScreenIsReachable() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")

    XCTAssertTrue(
      navigateToInterfaces(app),
      "could not reach Interfaces.\n\(app.debugDescription)")
    XCTAssertTrue(
      openRNode(app),
      "could not reach the RNode screen.\n\(app.debugDescription)")

    // If the environment injection were missing the process would already
    // be gone; assert it explicitly so the failure reads correctly.
    XCTAssertEqual(
      app.state, .runningForeground,
      "app terminated while presenting the RNode screen")
  }

  /// The RRC tab and the Identity screen read `NomadNetController` and `CallsController` from
  /// the environment; on iPhone, Identity is a sheet that must re-inject them.
  func testRRCAndIdentityAreReachable() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")

    XCTAssertTrue(tapFirstMatch(app, label: "RRC"), "no RRC tab.\n\(app.debugDescription)")
    XCTAssertTrue(
      app.descendants(matching: .any)["Discovered"].firstMatch.waitForExistence(timeout: 10),
      "RRC tab has no Discovered section.\n\(app.debugDescription)")

    XCTAssertTrue(tapFirstMatch(app, label: "Identity"), "no Identity button.")
    XCTAssertTrue(
      app.staticTexts["Announce every"].firstMatch.waitForExistence(timeout: 10),
      "Identity screen never appeared.\n\(app.debugDescription)")
    XCTAssertEqual(app.state, .runningForeground)
  }

  #if os(iOS)
  /// The newest message rests above the compose bar, and the tab bar is away.
  ///
  /// Checked on opening, after scrolling back down, and once the keyboard has come and gone.
  func testNewestMessageStaysAboveTheComposeBar() {
    let app = launchApp(["-seedDemoData", "YES"])
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    XCTAssertTrue(tapFirstMatch(app, label: "Reading 30"), "no demo conversation.")

    let field = app.textFields["Message"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), "no compose field.")
    let newest = app.staticTexts["Reading 30"].firstMatch
    func assertAbove(_ step: String) {
      sleep(2)
      XCTAssertTrue(newest.exists, "\(step): the newest message isn't on screen.")
      XCTAssertLessThan(newest.frame.maxY, field.frame.minY, step)
    }

    assertAbove("on opening")
    let tabs = app.tabBars.firstMatch
    XCTAssertFalse(tabs.exists && tabs.isHittable, "the tab bar shows in a conversation.")
    app.swipeDown()
    app.swipeDown()
    app.swipeUp(velocity: .fast)
    app.swipeUp(velocity: .fast)
    app.swipeUp(velocity: .fast)
    assertAbove("after scrolling back down")
    field.tap()
    assertAbove("with the keyboard up")
    // Dragging the list onto the keyboard dismisses it.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
      .press(
        forDuration: 0.05,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "keyboard still up.")
    app.swipeUp(velocity: .fast)
    app.swipeUp(velocity: .fast)
    assertAbove("after dismissing the keyboard")

    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(tabs.waitForExistence(timeout: 5), "the tab bar didn't return.")
    XCTAssertTrue(tabs.isHittable, "the tab bar didn't return.")
  }

  /// A thread left scrolled up keeps its rows above the compose bar when the keyboard rises.
  func testTheKeyboardMovesAThreadThatIsScrolledUp() {
    continueAfterFailure = true
    let app = launchApp(["-seedDemoData", "YES"])
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    XCTAssertTrue(tapFirstMatch(app, label: "Reading 30"), "no demo conversation.")
    let field = app.textFields["Message"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), "no compose field.")
    sleep(2)
    func assertRowsStay(_ step: String) {
      sleep(2)
      let rows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading '"))
      let row = rows.allElementsBoundByIndex.last { $0.frame.maxY < field.frame.minY }
      guard let label = row?.label else { return XCTFail("\(step): no row above the bar.") }
      let gap = field.frame.minY - app.staticTexts[label].firstMatch.frame.maxY
      field.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard.")
      sleep(2)
      XCTAssertEqual(
        field.frame.minY - app.staticTexts[label].firstMatch.frame.maxY, gap, accuracy: 3, step)
    }

    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
      .press(
        forDuration: 0.05,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
        withVelocity: .slow, thenHoldForDuration: 0.3)
    assertRowsStay("scrolled up a little")
    // Dragging the list onto the keyboard dismisses it.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
      .press(
        forDuration: 0.05,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "keyboard still up.")
    app.swipeDown()
    assertRowsStay("scrolled up a lot")
  }

  /// Loading earlier messages leaves the rows on screen where they were.
  func testShowEarlierMessagesKeepsThePlace() {
    let app = launchApp(["-seedDemoData", "YES"])
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    XCTAssertTrue(tapFirstMatch(app, label: "Reading 30"), "no demo conversation.")
    XCTAssertTrue(app.textFields["Message"].firstMatch.waitForExistence(timeout: 10))
    let earlier = app.buttons["Show Earlier Messages"].firstMatch
    for _ in 0..<30 where !(earlier.exists && earlier.isHittable) {
      app.swipeDown(velocity: .fast)
    }
    XCTAssertTrue(earlier.isHittable, "no way to load earlier messages.")
    sleep(2)
    // 100 of the 151 messages: 30 readings, then the logs back to 51.
    let row = app.staticTexts["Log 51"].firstMatch
    let top = row.frame.minY
    earlier.tap()
    sleep(2)
    XCTAssertTrue(row.exists && row.isHittable, "the place was lost.")
    // The button above the row is gone, and it was 60 pt tall with its spacing.
    XCTAssertEqual(row.frame.minY, top, accuracy: 70)
    XCTAssertFalse(earlier.exists && earlier.isHittable)
  }

  /// Full screen leaves only the page and its way out.
  func testBrowserGoesFullScreenAndBack() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    XCTAssertTrue(tapFirstMatch(app, label: "NomadNet"), "no NomadNet tab.")
    let address = app.textFields.firstMatch
    XCTAssertTrue(address.waitForExistence(timeout: 10), "no address field.")
    address.tap()
    address.typeText(String(repeating: "0d", count: 16) + ":/page/index.mu\n")

    XCTAssertTrue(tapFirstMatch(app, label: "Full Screen"), "no Full Screen button.")
    let tabs = app.tabBars.firstMatch
    XCTAssertTrue(tabs.waitForNonExistence(timeout: 5), "the tab bar shows in full screen.")
    XCTAssertFalse(address.exists, "the address bar shows in full screen.")
    XCTAssertFalse(app.buttons["Peers"].exists, "the sections show in full screen.")

    XCTAssertTrue(tapFirstMatch(app, label: "Exit Full Screen"), "no way out of full screen.")
    XCTAssertTrue(tabs.waitForExistence(timeout: 5), "the tab bar didn't return.")
    XCTAssertTrue(address.exists, "the address bar didn't return.")
  }

  func testRemoteShellIsInSettings() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    XCTAssertTrue(tapFirstMatch(app, label: "Settings"), "no Settings tab.")
    XCTAssertTrue(tapFirstMatch(app, label: "Remote Shell"), "no Remote Shell row.")
    XCTAssertTrue(
      app.buttons["Connect"].firstMatch.waitForExistence(timeout: 10),
      "the shell screen never appeared.\n\(app.debugDescription)")
  }

  /// The iOS 26 keyboard is translucent, so a tab bar left behind it shows through.
  func testTabBarHidesWhileTheKeyboardIsOpen() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    let tabs = app.tabBars.firstMatch
    XCTAssertTrue(tabs.waitForExistence(timeout: 5), "no tab bar.")

    app.textFields["Name or hash"].firstMatch.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard.")
    XCTAssertTrue(tabs.waitForNonExistence(timeout: 5), "the tab bar is behind the keyboard.")

    app.keyboards.buttons["search"].firstMatch.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "keyboard still up.")
    XCTAssertTrue(tabs.waitForExistence(timeout: 5), "the tab bar didn't return.")
  }

  /// A tab root hides the navigation bar, so a `.toolbar` item there compiles and never appears.
  func testPagesMenuIsReachable() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")

    XCTAssertTrue(tapFirstMatch(app, label: "NomadNet"), "no NomadNet tab.")
    XCTAssertTrue(tapFirstMatch(app, label: "Pages"), "no Pages section.")
    XCTAssertTrue(
      tapFirstMatch(app, label: "Page actions"), "no Pages menu.\n\(app.debugDescription)")
    XCTAssertTrue(
      app.buttons["Serve These Pages"].firstMatch.waitForExistence(timeout: 10),
      "the menu has no serving toggle.\n\(app.debugDescription)")

    XCTAssertTrue(tapFirstMatch(app, label: "New Page"), "no New Page item.")
    XCTAssertTrue(
      app.alerts["New Page"].firstMatch.waitForExistence(timeout: 10),
      "New Page never asked for a name.\n\(app.debugDescription)")
  }
  #endif

  #if os(macOS)
  /// Settings is its own scene, so an `@Environment` value it lacks traps only there.
  func testEachSettingsPaneOpens() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    app.typeKey(",", modifierFlags: .command)

    for pane in ["Propagation Node", "Background Node", "Stamps & Gravity", "General"] {
      let button = app.toolbars.buttons[pane].firstMatch
      XCTAssertTrue(
        button.waitForExistence(timeout: 20), "no \(pane) pane.\n\(app.debugDescription)")
      button.click()
      XCTAssertTrue(
        app.windows[pane].firstMatch.waitForExistence(timeout: 10),
        "\(pane) never opened.\n\(app.debugDescription)")
      XCTAssertEqual(app.state, .runningForeground, "app terminated opening \(pane)")
    }
  }
  #endif

  // MARK: - Regression: RNode controller must outlive navigation

  #if os(iOS)
  /// State set on the RNode screen survives leaving and returning.
  ///
  /// `RNodeScannerController` is app-scoped, because it deregisters the `RNodeInterface` on
  /// disconnect. A UI test can't observe its lifetime, so this asserts the consequence: a
  /// view-scoped controller would be rebuilt and fall back to "Idle".
  ///
  /// iOS Simulator only. With no radio there, tapping Scan lands in a stable `bluetoothUnavailable`
  /// state with no prompt.
  func testRNodeControllerStateSurvivesNavigation() {
    let app = launchApp()
    XCTAssertTrue(waitForMainUI(app), "main UI never appeared")
    XCTAssertTrue(navigateToInterfaces(app), "could not reach Interfaces")
    XCTAssertTrue(openRNode(app), "could not reach the RNode screen")

    let scan = app.buttons["Scan"].firstMatch
    XCTAssertTrue(
      scan.waitForExistence(timeout: 10),
      "no Scan button.\n\(app.debugDescription)")
    scan.tap()

    let unavailable = app.staticTexts["Bluetooth unavailable"].firstMatch
    XCTAssertTrue(
      unavailable.waitForExistence(timeout: 15),
      "expected the simulator's radio-less state.\n\(app.debugDescription)")

    // Leave and come back.
    goBack(app)
    XCTAssertTrue(
      app.staticTexts["RNode (LoRa / BLE)"].firstMatch
        .waitForExistence(timeout: 10),
      "did not return to Interfaces.\n\(app.debugDescription)")
    XCTAssertTrue(openRNode(app), "could not re-open the RNode screen")

    XCTAssertTrue(
      app.staticTexts["Bluetooth unavailable"].firstMatch
        .waitForExistence(timeout: 10),
      "controller state was lost across navigation — the scanner "
        + "is view-scoped again, which is what stranded a dead "
        + "RNodeInterface in Transport.\n\(app.debugDescription)")
  }
  #endif

  // MARK: - Navigation helpers
  //
  // The app has no accessibility identifiers, so these match on visible
  // labels. Each helper tries the element kinds the layout can produce
  // (a sidebar row, a Form row, a button) rather than assuming one.

  private func navigateToInterfaces(_ app: XCUIApplication) -> Bool {
    #if os(macOS)
    // Mac drops Settings from the sidebar (it lives in ⌘,), so Interfaces
    // is a top-level sidebar row.
    return tapFirstMatch(app, label: "Interfaces")
    #else
    // Phone reaches Interfaces through the Settings tab; iPad has it in the
    // sidebar directly. Try the direct route, then the Settings route.
    if tapFirstMatch(app, label: "Interfaces", timeout: 5) { return true }
    guard tapFirstMatch(app, label: "Settings") else { return false }
    return tapFirstMatch(app, label: "Interfaces")
    #endif
  }

  private func openRNode(_ app: XCUIApplication) -> Bool {
    tapFirstMatch(app, label: "RNode (LoRa / BLE)")
  }

  private func goBack(_ app: XCUIApplication) {
    #if os(macOS)
    app.typeKey("[", modifierFlags: .command)
    #else
    let back = app.navigationBars.buttons.element(boundBy: 0)
    if back.exists { back.tap() }
    #endif
  }

  /// Finds `label` as a button, static text, or table/outline cell and
  /// activates it.
  ///
  /// Returns false rather than failing so callers can attach
  /// the element tree to a more specific message.
  @discardableResult
  private func tapFirstMatch(
    _ app: XCUIApplication,
    label: String,
    timeout: TimeInterval = 20
  ) -> Bool {
    let candidates: [XCUIElementQuery] = [
      app.buttons, app.staticTexts, app.cells, app.otherElements,
    ]
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      for query in candidates {
        let element = query[label].firstMatch
        if element.exists && element.isHittable {
          #if os(macOS)
          element.click()
          #else
          element.tap()
          #endif
          return true
        }
      }
      usleep(300_000)
    }
    return false
  }
}
