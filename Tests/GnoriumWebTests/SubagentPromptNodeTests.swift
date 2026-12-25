import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A process's prompt vignette holds a subagent prompt (user, 2026-10-24):
/// the system prompt of the subagents its agents spawn, one text, a node
/// like the others. Its page lists the six top-level nodes in `PromptNode`
/// order (System, Task, Reminder, Subagent, Autocompaction, Continuation),
/// each an accordion under the same heading pattern. Chrome.
@Suite("Subagent prompt node", .serialized)
struct SubagentPromptNodeTests {
  @Test(arguments: [BrowserEngine.chrome])
  func theComparePageListsTheSubagentNodeLikeTheOthers(engine: BrowserEngine) async throws {
    guard gnorium.engines.contains(engine) else { return }
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let vignettes = try ScratchVignettes()
    defer { try? vignettes.remove() }
    try await withPage(engine, gnorium, viewport: .desktop) { page in
      try await page.openHydrated(vignettes.path)
      let titles = try await page.evaluate(
        "[...document.querySelectorAll('.prompt-compare-content .prompt-vignette-sections-view > .prompt-section')].map(s => s.id).join(' ')",
        as: String.self)
      #expect(
        titles == "system-prompt task-prompt reminder-prompt subagent-prompt autocompaction-prompt continuation-prompt",
        "The six top-level nodes in order: \(titles)")
      try await expect(page.locator("#subagent-prompt .accordion-title").first).toHaveText("Subagent Prompt")
      try await page.expectNoErrors()
    }
  }
}
