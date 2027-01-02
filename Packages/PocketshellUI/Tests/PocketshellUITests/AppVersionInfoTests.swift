import SwiftUI
import UIKit
import XCTest
import PocketshellUI

final class AppVersionInfoTests: XCTestCase {
    func testDefaultVersionIs050Semver() {
        XCTAssertEqual(AppVersionInfo.fallbackVersion, "0.5.0")
        XCTAssertEqual(AppVersionInfo.marketingVersion(from: nil), "0.5.0")
        XCTAssertEqual(AppVersionInfo.marketingVersion(from: [:]), "0.5.0")
    }

    func testFormattingIncludesBuildWhenPresent() {
        XCTAssertEqual(
            AppVersionInfo.displayString(version: "0.5.0", build: "1"),
            "Pocketshell v0.5.0 (Build 1)"
        )
        XCTAssertEqual(
            AppVersionInfo.displayString(version: "0.5.0", build: "42"),
            "Pocketshell v0.5.0 (Build 42)"
        )
    }

    func testFormattingOmitsEmptyBuild() {
        XCTAssertEqual(
            AppVersionInfo.displayString(version: "0.5.0", build: ""),
            "Pocketshell v0.5.0"
        )
        XCTAssertEqual(
            AppVersionInfo.displayString(version: "0.5.0", build: "   "),
            "Pocketshell v0.5.0"
        )
    }

    func testFormattingTrimsWhitespaceAndFallsBackForBlankVersion() {
        XCTAssertEqual(
            AppVersionInfo.displayString(version: " 0.5.0 ", build: " 7 "),
            "Pocketshell v0.5.0 (Build 7)"
        )
        XCTAssertEqual(
            AppVersionInfo.displayString(version: "", build: "1"),
            "Pocketshell v0.5.0 (Build 1)"
        )
        XCTAssertEqual(
            AppVersionInfo.displayString(version: "   ", build: ""),
            "Pocketshell v0.5.0"
        )
    }

    func testReadingFromCustomInfoDictionary() {
        let dictionary: [String: Any] = [
            "CFBundleShortVersionString": "0.5.0",
            "CFBundleVersion": "1"
        ]
        XCTAssertEqual(AppVersionInfo.marketingVersion(from: dictionary), "0.5.0")
        XCTAssertEqual(AppVersionInfo.buildNumber(from: dictionary), "1")
        XCTAssertEqual(
            AppVersionInfo.displayString(
                version: AppVersionInfo.marketingVersion(from: dictionary),
                build: AppVersionInfo.buildNumber(from: dictionary)
            ),
            "Pocketshell v0.5.0 (Build 1)"
        )
    }

    func testMalformedValuesFallBackCleanly() {
        let dictionary: [String: Any] = [
            "CFBundleShortVersionString": "",
            "CFBundleVersion": 123
        ]
        XCTAssertEqual(AppVersionInfo.marketingVersion(from: dictionary), "0.5.0")
        XCTAssertEqual(AppVersionInfo.buildNumber(from: dictionary), "")
    }

    func testCurrentDisplayStringFromBundleMainKeepsCleanFormat() {
        let display = AppVersionInfo.currentDisplayString()
        XCTAssertTrue(display.hasPrefix("Pocketshell v"), "Unexpected display: \(display)")

        let expectedVersion = AppVersionInfo.marketingVersion(in: .main)
        let expectedBuild = AppVersionInfo.buildNumber(in: .main)
        XCTAssertEqual(
            display,
            AppVersionInfo.displayString(version: expectedVersion, build: expectedBuild)
        )
    }
}

@MainActor
final class SettingsViewVersionFooterTests: XCTestCase {
    func testSettingsViewHostsSuccessfully() {
        var settings = PocketshellSettingsModel()
        let binding = Binding(
            get: { settings },
            set: { settings = $0 }
        )
        let view = SettingsView(settings: binding)
        let controller = UIHostingController(rootView: view)
        XCTAssertNotNil(controller.view)

        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        let fitting = controller.view.sizeThatFits(
            in: CGSize(width: 390, height: UIView.layoutFittingExpandedSize.height)
        )
        XCTAssertGreaterThan(fitting.height, 0)

        controller.view.removeFromSuperview()
    }
}
