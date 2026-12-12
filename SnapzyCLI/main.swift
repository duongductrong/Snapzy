//
//  main.swift
//  snapzy
//
//  The `snapzy` command line tool, embedded at Snapzy.app/Contents/Helpers.
//  All commands live in Packages/SnapzyCLIKit (SnapzyCLICore).
//

import Foundation
import SnapzyCLICore

// Snapzy.app's private OCR mode; handled before ArgumentParser so it stays out of
// `snapzy help` and never touches the socket or launches the app.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == FastTextRecognitionHelper.argument {
  exit(FastTextRecognitionHelper.run(settingsJSON: CommandLine.arguments[2]))
}

await SnapzyCommand.execute()
