//
//  L10n+LaunchRecovery.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum LaunchRecovery {
    static let migration = string(
      "launch-recovery.migration",
      defaultValue: "Snapzy couldn’t move your existing data.",
      comment: "Alert when data could not leave the app sandbox"
    )
    static let migrationReason = string(
      "launch-recovery.migration-reason",
      defaultValue: "This version needs to move your data out of the old sandbox. Snapzy hasn’t opened a new database or replaced any data.",
      comment: "Explain why the original data is still safe"
    )
    static let migrationOptions = string(
      "launch-recovery.migration-options",
      defaultValue: "Try again if the problem is temporary. Starting fresh uses the default settings and keeps your old data in the sandbox.",
      comment: "Explain the two recovery choices"
    )
    static let retry = string(
      "launch-recovery.retry",
      defaultValue: "Try Again",
      comment: "Retry moving existing data"
    )
    static let fresh = string(
      "launch-recovery.fresh",
      defaultValue: "Start Fresh",
      comment: "Confirm starting with default settings"
    )
    static let freshTitle = string(
      "launch-recovery.fresh-title",
      defaultValue: "Start without your old data?",
      comment: "Confirmation title before skipping data migration"
    )
    static let freshDetails = string(
      "launch-recovery.fresh-details",
      defaultValue: "Snapzy will use default settings and an empty capture history. Your old data will stay in this folder.",
      comment: "The path to the sandbox appears on the next line"
    )
    static let retryFailed = string(
      "launch-recovery.retry-failed",
      defaultValue: "The last attempt also failed. You can start fresh if this keeps happening.",
      comment: "The retry failed too"
    )
    static let skipFailed = string(
      "launch-recovery.skip-failed",
      defaultValue: "Snapzy couldn’t save your choice to skip the transfer.",
      comment: "The user opted out of migration but the preference could not be saved"
    )
    static let database = string(
      "launch-recovery.database",
      defaultValue: "Snapzy couldn’t open its database.",
      comment: "Database recovery alert title"
    )
    static let databaseReason = string(
      "launch-recovery.database-reason",
      defaultValue: "Snapzy needs this database for your capture history and cloud upload records.",
      comment: "Explain what is stored in the database shown below"
    )
    static let databaseOptions = string(
      "launch-recovery.database-options",
      defaultValue: "Try a repair first. Resetting moves the existing files to a recovery folder and creates an empty database.",
      comment: "Explain repair and reset before the user chooses one"
    )
    static let repair = string(
      "launch-recovery.repair",
      defaultValue: "Try Repair",
      comment: "Attempt to recover the existing database"
    )
    static let reset = string(
      "launch-recovery.reset",
      defaultValue: "Reset Database",
      comment: "Confirm moving the old database aside and starting over"
    )
    static let resetTitle = string(
      "launch-recovery.reset-title",
      defaultValue: "Reset the Snapzy database?",
      comment: "Database reset confirmation title"
    )
    static let resetDetails = string(
      "launch-recovery.reset-details",
      defaultValue: "Snapzy will move the database files to a recovery folder and create an empty database. This clears the capture and cloud upload histories in Snapzy. Your local captures and files in the cloud will be kept.",
      comment: "Explain the impact of a reset and which files are kept"
    )
    static let repairFailed = string(
      "launch-recovery.repair-failed",
      defaultValue: "Repair failed. Back up the current files before resetting the database, or quit Snapzy.",
      comment: "Repair failed before the user can choose to reset"
    )
    static let resetMoved = string(
      "launch-recovery.reset-moved",
      defaultValue: "Snapzy moved the old files but couldn’t create a new database.",
      comment: "Reset failed after the old files had already moved"
    )
    static let resetFailed = string(
      "launch-recovery.reset-failed",
      defaultValue: "The reset failed before Snapzy could create a new database.",
      comment: "Reset failed before a new database was created"
    )
  }
}
