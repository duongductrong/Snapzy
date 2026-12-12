//
//  VideoEditorOFLFontCatalog.swift
//  Snapzy
//
//  Curated, opt-in SIL Open Font License 1.1 font families. Snapzy bundles none of
//  these files: each is fetched only after the user confirms, from one pinned
//  `google/fonts` commit, and must match the SHA-256 digests below byte for byte.
//

import Foundation

nonisolated struct VideoEditorCatalogFontAsset: Equatable, Sendable {
  /// Relative path under `VideoEditorFontManager.pinnedGoogleFontsBaseURL` (URL-escaped).
  let relativePath: String
  /// Local filename stored inside `<storageRoot>/<family.id>/`.
  let fileName: String
  /// Expected lowercase 64-character hex SHA-256 digest verified before writing to disk.
  let sha256: String

  var downloadURL: URL? {
    URL(string: VideoEditorFontManager.pinnedGoogleFontsBaseURL + relativePath)
  }
}

nonisolated struct VideoEditorCatalogFontFamily: Identifiable, Equatable, Sendable {
  let id: String
  let displayName: String
  let categoryLabel: String
  let files: [VideoEditorCatalogFontAsset]
  let licenseAsset: VideoEditorCatalogFontAsset
}

extension VideoEditorFontManager {
  /// Immutable commit SHA in `google/fonts` from which opt-in OFL fonts and `OFL.txt` licenses are fetched.
  nonisolated static let pinnedGoogleFontsCommit = "5026800714d07231937d92eb4cceabf06e05d74e"
  /// The only host catalog downloads (and their redirects) may reach.
  nonisolated static let pinnedGoogleFontsHost = "raw.githubusercontent.com"
  nonisolated static let pinnedGoogleFontsBaseURL =
    "https://\(pinnedGoogleFontsHost)/google/fonts/\(pinnedGoogleFontsCommit)/ofl/"

  /// Hard 5 MB per-asset download cap enforced both on `Content-Length` and mid-stream.
  nonisolated static let maxDownloadAssetBytes = 5_242_880

