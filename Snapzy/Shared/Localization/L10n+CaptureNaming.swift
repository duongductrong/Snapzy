//
//  L10n+CaptureNaming.swift
//  Snapzy
//

import Foundation

extension L10n {
  enum CaptureNaming {
    static let format = string(
      "preferences-capture.filename.format",
      defaultValue: "File name format",
      comment: "Shared filename format for screenshots and recordings"
    )
    static let separateRecording = string(
      "preferences-capture.filename.separate-recording",
      defaultValue: "Use a separate format for recordings",
      comment: "Checkbox that enables the recording filename override"
    )
    static let year = string(
      "preferences-capture.filename.year",
      defaultValue: "Year",
      comment: "Label for the {year} field in the capture filename editor"
    )
    static let yearShort = string(
      "preferences-capture.filename.year-short",
      defaultValue: "Short year",
      comment: "Label for the {yearShort} field in the capture filename editor"
    )
    static let month = string(
      "preferences-capture.filename.month",
      defaultValue: "Month",
      comment: "Label for the {month} field in the capture filename editor"
    )
    static let monthName = string(
      "preferences-capture.filename.month-name",
      defaultValue: "Month name",
      comment: "Label for the {monthName} field in the capture filename editor"
    )
    static let monthShort = string(
      "preferences-capture.filename.month-short",
      defaultValue: "Short month",
      comment: "Label for the {monthShort} field in the capture filename editor"
    )
    static let day = string(
      "preferences-capture.filename.day",
      defaultValue: "Day",
      comment: "Label for the {day} field in the capture filename editor"
    )
    static let weekday = string(
      "preferences-capture.filename.weekday",
      defaultValue: "Weekday",
      comment: "Label for the {weekday} field in the capture filename editor"
    )
    static let hour = string(
      "preferences-capture.filename.hour",
      defaultValue: "Hour",
      comment: "Label for the {hour} field in the capture filename editor"
    )
    static let minute = string(
      "preferences-capture.filename.minute",
      defaultValue: "Minute",
      comment: "Label for the {minute} field in the capture filename editor"
    )
    static let second = string(
      "preferences-capture.filename.second",
      defaultValue: "Second",
      comment: "Label for the {second} field in the capture filename editor"
    )
    static let ms = string(
      "preferences-capture.filename.ms",
      defaultValue: "Milliseconds",
      comment: "Label for the {ms} field in the capture filename editor"
    )
    static let ampm = string(
      "preferences-capture.filename.ampm",
      defaultValue: "AM/PM",
      comment: "Label for the {ampm} field in the capture filename editor"
    )
    static let time = string(
      "preferences-capture.filename.time",
      defaultValue: "Time",
      comment: "Label for the {time} field in the capture filename editor"
    )
    static let timestamp = string(
      "preferences-capture.filename.timestamp",
      defaultValue: "Unix time",
      comment: "Label for the {timestamp} field in the capture filename editor"
    )
    static let type = string(
      "preferences-capture.filename.type",
      defaultValue: "Capture type",
      comment: "Label for the {type} field in the capture filename editor"
    )
    static let appName = string(
      "preferences-capture.filename.app-name",
      defaultValue: "App name",
      comment: "Label for the {appName} field in the capture filename editor"
    )
    static let windowTitle = string(
      "preferences-capture.filename.window-title",
      defaultValue: "Window title",
      comment: "Label for the {windowTitle} field in the capture filename editor"
    )
    static let random = string(
      "preferences-capture.filename.random",
      defaultValue: "Random text",
      comment: "Label for the {random} field in the capture filename editor"
    )
    static let counter = string(
      "preferences-capture.filename.counter",
      defaultValue: "Counter",
      comment: "Label for the {counter} field in the capture filename editor"
    )
    static let date = string(
      "preferences-capture.filename.date",
      defaultValue: "Date",
      comment: "Label for the {date} field in the capture filename editor"
    )
    static let datetime = string(
      "preferences-capture.filename.datetime",
      defaultValue: "Date and time",
      comment: "Label for the {datetime} field in the capture filename editor"
    )
    static let customize = string(
      "preferences-capture.filename.customize",
      defaultValue: "Customize…",
      comment: "Opens the editor for the selected filename format"
    )
    static let hint = string(
      "preferences-capture.filename.hint",
      defaultValue: "Type text, click a field to insert it, or drag it into place. Use / for subfolders.",
      comment: "Instructions above the filename template field"
    )
    static let utc = string(
      "preferences-capture.filename.utc",
      defaultValue: "Use UTC time",
      comment: "Use UTC for the date and time in filenames"
    )
    static let removeInvalid = string(
      "preferences-capture.filename.remove-invalid",
      defaultValue: "Remove invalid characters instead of replacing them with _",
      comment: "Checkbox for removing invalid filename characters instead of replacing them"
    )
  }
}
