//
//  SplitDividerInteractionTests.swift
//  TreemuxTests
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class SplitDividerInteractionTests: XCTestCase {

    func testResizeCursorMatchesSplitAxis() {
        XCTAssertTrue(SplitDividerInteractionNSView.cursor(for: .horizontal) === NSCursor.resizeLeftRight)
        XCTAssertTrue(SplitDividerInteractionNSView.cursor(for: .vertical) === NSCursor.resizeUpDown)
    }

    func testUpdatedFractionFollowsScreenCoordinateDirections() {
        // Horizontal split: dragging right (+dx) increases the leading pane fraction.
        let horizontalRight = SplitDividerInteractionNSView.updatedFraction(
            startFraction: 0.5,
            axis: .horizontal,
            screenDelta: CGSize(width: 50, height: 0),
            availableLength: 200
        )
        XCTAssertEqual(horizontalRight, 0.75, accuracy: 0.0001)

        // Vertical split: AppKit screen Y grows upward, so dragging downward
        // produces a negative dy that must increase the top pane fraction.
        let verticalDown = SplitDividerInteractionNSView.updatedFraction(
            startFraction: 0.5,
            axis: .vertical,
            screenDelta: CGSize(width: 0, height: -50),
            availableLength: 200
        )
        XCTAssertEqual(verticalDown, 0.75, accuracy: 0.0001)

        let verticalUp = SplitDividerInteractionNSView.updatedFraction(
            startFraction: 0.5,
            axis: .vertical,
            screenDelta: CGSize(width: 0, height: 40),
            availableLength: 200
        )
        XCTAssertEqual(verticalUp, 0.3, accuracy: 0.0001)

        // Zero available length must never produce NaN/infinity.
        let zeroLength = SplitDividerInteractionNSView.updatedFraction(
            startFraction: 0.5,
            axis: .horizontal,
            screenDelta: CGSize(width: 10, height: 0),
            availableLength: 0
        )
        XCTAssertTrue(zeroLength.isFinite)
    }

    func testTrackingAreaInstallsCursorUpdateAndHoverOptions() {
        let view = SplitDividerInteractionNSView(frame: NSRect(x: 0, y: 0, width: 16, height: 200))
        view.axis = .horizontal
        view.updateTrackingAreas()

        XCTAssertEqual(view.trackingAreas.count, 1)
        let options = view.trackingAreas[0].options
        XCTAssertTrue(options.contains(.mouseEnteredAndExited))
        XCTAssertTrue(options.contains(.mouseMoved))
        XCTAssertTrue(options.contains(.cursorUpdate))
        XCTAssertTrue(options.contains(.activeInActiveApp))
        XCTAssertTrue(options.contains(.inVisibleRect))
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    }

    func testHoverAndDragStateLifecycle() {
        let view = SplitDividerInteractionNSView(frame: NSRect(x: 0, y: 0, width: 16, height: 200))
        view.axis = .horizontal
        view.fraction = 0.5
        view.availableLength = 200

        var dragStates: [Bool] = []
        var updatedFractions: [Double] = []
        var dragEndCount = 0

        view.onDragStateChanged = { dragStates.append($0) }
        view.onUpdate = { updatedFractions.append($0) }
        view.onDragEnded = { dragEndCount += 1 }

        // A click with sub-threshold jitter must not trigger drag updates or end callback.
        view.beginDragTracking(atScreenPoint: NSPoint(x: 100, y: 100))
        view.continueDragTracking(atScreenPoint: NSPoint(x: 101, y: 100))
        view.endDragTracking()

        XCTAssertTrue(dragStates.isEmpty)
        XCTAssertTrue(updatedFractions.isEmpty)
        XCTAssertEqual(dragEndCount, 0)

        // Dragging past threshold enters active drag, updates fraction, and fires drag-ended.
        view.beginDragTracking(atScreenPoint: NSPoint(x: 100, y: 100))
        view.continueDragTracking(atScreenPoint: NSPoint(x: 150, y: 100))
        view.endDragTracking()

        XCTAssertEqual(dragStates, [true, false])
        XCTAssertEqual(updatedFractions.count, 1)
        XCTAssertEqual(updatedFractions[0], 0.75, accuracy: 0.0001)
        XCTAssertEqual(dragEndCount, 1)
    }

    func testSplitDividerWinsHitTestAcrossEntireHitAreaBetweenSiblingNSViews() {
        let theme = ThemeManager(appearance: .dark)
        let hostView = NSHostingView(
            rootView: HStack(spacing: 0) {
                DummyNativePaneView()
                    .frame(width: 200, height: 200)
                SplitDivider(
                    axis: .horizontal,
                    fraction: 0.5,
                    availableLength: 400,
                    onUpdate: { _ in }
                )
                .zIndex(1)
                DummyNativePaneView()
                    .frame(width: 200, height: 200)
            }
            .frame(width: 408, height: 200)
            .environment(theme)
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 408, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostView
        hostView.layoutSubtreeIfNeeded()

        guard let contentView = window.contentView else {
            XCTFail("Missing window contentView")
            return
        }

        // Divider strip occupies x = 200..<208; expanded 16pt hit area is x = 196..<212.
        let centerHit = contentView.hitTest(NSPoint(x: 204, y: 100))
        XCTAssertTrue(
            centerHit is SplitDividerInteractionNSView,
            "Center of divider strip should hit SplitDividerInteractionNSView, got \(String(describing: centerHit))"
        )

        let leftOverlapHit = contentView.hitTest(NSPoint(x: 198, y: 100))
        XCTAssertTrue(
            leftOverlapHit is SplitDividerInteractionNSView,
            "Left 4pt overlap should hit SplitDividerInteractionNSView, got \(String(describing: leftOverlapHit))"
        )

        let rightOverlapHit = contentView.hitTest(NSPoint(x: 210, y: 100))
        XCTAssertTrue(
            rightOverlapHit is SplitDividerInteractionNSView,
            "Right 4pt overlap should hit SplitDividerInteractionNSView, got \(String(describing: rightOverlapHit))"
        )

        // Points well inside each pane must still hit the native pane views.
        let leftPaneHit = contentView.hitTest(NSPoint(x: 100, y: 100))
        XCTAssertTrue(
            leftPaneHit is DummyNativePaneNSView,
            "Left pane interior should hit DummyNativePaneNSView, got \(String(describing: leftPaneHit))"
        )

        let rightPaneHit = contentView.hitTest(NSPoint(x: 300, y: 100))
        XCTAssertTrue(
            rightPaneHit is DummyNativePaneNSView,
            "Right pane interior should hit DummyNativePaneNSView, got \(String(describing: rightPaneHit))"
        )
    }

    func testVerticalSplitDividerWinsHitTestAcrossEntireHitAreaBetweenSiblingNSViews() {
        let theme = ThemeManager(appearance: .dark)
        let hostView = NSHostingView(
            rootView: VStack(spacing: 0) {
                DummyNativePaneView()
                    .frame(width: 200, height: 200)
                SplitDivider(
                    axis: .vertical,
                    fraction: 0.5,
                    availableLength: 400,
                    onUpdate: { _ in }
                )
                .zIndex(1)
                DummyNativePaneView()
                    .frame(width: 200, height: 200)
            }
            .frame(width: 200, height: 408)
            .environment(theme)
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 408),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostView
        hostView.layoutSubtreeIfNeeded()

        guard let contentView = window.contentView else {
            XCTFail("Missing window contentView")
            return
        }

        // Divider strip occupies y = 200..<208; expanded 16pt hit area is y = 196..<212.
        let centerHit = contentView.hitTest(NSPoint(x: 100, y: 204))
        XCTAssertTrue(
            centerHit is SplitDividerInteractionNSView,
            "Center of vertical divider should hit SplitDividerInteractionNSView, got \(String(describing: centerHit))"
        )

        let bottomOverlapHit = contentView.hitTest(NSPoint(x: 100, y: 198))
        XCTAssertTrue(
            bottomOverlapHit is SplitDividerInteractionNSView,
            "Bottom 4pt overlap should hit SplitDividerInteractionNSView, got \(String(describing: bottomOverlapHit))"
        )

        let topOverlapHit = contentView.hitTest(NSPoint(x: 100, y: 210))
        XCTAssertTrue(
            topOverlapHit is SplitDividerInteractionNSView,
            "Top 4pt overlap should hit SplitDividerInteractionNSView, got \(String(describing: topOverlapHit))"
        )
    }
}

private final class DummyNativePaneNSView: NSView {}

private struct DummyNativePaneView: NSViewRepresentable {
    func makeNSView(context: Context) -> DummyNativePaneNSView {
        DummyNativePaneNSView()
    }

    func updateNSView(_ nsView: DummyNativePaneNSView, context: Context) {}
}
