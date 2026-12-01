import SwiftUI

/// The installer window's content with the Developer mode badge over its top
/// edge. The app's window and the screenshot tests compose it the same way.
struct InstallerWindowChrome<Content: View>: View {
  let developerMode: Bool
  let onTurnOffDeveloperMode: () -> Void
  @ViewBuilder let content: Content

  var body: some View {
    content
      .overlay(alignment: .top) {
        if developerMode {
          DeveloperModeBadge(onTurnOff: onTurnOffDeveloperMode).padding(.top, Space.s)
        }
      }
  }
}

extension View {
  /// The installer window's size limits, type and background: content runs
  /// under the hidden title bar.
  func installerWindowStyle() -> some View {
    frame(minWidth: 800, maxWidth: .infinity, minHeight: 580, maxHeight: .infinity)
      .ignoresSafeArea(.container, edges: .top)
      .auroraTypography()
      // The window itself takes the theme colour, title bar included, so the
      // translucent system title bar never tints from the wallpaper behind.
      .containerBackground(InstallerTheme.window, for: .window)
  }
}
