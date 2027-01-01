//
//  PreferencesAboutSettingsView.swift
//  Snapzy
//
//  Redesigned About tab following clean, card-based Hand Mirror aesthetic.
//

import AppKit
import SwiftUI

struct AboutSettingsView: View {
  @Environment(\.usesWorkspaceLayout) private var modern
  @State private var showCredits = false
  @AppStorage(PreferencesKeys.updateChannel) private var updateChannel: String = UpdateChannel.stable.rawValue

  private var appVersion: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    return "Snapzy \(version) (\(build))"
  }

  @StateObject private var updatesViewModel = CheckForUpdatesViewModel(updater: UpdaterManager.shared.updater)
  @State private var isContributorsExpanded: Bool = false

  var body: some View {
    if modern { workspace } else { classic }
  }

  private var workspace: some View {
    Form {
      Section {
        VStack(spacing: 5) {
          PreferencesAppIconImage(size: 68)
          Text(verbatim: "Snapzy").font(.system(size: 22, weight: .bold))
          Text(L10n.SettingsLayout.aboutText).foregroundStyle(.secondary)
          Text(appVersion).font(.body.weight(.semibold)).textSelection(.enabled)
            .padding(.top, 5)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
      }
      .listRowBackground(Color.clear)

      Section(L10n.PreferencesGeneral.updatesSection) {
        SettingRow(
          title: L10n.PreferencesAbout.updateChannelTitle,
          description: L10n.PreferencesAbout.updateChannelDescription,
          descriptionStyle: .subtitle
        ) {
          Picker(L10n.PreferencesAbout.updateChannelTitle, selection: Binding(
            get: { updateChannel },
            set: { channel in
              guard updateChannel != channel else { return }
              updateChannel = channel
              SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
              UpdaterManager.shared.checkForUpdates()
            }
          )) {
            Text(L10n.PreferencesAbout.updateChannelStable).tag(UpdateChannel.stable.rawValue)
            Text(L10n.PreferencesAbout.updateChannelBeta).tag(UpdateChannel.beta.rawValue)
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .fixedSize()
        }
        if updateChannel == UpdateChannel.beta.rawValue {
          Label(L10n.PreferencesAbout.updateChannelBetaWarning, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
        }
        PreferencesUpdateToggles(updater: UpdaterManager.shared.updater)
        SettingRow(
          title: L10n.PreferencesGeneral.lastCheckedTitle,
          description: updatesViewModel.lastUpdateCheckDate?.formatted(date: .abbreviated, time: .shortened)
            ?? L10n.PreferencesGeneral.never,
          descriptionStyle: .subtitle
        ) {
          CheckForUpdatesView(viewModel: updatesViewModel) {
            Text(L10n.PreferencesAbout.checkForUpdates)
          }
        }
      }

      Section(PreferencesTab.about.title) {
        SettingRow(title: L10n.PreferencesAbout.madeBy, description: nil) { authorLink }
        SettingRow(title: L10n.SettingsLayout.contributors, description: nil) {
          Button(L10n.PreferencesAbout.specialThanks) { showCredits.toggle() }
            .buttonStyle(.link)
            .popover(isPresented: $showCredits) {
              ScrollView {
                VStack(alignment: .trailing, spacing: 14) {
                  specialThanksContent
                  Link(L10n.PreferencesAbout.viewAllContributors,
                       destination: URL(string: "https://github.com/duongductrong/Snapzy/graphs/contributors")!)
                }.padding()
              }
              .frame(width: 350, height: isContributorsExpanded ? 320 : 190)
            }
        }
        SettingRow(title: L10n.PreferencesAbout.support, description: nil) {
          PreferencesFlowLayout(horizontalSpacing: 14, verticalSpacing: 6, alignment: .trailing) {
            supportLinks
          }
        }
      }
    }
    .formStyle(.grouped)
  }

  private var classic: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 20) {
          // Hero Icon & Title
          heroSection

          // Card 1: Attribution & Special thanks
          attributionCard

          // Card 2: Updates & Support
          versionAndSupportCard

          Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
        .padding(.horizontal, 28)
        .padding(.top, 28)
        .padding(.bottom, 28)
      }
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        CheckForUpdatesView(viewModel: updatesViewModel) {
          Label(L10n.PreferencesAbout.checkForUpdates, systemImage: "arrow.down.to.line")
            .labelStyle(.titleAndIcon)
            // Match the toolbar's own text size; a smaller glyph keeps the icon from outweighing the title.
            .font(.system(size: 12, weight: .medium))
            .imageScale(.small)
            .padding(.horizontal, 6)
        }
        // Native prominent style: the toolbar tints its own capsule instead of nesting a second one.
        .buttonStyle(.borderedProminent)
        .help(updatesViewModel.lastUpdateCheckDate
          .map { "\(L10n.PreferencesAbout.checkedLabel): \($0.formatted(date: .abbreviated, time: .shortened))" } ??
          L10n.PreferencesAbout.checkForUpdates)
      }
    }
  }

  // MARK: - Hero Section

  private var heroSection: some View {
    VStack(spacing: 10) {
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: 96, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)) // radius-lint:allow — clips the app icon bitmap; matches the icon's own corner
        .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 6)
        .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: 1)

      VStack(spacing: 3) {
        Text(verbatim: "Snapzy")
          .font(.system(size: 24, weight: .bold, design: .rounded))
          .foregroundStyle(Color.primary)

        Text(L10n.PreferencesAbout.appSubtitle)
          .font(.subheadline)
          .foregroundStyle(Color.secondary)
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .frame(maxWidth: 420)
      }

      versionStatusLabel
        .padding(.top, 6)
    }
    .padding(.bottom, 4)
  }

  private var versionStatusLabel: some View {
    HStack(spacing: 6) {
      Text(appVersion)
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(Color.secondary)

      if let lastCheck = updatesViewModel.lastUpdateCheckDate {
        Text("•")
          .font(.system(size: 10))
          .foregroundStyle(Color.secondary.opacity(0.5))

        HStack(spacing: 3) {
          Text(L10n.PreferencesAbout.checkedLabel)
          Text(lastCheck, style: .relative)
        }
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(Color.secondary)
      }
    }
  }

  // MARK: - Card 1: Attribution & Special Thanks

  private var attributionCard: some View {
    VStack(spacing: 0) {
      // Made by
      HStack(alignment: .center) {
        Text(L10n.PreferencesAbout.madeBy)
          .font(.system(size: 13, weight: .regular))
          .foregroundStyle(Color.primary)

        Spacer()

        authorLink
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)

      divider

      // Special thanks
      HStack(alignment: .top) {
        HStack(spacing: 4) {
          Text(L10n.PreferencesAbout.specialThanks)
            .font(.system(size: 13, weight: .regular))
            .foregroundStyle(Color.primary)

          Link(destination: URL(string: "https://github.com/duongductrong/Snapzy/graphs/contributors")!) {
            Image(systemName: "arrow.up.right")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(Color.secondary)
          }
          .buttonStyle(.plain)
          .help(L10n.PreferencesAbout.viewAllContributors)
        }

        Spacer(minLength: 20)

        specialThanksContent
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    }
    .cardContainer(maxWidth: 480)
  }

  // MARK: - Card 2: Version & Support

  private var versionAndSupportCard: some View {
    VStack(spacing: 0) {
      // Update Channel
      HStack(alignment: .center) {
        Text(L10n.PreferencesAbout.updateChannelTitle)
          .font(.system(size: 13, weight: .regular))
          .foregroundStyle(Color.primary)

        Spacer()

        Picker("", selection: $updateChannel) {
          Text(L10n.PreferencesAbout.updateChannelStable).tag(UpdateChannel.stable.rawValue)
          Text(L10n.PreferencesAbout.updateChannelBeta).tag(UpdateChannel.beta.rawValue)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .controlSize(.regular)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)

      if updateChannel == UpdateChannel.beta.rawValue {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundColor(.orange)
          Text(L10n.PreferencesAbout.updateChannelBetaWarning)
            .font(.caption)
            .foregroundColor(.orange)
            .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
      }

      divider

      // Support & Links
      HStack(alignment: .top) {
        Text(L10n.PreferencesAbout.support)
          .font(.system(size: 13, weight: .regular))
          .foregroundStyle(Color.primary)

        Spacer(minLength: 20)

        VStack(alignment: .trailing, spacing: 8) {
          supportLinks
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    }
    .cardContainer(maxWidth: 480)
    .onChange(of: updateChannel) { _ in
      SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
      UpdaterManager.shared.checkForUpdates()
    }
  }

  private var authorLink: some View {
    Link(destination: URL(string: "https://github.com/duongductrong")!) {
      Text("Trong Duong")
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color.primary)
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private var supportLinks: some View {
    supportLink(title: L10n.PreferencesAbout.website, url: "https://snapzy.app")
    supportLink(title: L10n.PreferencesAbout.github, url: "https://github.com/duongductrong/Snapzy")
    supportLink(title: L10n.PreferencesAbout.reportBug, url: "https://github.com/duongductrong/Snapzy/issues")
    supportLink(title: L10n.PreferencesAbout.discordCommunity, url: "https://discord.gg/xkWDAuJkZu")
    supportLink(
      title: "\(L10n.PreferencesAbout.supportTitle) ❤️",
      url: "https://github.com/sponsors/duongductrong",
      isHighlighted: true
    )
  }

  // MARK: - Helpers

  private var divider: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.08))
      .frame(height: 0.5)
      .padding(.horizontal, 12)
  }

  private func supportLink(title: String, url: String, isHighlighted: Bool = false) -> some View {
    Link(destination: URL(string: url)!) {
      HStack(spacing: 4) {
        Text(title)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(isHighlighted ? Color.red.opacity(0.9) : Color.accentColor)

        Image(systemName: "arrow.up.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(isHighlighted ? Color.red.opacity(0.8) : Color.accentColor.opacity(0.8))
      }
    }
    .buttonStyle(.plain)
  }

  // MARK: - Special Thanks Content

  @ViewBuilder
  private var specialThanksContent: some View {
    if isContributorsExpanded {
      VStack(alignment: .trailing, spacing: 8) {
        PreferencesFlowLayout(horizontalSpacing: 4, verticalSpacing: 4, alignment: .trailing) {
          ForEach(Array(AboutContributor.all.enumerated()), id: \.element.id) { index, contributor in
            contributorLink(
              contributor: contributor,
              suffix: index < AboutContributor.all.count - 1 ? "," : ""
            )
          }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)

        Button {
          withAnimation(.easeInOut(duration: 0.2)) {
            isContributorsExpanded = false
          }
        } label: {
          HStack(spacing: 3) {
            Text(L10n.PreferencesAbout.seeLess)
              .font(.system(size: 11, weight: .medium))
            Image(systemName: "chevron.up")
              .font(.system(size: 9, weight: .semibold))
          }
          .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(ActionLinkButtonStyle())
      }
    } else {
      VStack(alignment: .trailing, spacing: 3) {
        ForEach(AboutContributor.featured) { contributor in
          contributorLink(contributor: contributor, suffix: ",")
        }

        Text(L10n.PreferencesAbout.allContributors)
          .font(.system(size: 12, weight: .regular))
          .foregroundStyle(Color.secondary)

        Button {
          withAnimation(.easeInOut(duration: 0.2)) {
            isContributorsExpanded = true
          }
        } label: {
          HStack(spacing: 3) {
            Text(L10n.PreferencesAbout.seeMore)
              .font(.system(size: 11, weight: .medium))
            Image(systemName: "chevron.down")
              .font(.system(size: 9, weight: .semibold))
          }
          .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(ActionLinkButtonStyle())
        .padding(.top, 2)
      }
    }
  }

  private func contributorLink(contributor: AboutContributor, suffix: String = "") -> some View {
    Link(destination: contributor.profileURL) {
      Text(contributor.name + suffix)
        .font(.system(size: 12, weight: .regular))
    }
    .buttonStyle(ContributorLinkButtonStyle())
    .help(contributor.profileURL.absoluteString)
  }
}

// MARK: - Button Styles

private struct ContributorLinkButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(isHovered ? Color.primary : Color.secondary)
      .underline(isHovered)
      .opacity(configuration.isPressed ? 0.7 : 1.0)
      .onHover { hovering in
        isHovered = hovering
      }
  }
}

private struct ActionLinkButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.6 : (isHovered ? 0.8 : 1.0))
      .underline(isHovered)
      .onHover { hovering in
        isHovered = hovering
      }
  }
}

private extension View {
  func cardContainer(maxWidth: CGFloat) -> some View {
    background {
      Radius.rect(Radius.card)
        .fill(Color.primary.opacity(0.04))
    }
    .clipShape(Radius.rect(Radius.card))
    .frame(maxWidth: maxWidth)
  }
}

#Preview {
  AboutSettingsView()
    .frame(width: 700, height: 600)
}
