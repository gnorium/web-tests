import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Browser configuration")
struct BrowserConfigurationTests {
  @Test
  func parseEnginesDefaultsToChromeWhenUnsetOrEmpty() throws {
    #expect(try BrowserTestConfiguration.parseEngines(nil) == [.chrome])
    #expect(try BrowserTestConfiguration.parseEngines("") == [.chrome])
  }

  @Test
  func parseEnginesNormalizesCaseWhitespaceAndDeduplicatesInOrder() throws {
    #expect(try BrowserTestConfiguration.parseEngines("chrome") == [.chrome])
    #expect(try BrowserTestConfiguration.parseEngines("safari") == [.safari])
    #expect(try BrowserTestConfiguration.parseEngines(" chrome , safari ") == [.chrome, .safari])
    #expect(try BrowserTestConfiguration.parseEngines("CHROME, Safari") == [.chrome, .safari])
    #expect(try BrowserTestConfiguration.parseEngines("chrome, chrome, safari, chrome") == [.chrome, .safari])
    #expect(try BrowserTestConfiguration.parseEngines("safari, chrome, safari") == [.safari, .chrome])
  }

  @Test
  func parseEnginesRejectsUnknownOrEmptyEntries() {
    for raw in ["firefox", "chrome,bogus", "  ", "\t\n", ",", "chrome,", ",safari", "chrome,,safari"] {
      #expect(throws: InvalidBrowserConfiguration.self) {
        _ = try BrowserTestConfiguration.parseEngines(raw)
      }
    }
  }

  @Test
  func requireEngineAllowsConfiguredEngine() throws {
    let config = BrowserTestConfiguration(baseURL: URL(string: "about:blank")!, engines: [.chrome])
    try config.requireEngine(.chrome)
  }
}
