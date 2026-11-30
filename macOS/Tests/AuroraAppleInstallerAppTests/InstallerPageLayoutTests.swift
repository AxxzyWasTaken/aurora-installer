#if os(macOS)
  import AppKit
  import AuroraAppleInstallerTrustCore
  import AuroraInstallerUXCore
  import SwiftUI
  import XCTest
  @testable import AuroraAppleInstallerApp

  @MainActor
  final class InstallerPageLayoutTests: XCTestCase {
    private func containsPageScroll(_ view: NSView) -> Bool {
      view is NSScrollView || view.subviews.contains(where: containsPageScroll)
    }

    func testInstallerPageHasNoScrollContainerAtBothSupportedHeights() {
      for height: CGFloat in [580, 680] {
        let root = InstallerPageLayout {
          InstallerMasthead(device: .simulation)
        } content: {
          VStack(spacing: 20) {
            Text("Choose space for Aurora")
            DiskBar(
              macOSBytes: 272_000_000_000, auroraBytes: 128_000_000_000,
              unallocatedBytes: 48_000_000_000, otherAllocatedBytes: 64_000_000_000)
          }
        } actions: {
          Button("Install Aurora", action: {})
        }
        let view = NSHostingView(rootView: root)
        view.frame = CGRect(x: 0, y: 0, width: 840, height: height)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(containsPageScroll(view))
      }
    }

    /// Frames read from GeometryReader during layout, in the page's space.
    @MainActor final class Frames {
      var values: [String: CGRect] = [:]
      func record(_ name: String, _ frame: CGRect) { values[name] = frame }
      subscript(_ name: String) -> CGRect { values[name] ?? .null }
    }

    private func laidOut<V: View>(_ root: V, width: CGFloat, height: CGFloat) -> NSHostingView<V> {
      let view = NSHostingView(rootView: root)
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.contentView = view
      view.frame = CGRect(x: 0, y: 0, width: width, height: height)
      view.layoutSubtreeIfNeeded()
      return view
    }

    private func size<V: View>(_ root: V) -> CGSize {
      NSHostingView(rootView: root).fittingSize
    }

    /// Developer mode's badge is a row of the masthead under the title, never
    /// laid over it: at every title and the 800-point minimum window, the
    /// masthead grows by the badge's height and the page starts below it.
    func testDeveloperModeBadgeSitsUnderTheTitleAtEveryTitleLength() {
      let column = InstallerPageLayout<EmptyView, EmptyView, EmptyView>.columnWidth
      let badge = size(DeveloperModeBadge(onTurnOff: {}).fixedSize())
      XCTAssertLessThanOrEqual(InstallerMasthead.badgeIndent + badge.width, column)
      for distribution in AuroraDistribution.allCases {
        for channel: ReleaseChannel? in [nil, .testing] {
          let plain = size(
            InstallerMasthead(distribution: distribution, device: .simulation, channel: channel)
              .frame(width: column))
          let badged = size(
            InstallerMasthead(distribution: distribution, device: .simulation, channel: channel)
              .environment(\.developerModeTurnOff, {})
              .frame(width: column))
          XCTAssertGreaterThanOrEqual(
            badged.height, plain.height + InstallerMasthead.badgeSpacing + badge.height - 0.5,
            "\(distribution.title)")

          let frames = Frames()
          let page = InstallerPageLayout {
            InstallerMasthead(distribution: distribution, device: .simulation, channel: channel)
              .background(
                GeometryReader { proxy in
                  let _ = frames.record("masthead", proxy.frame(in: .named("page")))
                  Color.clear
                })
          } content: {
            Text("Choose space for Aurora").font(InstallerTheme.title)
              .background(
                GeometryReader { proxy in
                  let _ = frames.record("content", proxy.frame(in: .named("page")))
                  Color.clear
                })
          } actions: {
            Button("Install Aurora", action: {})
          }
          .environment(\.developerModeTurnOff, {})
          .coordinateSpace(.named("page"))
          _ = laidOut(page, width: 800, height: 580)
          XCTAssertEqual(frames["masthead"].height, badged.height, accuracy: 1)
          XCTAssertGreaterThanOrEqual(
            frames["content"].minY, frames["masthead"].maxY, "\(distribution.title)")
        }
      }
    }

    func testSizePromptUsesAnExplicitApplyAndPreservesTheExactExistingSize() {
      var input = DiskSizeInput()
      let exact: UInt64 = 128_123_456_789
      input.begin(bytes: exact, minimum: 32_000_000_000, maximum: 192_000_000_000)
      XCTAssertEqual(input.text, "128")
      XCTAssertEqual(input.requestedBytes, exact)
      input.text = "193"
      XCTAssertNil(input.requestedBytes)
      XCTAssertNotNil(input.validationMessage)
      input.cancel()
      XCTAssertFalse(input.isEditing)
      XCTAssertEqual(input.text, "128")
    }
  }
#endif
