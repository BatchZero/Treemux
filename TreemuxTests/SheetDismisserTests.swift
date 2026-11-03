//
//  SheetDismisserTests.swift
//  TreemuxTests
//
//  Sparkle relaunches Treemux with a quit Apple Event, which AppKit drops
//  while a window has a sheet attached. These tests drive real SwiftUI
//  sheets and alerts in an offscreen window and check that SheetDismisser
//  closes them the way the user would, resetting the presenting state.
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
private final class PresentationModel: ObservableObject {
    @Published var showSheet = false
    @Published var showNested = false
    @Published var showAlert = false
    @Published var text = "draft"
    var cancelActionCount = 0
}

private struct PresentingView: View {
    @ObservedObject var model: PresentationModel
    let sheetHasCancelButton: Bool

    var body: some View {
        Text("Main")
            .frame(width: 400, height: 300)
            .sheet(isPresented: $model.showSheet) {
                VStack {
                    TextField("Name", text: $model.text)
                    if sheetHasCancelButton {
                        Button("Cancel") {
                            model.cancelActionCount += 1
                            model.showSheet = false
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                }
                .frame(width: 240, height: 160)
                .sheet(isPresented: $model.showNested) {
                    Text("Nested").frame(width: 160, height: 80)
                }
            }
            .alert("Rename", isPresented: $model.showAlert) {
                Button("Cancel", role: .cancel) { model.cancelActionCount += 1 }
                Button("Rename") {}
            }
    }
}

@MainActor
final class SheetDismisserTests: XCTestCase {

    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    private func makeWindow(model: PresentationModel, sheetHasCancelButton: Bool = true) -> NSWindow {
        let host = NSHostingController(rootView: PresentingView(
            model: model,
            sheetHasCancelButton: sheetHasCancelButton
        ))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        self.window = window
        return window
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// Dismisses every sheet attached to `window` and waits for completion.
    private func dismissAndWait(_ window: NSWindow, timeout: TimeInterval = 2) -> Bool {
        var completed = false
        SheetDismisser.dismissAll(in: { [window] }, timeout: timeout) { completed = true }
        spin(until: { completed }, timeout: timeout + 2)
        return completed
    }

    func testSettingsStyleSheetIsDismissedThroughItsCancelButton() throws {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        model.showSheet = true
        spin(until: { window.attachedSheet != nil })
        try XCTSkipIf(window.attachedSheet == nil, "SwiftUI did not present the sheet offscreen")

        XCTAssertTrue(dismissAndWait(window))

        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(model.showSheet, "the binding must be reset or SwiftUI shows the sheet again")
        XCTAssertEqual(model.cancelActionCount, 1, "the Cancel action (theme revert in Settings) must run once")
    }

    func testSheetWithoutCancelButtonIsStillDismissed() throws {
        let model = PresentationModel()
        let window = makeWindow(model: model, sheetHasCancelButton: false)
        model.showSheet = true
        spin(until: { window.attachedSheet != nil })
        try XCTSkipIf(window.attachedSheet == nil, "SwiftUI did not present the sheet offscreen")

        XCTAssertTrue(dismissAndWait(window))

        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(model.showSheet)
    }

    func testNestedSheetsAreAllDismissed() throws {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        model.showSheet = true
        spin(until: { window.attachedSheet != nil })
        model.showNested = true
        spin(until: { window.attachedSheet?.attachedSheet != nil })
        try XCTSkipIf(window.attachedSheet?.attachedSheet == nil, "SwiftUI did not present the nested sheet")
        XCTAssertEqual(SheetDismisser.attachedSheets(in: [window]).count, 2)

        XCTAssertTrue(dismissAndWait(window))

        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(model.showSheet)
        XCTAssertFalse(model.showNested)
    }

    func testAlertIsDismissedWithItsCancelAction() throws {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        model.showAlert = true
        spin(until: { window.attachedSheet != nil })
        try XCTSkipIf(window.attachedSheet == nil, "SwiftUI did not present the alert offscreen")

        XCTAssertTrue(dismissAndWait(window))

        XCTAssertNil(window.attachedSheet)
        XCTAssertFalse(model.showAlert)
        XCTAssertEqual(model.cancelActionCount, 1, "the alert's cancel action must run exactly once")
    }

    // MARK: - Sparkle relaunch hook

    func testRelaunchIsNotPostponedWithoutSheets() {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        var resumed = false

        let postponed = SparkleUpdaterDelegate.postponeRelaunchUntilSheetsClose(
            windows: { [window] },
            resume: { resumed = true }
        )

        XCTAssertFalse(postponed, "nothing blocks the quit event, so Sparkle should relaunch right away")
        XCTAssertFalse(resumed, "Sparkle continues by itself when the hook returns false")
    }

    /// Regression: with Settings open, "Install and Relaunch" did nothing
    /// because the quit event was dropped. The relaunch must wait until the
    /// sheet is gone and then resume exactly once.
    func testRelaunchWaitsForOpenSettingsSheetToClose() throws {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        model.showSheet = true
        spin(until: { window.attachedSheet != nil })
        try XCTSkipIf(window.attachedSheet == nil, "SwiftUI did not present the sheet offscreen")

        var resumeCount = 0
        var sheetAttachedAtResume: Bool?
        let postponed = SparkleUpdaterDelegate.postponeRelaunchUntilSheetsClose(
            windows: { [window] },
            resume: {
                resumeCount += 1
                sheetAttachedAtResume = window.attachedSheet != nil
            }
        )

        XCTAssertTrue(postponed)
        spin(until: { resumeCount > 0 }, timeout: 5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(resumeCount, 1)
        XCTAssertEqual(sheetAttachedAtResume, false, "the relaunch may continue only once the sheet is gone")
        XCTAssertFalse(model.showSheet)
    }

    func testCompletionRunsImmediatelyWithoutSheets() {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        var completed = false

        SheetDismisser.dismissAll(in: { [window] }, timeout: 2) { completed = true }

        XCTAssertTrue(completed)
    }

    func testAttachedSheetsListsNestedSheetsFirst() throws {
        let model = PresentationModel()
        let window = makeWindow(model: model)
        model.showSheet = true
        spin(until: { window.attachedSheet != nil })
        model.showNested = true
        spin(until: { window.attachedSheet?.attachedSheet != nil })
        let outer = try XCTUnwrap(window.attachedSheet)
        let nested = try XCTUnwrap(outer.attachedSheet)

        let sheets = SheetDismisser.attachedSheets(in: [window, outer, nested])

        XCTAssertEqual(sheets.map(ObjectIdentifier.init), [nested, outer].map(ObjectIdentifier.init),
                       "sheet windows themselves must not be walked again as roots")
        XCTAssertTrue(dismissAndWait(window))
    }
}
