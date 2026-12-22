//
//  RecordingToolbarDevicePopover.swift
//  Snapzy
//
//  Control Center-style popover shared by the recording toolbar's camera and microphone tiles:
//  an on/off switch, the device list, then optional settings
//
//  Nothing in here uses `.glassEffect`: the system popover is already Liquid Glass on macOS 26+
//  (vibrancy on 13–15), so rows and segments only draw vibrant fills on top of it.
//

import AVFoundation
import Combine
import SwiftUI

struct RecordingToolbarDeviceItem: Identifiable, Equatable {
  let id: String
  let title: String
  var subtitle: String? = nil
  let systemImage: String
}

struct RecordingToolbarDevicePopover<Settings: View>: View {
  let title: String
  let isOn: Bool
  let selectedDeviceID: String
  let loadDevices: () -> [RecordingToolbarDeviceItem]
  let onToggle: (Bool) -> Void
  let onSelect: (String) -> Void
  @ViewBuilder let settings: () -> Settings

  @State private var devices: [RecordingToolbarDeviceItem] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(title)
          .font(.system(size: 13, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Toggle(title, isOn: Binding(get: { isOn }, set: onToggle))
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.small)
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 6)

      ForEach(devices) { device in
        RecordingToolbarDeviceRow(device: device, isSelected: isOn && device.id == selectedDeviceID) {
          onSelect(device.id)
        }
      }

      settings()
    }
    .padding(12)
    .frame(width: 292)
    .onAppear { devices = loadDevices() }
    .onReceive(Self.deviceChanges) { _ in
      CaptureDeviceListCache.invalidate()
      devices = loadDevices()
    }
  }

  private static var deviceChanges: some Publisher<Notification, Never> {
    let center = NotificationCenter.default
    return center.publisher(for: AVCaptureDevice.wasConnectedNotification)
      .merge(with: center.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
      .receive(on: DispatchQueue.main)
  }
}

// MARK: - Device Row

private struct RecordingToolbarDeviceRow: View {
  let device: RecordingToolbarDeviceItem
  let isSelected: Bool
  let action: () -> Void

  @State private var isHovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: device.systemImage)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(isSelected ? AnyShapeStyle(LiquidGlassTokens.inkOnAccent) : AnyShapeStyle(.primary))
          .frame(width: 26, height: 26)
          .background(Circle().fill(isSelected ? Color.accentColor : Color.primary.opacity(0.1)))

        VStack(alignment: .leading, spacing: 1) {
          Text(device.title)
            .font(.system(size: 12.5))
          if let subtitle = device.subtitle {
            Text(subtitle)
              .font(.system(size: 10.5))
              .foregroundStyle(.secondary)
          }
        }
        .lineLimit(1)
        .truncationMode(.middle)

        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .recordingToolbarHoverPlate(shape: Radius.controlRect(forHeight: 34), isVisible: isHovered)
      .animation(reduceMotion ? nil : LiquidGlassTokens.settleSpring, value: isSelected)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(device.title)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

// MARK: - Segments

/// Segmented picker with a sliding thumb. Not `LiquidGlassSegmentedControl`: that one is glass,
/// which must not be nested in the glass popover or dimmed when the device is off.
struct RecordingToolbarPopoverSegments<Item: Hashable, Label: View>: View {
  let items: [Item]
  let selection: Item
  let onSelect: (Item) -> Void
  @ViewBuilder let label: (Item) -> Label

  @Namespace private var namespace
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 0) {
      ForEach(items, id: \.self) { item in
        let isSelected = item == selection
        Button {
          onSelect(item)
        } label: {
          label(item)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(isSelected ? .primary : .secondary)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(height: 22)
            .background {
              if isSelected {
                Capsule(style: .continuous)
                  .fill(colorScheme == .dark ? Color.white.opacity(0.2) : Color.white)
                  .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                  .matchedGeometryEffect(id: "thumb", in: namespace)
              }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .padding(2)
    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
    .fixedSize()
    .animation(reduceMotion ? nil : LiquidGlassTokens.settleSpring, value: selection)
  }
}
