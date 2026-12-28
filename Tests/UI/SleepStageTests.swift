import XCTest
import UIKit

final class SleepStageTests: XCTestCase {
    @MainActor func testInspectSwitchAndDismissRecordedPeriods() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The sleep stage fixture is simulator-only.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "sleep",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let chart = app.descendants(matching: .any)["sleep.stages"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 30))
        let original = chart.frame
        let firstLane = try lightCenter(chart.screenshot().image)
        let initial = try XCTUnwrap(chart.value as? String)
        XCTAssertEqual(initial, "22 intervals")

        // SampleData's 457-minute night opens with Light 24m then Deep 42m.
        // The adjustable element covers the plot only, excluding its axes and readout.
        func position(minute: CGFloat, lane: Int) -> XCUICoordinate {
            chart.coordinate(withNormalizedOffset: CGVector(dx: minute / 457, dy: (CGFloat(lane) + 0.5) / 4))
        }
        func capture(_ name: String) throws {
            XCTAssertEqual(chart.frame, original, "Inspection must leave the plot in place.")
            XCTAssertEqual(try lightCenter(chart.screenshot().image), firstLane, accuracy: 1)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        func expectWindow(_ phase: String, _ duration: String) throws {
            let value = try XCTUnwrap(chart.value as? String)
            XCTAssertTrue(value.hasPrefix(phase + ", ") && value.hasSuffix(", " + duration), value)
            XCTAssertNotNil(value.range(of: #"\d{1,2}:\d{2}.* to .*\d{1,2}:\d{2}"#, options: .regularExpression), value)
        }

        let light = position(minute: 12, lane: 2)
        let deep = position(minute: 45, lane: 3)
        let deepFilter = app.buttons["sleep.stage.deep"].firstMatch
        deepFilter.tap()
        XCTAssertTrue(deepFilter.isSelected)
        position(minute: 283, lane: 1).tap()
        try expectWindow("REM", "27m")
        XCTAssertFalse(deepFilter.isSelected)
        deepFilter.tap()
        XCTAssertTrue(deepFilter.isSelected)
        XCTAssertEqual(chart.value as? String, initial)
        light.tap()
        XCTAssertFalse(deepFilter.isSelected)
        try expectWindow("Light", "24m")
        try capture("sleep-stage-light")
        deep.tap()
        try expectWindow("Deep", "42m")
        try capture("sleep-stage-switch-deep")
        deep.tap()
        XCTAssertEqual(chart.value as? String, initial)
        light.press(forDuration: 0.4, thenDragTo: position(minute: 283, lane: 2),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        try expectWindow("REM", "27m")
        try capture("sleep-stage-drag-rem")
        position(minute: 12, lane: 0).tap()
        XCTAssertEqual(chart.value as? String, initial)
        try capture("sleep-stage-dismissed")
        light.press(forDuration: 0.05, thenDragTo: light.withOffset(CGVector(dx: 0, dy: -110)))
        XCTAssertLessThan(chart.frame.minY, original.minY - 20)
        XCTAssertEqual(chart.value as? String, initial)
        let awake = app.buttons["sleep.stage.awake"].firstMatch
        awake.tap()
        XCTAssertTrue(awake.isSelected)
        awake.tap()
        XCTAssertFalse(awake.isSelected)
        #endif
    }

    /// Check the painted first Light block, even when dimmed. Compare pixel
    /// centers, independent of which edge Core Graphics uses as the origin.
    @MainActor private func lightCenter(_ screenshot: UIImage) throws -> Double {
        let image = try XCTUnwrap(screenshot.cgImage)
        let height = image.height
        var rgba = [UInt8](repeating: 0, count: 4 * height)
        try rgba.withUnsafeMutableBytes { pixels in
            let context = try XCTUnwrap(CGContext(data: pixels.baseAddress, width: 1, height: height,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: -(image.width * 12 / 457), y: 0, width: image.width, height: height))
        }
        let blue = (0..<height).filter { row in
            let offset = 4 * row
            return Int(rgba[offset + 2]) - Int(rgba[offset]) > 12
        }
        return Double(try XCTUnwrap(blue.first) + XCTUnwrap(blue.last)) / 2
    }
}
