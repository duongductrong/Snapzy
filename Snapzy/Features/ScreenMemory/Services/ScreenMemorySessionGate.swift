import Foundation

/// Admission is checked again at handoff: another capture can start while the
/// Screen Memory selection overlay is open.
@MainActor
struct ScreenMemorySessionGate {
  var isBusy: () -> Bool = {
    RecordingCoordinator.shared.isActive
      || ScreenRecordingManager.shared.isActive
      || ScrollingCaptureCoordinator.shared.isActive
      || ColorPickerController.shared.isActive
  }

  var onBlocked: () -> Void = {
    AppToastManager.shared.show(
      message: L10n.ScrollingCapture.toastSessionAlreadyActive,
      style: .warning,
      position: .bottomCenter
    )
  }

  @discardableResult
  func performIfAvailable(
    isOtherCaptureBusy: () -> Bool = { false },
    _ action: () -> Void
  ) -> Bool {
    guard !isBusy(), !isOtherCaptureBusy() else {
      onBlocked()
      return false
    }
    action()
    return true
  }
}
