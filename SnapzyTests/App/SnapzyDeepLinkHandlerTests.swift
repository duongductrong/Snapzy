//
//  SnapzyDeepLinkHandlerTests.swift
//  SnapzyTests
//
//  Unit tests for snapzy:// automation URL parsing.
//

import XCTest
@testable import Snapzy

final class SnapzyDeepLinkHandlerTests: XCTestCase {

  /// The menu URL must select the menu action even when recording controls share the status button.
  func testCanonicalRoutesParseExpectedActions() throws {
    let cases: [(String, SnapzyDeepLinkAction)] = [
      ("snapzy://capture/fullscreen", .captureFullscreen),
      ("snapzy://capture/area", .captureArea),
      ("snapzy://capture/repeat-area", .captureRepeatArea),
      ("snapzy://capture/delayed", .captureDelayed),
      ("snapzy://capture/delayed-fullscreen", .captureDelayedFullscreen),
      ("snapzy://capture/application", .captureApplication),
      ("snapzy://capture/area-annotate", .captureAreaAnnotate),
      ("snapzy://capture/scrolling", .captureScrolling),
      ("snapzy://capture/ocr", .captureOCR),
      ("snapzy://capture/translate", .captureTranslate),
      ("snapzy://capture/smart-element", .captureSmartElement),
      ("snapzy://capture/object-cutout", .captureObjectCutout),
      ("snapzy://record/screen", .recordScreen),
      ("snapzy://record/application", .recordApplication),
      ("snapzy://open/annotate", .openAnnotate),
      ("snapzy://open/combine", .openCombine([])),
      ("snapzy://open/video-editor", .openVideoEditor),
      ("snapzy://open/cloud-uploads", .openCloudUploads),
      ("snapzy://open/history", .openHistory),
      ("snapzy://tools/pick-color", .pickColor),
      ("snapzy://pick-color", .pickColor),
      ("snapzy://color-picker", .pickColor),
      ("snapzy://tools/measure", .measureScreen),
      ("snapzy://tools/ruler", .measureScreen),
      ("snapzy://screen-ruler", .measureScreen),
      ("snapzy://show/shortcuts", .showShortcuts),
      ("snapzy://menu", .showMenu),
      ("snapzy://settings", .openSettings(nil)),
    ]

    for (urlString, expectedAction) in cases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), expectedAction, urlString)
    }
  }

  func testDelayedFullscreenAliasesParseExpectedAction() throws {
    let aliases = [
      "snapzy://delayed-fullscreen",
      "snapzy://capture-delayed-fullscreen",
      "snapzy://screenshot/delayed-fullscreen",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), .captureDelayedFullscreen, urlString)
    }
  }

  func testDelayedCaptureModeQuerySelectsFullscreen() throws {
    let fullscreen = try XCTUnwrap(URL(string: "snapzy://capture/delayed?mode=fullscreen"))
    XCTAssertEqual(SnapzyDeepLinkAction(url: fullscreen), .captureDelayedFullscreen)

    let area = try XCTUnwrap(URL(string: "snapzy://capture/delayed?mode=area"))
    XCTAssertEqual(SnapzyDeepLinkAction(url: area), .captureDelayed)

    let uppercase = try XCTUnwrap(URL(string: "snapzy://screenshot/delayed?mode=FULLSCREEN"))
    XCTAssertEqual(SnapzyDeepLinkAction(url: uppercase), .captureDelayedFullscreen)
  }

  func testRepeatAreaAliasesParseExpectedAction() throws {
    let aliases = [
      "snapzy://repeat-area",
      "snapzy://capture-repeat-area",
      "snapzy://screenshot/repeat-area",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), .captureRepeatArea, urlString)
    }
  }

  func testCombineAliasesParseExpectedAction() throws {
    let aliases = [
      "snapzy://combine",
      "snapzy://combine-images",
      "snapzy://open-combine",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), .openCombine([]), urlString)
    }
  }

  func testCombineRouteParsesRepeatedFileParameters() throws {
    var components = try XCTUnwrap(URLComponents(string: "snapzy://open/combine"))
    components.queryItems = [
      URLQueryItem(name: "file", value: "/tmp/first image.png"),
      URLQueryItem(name: "file", value: "file:///tmp/second.jpg"),
      URLQueryItem(name: "ignored", value: "/tmp/not-used.png"),
    ]

    let url = try XCTUnwrap(components.url)
    XCTAssertEqual(
      SnapzyDeepLinkAction(url: url),
      .openCombine([
        URL(fileURLWithPath: "/tmp/first image.png"),
        URL(fileURLWithPath: "/tmp/second.jpg"),
      ])
    )
  }

  func testApplicationCaptureAliasesParseExpectedAction() throws {
    let aliases = [
      "snapzy://capture/window",
      "snapzy://application-capture",
      "snapzy://window-capture",
      "snapzy://screenshot/window",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), .captureApplication, urlString)
    }
  }

  func testApplicationRecordingAliasesParseExpectedAction() throws {
    let aliases = [
      "snapzy://record/window",
      "snapzy://application-recording",
      "snapzy://window-recording",
      "snapzy://recording/window",
    ]

    for urlString in aliases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), .recordApplication, urlString)
    }
  }

  func testSettingsTabRoutesParseExpectedTabs() throws {
    let cases: [(String, PreferencesTab)] = [
      ("general", .general),
      ("menubar", .menuBar),
      ("menu-bar", .menuBar),
      ("capture", .capture),
      ("annotate", .annotate),
      ("quick-access", .quickAccess),
      ("history", .history),
      ("shortcuts", .shortcuts),
      ("permissions", .permissions),
      ("cloud", .cloud),
      ("command-line", .commandLine),
      ("cli", .commandLine),
      ("advanced", .advanced),
      ("about", .about),
    ]

    for (tabName, expectedTab) in cases {
      let queryURL = try XCTUnwrap(URL(string: "snapzy://settings?tab=\(tabName)"))
      XCTAssertEqual(SnapzyDeepLinkAction(url: queryURL), .openSettings(expectedTab), tabName)

      let pathURL = try XCTUnwrap(URL(string: "snapzy://settings/\(tabName)"))
      XCTAssertEqual(SnapzyDeepLinkAction(url: pathURL), .openSettings(expectedTab), tabName)
    }
  }

  func testAutomationRunRoutesParseReference() throws {
    let id = UUID()
    let cases: [(String, SnapzyDeepLinkAction)] = [
      ("snapzy://automation/run?id=\(id.uuidString)", .runAutomation(.id(id))),
      ("snapzy://automations/run?id=\(id.uuidString.lowercased())", .runAutomation(.id(id))),
      ("snapzy://workflow/run?name=Cloud%20Share", .runAutomation(.name("Cloud Share"))),
      ("snapzy://automation/run?id=\(id.uuidString)&name=Other", .runAutomation(.id(id))),
      ("snapzy://automation/run?name=Quick%20Copy&file=/etc/hosts", .runAutomation(.name("Quick Copy"))),
      ("snapzy://automations", .openSettings(.automations)),
    ]
    for (urlString, expected) in cases {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), expected, urlString)
    }

    let withFile = try XCTUnwrap(URL(string: "snapzy://automation/run?name=Quick&file=/etc/hosts"))
    XCTAssertTrue(SnapzyDeepLinkAction.hasFileParameter(withFile), "file= is detected so it can be logged and ignored")
    XCTAssertNil(SnapzyDeepLinkAction(url: try XCTUnwrap(URL(string: "snapzy://automation/run"))), "A reference is required")
  }

  func testUnsupportedRoutesReturnNil() throws {
    let urls = [
      "https://capture/area",
      "snapzy://",
      "snapzy://capture/unknown",
      "snapzy://record/stop",
      "snapzy://open/unknown",
    ]

    for urlString in urls {
      let url = try XCTUnwrap(URL(string: urlString))
      XCTAssertNil(SnapzyDeepLinkAction(url: url), urlString)
    }
  }

  func testDeepLinkHandlerChecksUrlSchemeEnabled() throws {
    let defaults = UserDefaults.standard
    let originalValue = defaults.object(forKey: PreferencesKeys.urlSchemeEnabled)
    defer {
      if let originalValue {
        defaults.set(originalValue, forKey: PreferencesKeys.urlSchemeEnabled)
      } else {
        defaults.removeObject(forKey: PreferencesKeys.urlSchemeEnabled)
      }
    }

    defaults.set(false, forKey: PreferencesKeys.urlSchemeEnabled)
    let viewModel = ScreenCaptureViewModel()
    let handler = SnapzyDeepLinkHandler(screenCaptureViewModel: viewModel)
    let url = try XCTUnwrap(URL(string: "snapzy://capture/fullscreen"))
    handler.handle(url)
  }
}