  /// Curated SIL Open Font License 1.1 catalog with pinned SHA-256 digests for every font binary and `OFL.txt`.
  nonisolated static let curatedCatalog: [VideoEditorCatalogFontFamily] = [
    VideoEditorCatalogFontFamily(
      id: "montserrat",
      displayName: "Montserrat",
      categoryLabel: "Geometric Sans",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "montserrat/Montserrat%5Bwght%5D.ttf",
          fileName: "Montserrat[wght].ttf",
          sha256: "0f7b311b2f3279e4eef9b2f968bcdbab6e28f4daeb1f049f4f278a902bcd82f7"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "montserrat/Montserrat-Italic%5Bwght%5D.ttf",
          fileName: "Montserrat-Italic[wght].ttf",
          sha256: "51607f316bc020e59f03cbf51543eecffbea501c0b31d73e5b82927c5cca442c"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "montserrat/OFL.txt",
        fileName: "OFL.txt",
        sha256: "8b7141c03fa4f8d44e6345d5d4931709290f0f67875e452e95ac1fd3a027802e"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "be-vietnam-pro",
      displayName: "Be Vietnam Pro",
      categoryLabel: "Editorial Sans",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-Regular.ttf",
          fileName: "BeVietnamPro-Regular.ttf",
          sha256: "cd1ef6e9d7db28ad5cdb88a65ccbe693870e60d340b791f349d248342b4fe4c3"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-SemiBold.ttf",
          fileName: "BeVietnamPro-SemiBold.ttf",
          sha256: "bd8e27eb02720b9d91e59e4f10a90878643219f25ce6a8d9a4f06a8a88d3bb71"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-Bold.ttf",
          fileName: "BeVietnamPro-Bold.ttf",
          sha256: "7f738fe5c43c8872807b20e2d30d42163618de8a4daf7f48a939adac32c16847"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-ExtraBold.ttf",
          fileName: "BeVietnamPro-ExtraBold.ttf",
          sha256: "44dbfa01553d227bec76ba6446c5618870a76a4a3297f41630dde859d0650d02"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-Black.ttf",
          fileName: "BeVietnamPro-Black.ttf",
          sha256: "dd0ec461782da7f4a58698b431a67c455ced7c09deb9c40d7b47e61975d3ffdb"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-Italic.ttf",
          fileName: "BeVietnamPro-Italic.ttf",
          sha256: "a33ebb3f68e0e260a7d3874d64259ad309971a2daf969e7ce5f444d70bce535f"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "bevietnampro/BeVietnamPro-BoldItalic.ttf",
          fileName: "BeVietnamPro-BoldItalic.ttf",
          sha256: "a2a65bdf9b251beb3d658ae691889d71ce63c0290940c87ca60b449ceb0bdaee"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "bevietnampro/OFL.txt",
        fileName: "OFL.txt",
        sha256: "6b7f8f73609a25ea78c891e34cf37b06f8a676b7ea986e941e43b009110f2a85"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "inter",
      displayName: "Inter",
      categoryLabel: "UI Neo-Grotesque",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "inter/Inter%5Bopsz,wght%5D.ttf",
          fileName: "Inter[opsz,wght].ttf",
          sha256: "29160a80ff49ddcab2c97711247e08b1fab27a484a329ce8b813d820dc559031"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "inter/Inter-Italic%5Bopsz,wght%5D.ttf",
          fileName: "Inter-Italic[opsz,wght].ttf",
          sha256: "acd98e64795781b2058f07b18475e0ecee2a0fe2b42a49e2f9e37d0d6bf66ce6"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "inter/OFL.txt",
        fileName: "OFL.txt",
        sha256: "5b9321a4298cfeb6b34354164a1c3afc3db114569984c502b9b35d988fd58c57"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "plus-jakarta-sans",
      displayName: "Plus Jakarta Sans",
      categoryLabel: "Modern Display",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "plusjakartasans/PlusJakartaSans%5Bwght%5D.ttf",
          fileName: "PlusJakartaSans[wght].ttf",
          sha256: "89b3fb38aa0d275d7a731d0d817a4f1622b316b4d7fbdedcf02ee9099ff68bc8"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "plusjakartasans/PlusJakartaSans-Italic%5Bwght%5D.ttf",
          fileName: "PlusJakartaSans-Italic[wght].ttf",
          sha256: "9529eb888668b6a3c6dd75b6341a2fc5263fb6c9e788822e6117c29dd9e8b115"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "plusjakartasans/OFL.txt",
        fileName: "OFL.txt",
        sha256: "995c7199cab65954f545996326755daee7b63cc6b42b06c13da1f9502ab08a99"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "playfair-display",
      displayName: "Playfair Display",
      categoryLabel: "High-Contrast Serif",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "playfairdisplay/PlayfairDisplay%5Bwght%5D.ttf",
          fileName: "PlayfairDisplay[wght].ttf",
          sha256: "c40f2293766a503bc70cce9e512ef844a4ccb7cbcde792fe2ea31d191917d8d6"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "playfairdisplay/PlayfairDisplay-Italic%5Bwght%5D.ttf",
          fileName: "PlayfairDisplay-Italic[wght].ttf",
          sha256: "a5e26dc5e2e77fb2803a0bf02fd4f81ee136ec8dea863ccdb0c59a263b21378b"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "playfairdisplay/OFL.txt",
        fileName: "OFL.txt",
        sha256: "566be814f8e96e93dfa16101331557eb6b5467e9e03f627c0910fe93ca12300e"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "space-grotesk",
      displayName: "Space Grotesk",
      categoryLabel: "Tech Headline",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "spacegrotesk/SpaceGrotesk%5Bwght%5D.ttf",
          fileName: "SpaceGrotesk[wght].ttf",
          sha256: "acad6de1fc93436f5c0f1f4137751ef04f1aea3063e7036535970ffcfbd79f72"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "spacegrotesk/OFL.txt",
        fileName: "OFL.txt",
        sha256: "564ce565c371c5e5bbf286006565a7c9aa55a9f56e7ca58d56e05d649dd61a72"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "jetbrains-mono",
      displayName: "JetBrains Mono",
      categoryLabel: "Developer Mono",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf",
          fileName: "JetBrainsMono[wght].ttf",
          sha256: "48715a42ec242c21e9f02692891e147d022299a52e48d5e413e1a942193ffeda"
        ),
        VideoEditorCatalogFontAsset(
          relativePath: "jetbrainsmono/JetBrainsMono-Italic%5Bwght%5D.ttf",
          fileName: "JetBrainsMono-Italic[wght].ttf",
          sha256: "85ae2a5cd3f56baf1ce1c21a851322c58e3d8fbe8e8ad4a4d090a820dd7fe558"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "jetbrainsmono/OFL.txt",
        fileName: "OFL.txt",
        sha256: "b2fe5e8987594e9ffd1d2ca52a2f5d73eb8335243893c5d6254b5ad69269591d"
      )
    ),
    VideoEditorCatalogFontFamily(
      id: "oswald",
      displayName: "Oswald",
      categoryLabel: "Condensed Impact",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "oswald/Oswald%5Bwght%5D.ttf",
          fileName: "Oswald[wght].ttf",
          sha256: "5b38c246e255a12f5712d640d56bcced0672466fc68983d2d0410ec0457c2817"
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "oswald/OFL.txt",
        fileName: "OFL.txt",
        sha256: "0fd731a904b729a4e02eaf5e8ebd06783edd9abe400e8882760160230675b652"
      )
    ),
  ]
}
