import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A button group is one row where its buttons fit, and a column of buttons
/// each the row's full width only where they don't (`WrapToStackHydration`
/// marks it `data-wrap-stacked`). The mark follows the room the row has, both
/// ways: squeezed, the group stacks; given its room back, it is one row
/// again, never stuck stretched.
@Suite("Button group wrap to stack")
struct ButtonGroupWrapToStackTests {
  @Test(arguments: [1440, 840, 600, 420, 320])
  func theGroupStacksOnlyWhileItsButtonsDoNotFit(width: Int) async throws {
    try await withPage(.chrome, gnorium, viewport: Viewport(width: width, height: 900)) { page in
      try await page.openHydrated("/")
      try await page.locator("[data-navbar-ellipsis]").filter(visible: true).first.click()
      try await expect(page.locator("#navbar-ellipsis-menu")).toHaveAttribute("data-state", "open")
      _ = try await page.evaluate(
        "Promise.all(document.getAnimations().filter(a => a.effect?.getTiming().iterations !== Infinity).map(a => a.finished.catch(() => null))).then(() => 1)", as: Int.self)
      // Each visible group: its stable identity, its mark, whether its buttons
      // share one row, and whether each is the row's full width.
      struct GroupMeasurement: Decodable, Equatable {
        let id: String
        let layout: String
      }
      let state = """
        (() => [...document.querySelectorAll('#navbar-ellipsis-menu .button-group-view')]
          .map((group, index) => ({
            id: group.id || group.getAttribute('aria-label') || ('group-' + index),
            group,
          }))
          .filter(({ group }) => group.getClientRects().length > 0)
          .map(({ id, group }) => {
            const boxes = [...group.children].map(child => child.getBoundingClientRect());
            const oneRow = boxes.length > 0 && boxes.every(box => Math.round(box.top) === Math.round(boxes[0].top));
            const fullWidth = boxes.length > 0 && boxes.every(box => Math.abs(box.width - group.clientWidth) <= 1);
            return {
              id,
              layout: [group.dataset.wrapStacked, oneRow ? 'one-row' : 'rows', fullWidth ? 'full-width' : 'own-width'].join(' '),
            };
          }))()
        """
      let settled = "new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(1))))"
      let before = try await page.evaluate(state, as: [GroupMeasurement].self)
      #expect(!before.isEmpty, "the menu's color scheme and contrast groups are in view at \(width)")
      let beforeIDs = before.map(\.id)
      for group in before {
        #expect(group.layout == "false one-row own-width" || group.layout == "true rows full-width", "at \(width): \(group)")
      }
      // Squeezed far narrower than its buttons, every previously visible group
      // stays visible with the same identity and stacks.
      _ = try await page.evaluate(
        "(document.querySelectorAll('#navbar-ellipsis-menu .button-group-view').forEach(group => group.style.width = '64px'), 1)",
        as: Int.self)
      _ = try await page.evaluate(settled, as: Int.self)
      let squeezed = try await page.evaluate(state, as: [GroupMeasurement].self)
      #expect(!squeezed.isEmpty, "squeezed groups disappeared at \(width)")
      #expect(
        squeezed.map(\.id) == beforeIDs,
        "squeezed group identities changed at \(width): \(squeezed.map(\.id)) vs \(beforeIDs)")
      #expect(squeezed.allSatisfy { $0.layout == "true rows full-width" }, "squeezed at \(width): \(squeezed)")
      // Its room given back, each is as it was: the mark is never sticky.
      _ = try await page.evaluate(
        "(document.querySelectorAll('#navbar-ellipsis-menu .button-group-view').forEach(group => group.style.width = ''), 1)",
        as: Int.self)
      _ = try await page.evaluate(settled, as: Int.self)
      let after = try await page.evaluate(state, as: [GroupMeasurement].self)
      #expect(after == before, "room given back at \(width): \(after), was \(before)")
      try await page.expectNoErrors()
    }
  }
}
