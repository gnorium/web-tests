import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Audit #21 Findings #2 & #3 — desktop sidebar collapse `inert` / ARIA
/// synchronization across viewport breakpoints, and Settings (`#navbar-ellipsis-menu`)
/// modal dialog semantics, background inertness, Tab focus trap, and Escape
/// focus restoration.
@Suite("Wave 17 sidebar and settings accessibility")
struct Wave17SidebarAndSettingsA11yTests {
  /// Collapsing the desktop sidebar applies `inert`, syncs `aria-controls` and
  /// `aria-expanded`, and excludes hidden sidebar controls from keyboard Tab
  /// traversal; expanding removes `inert` and makes controls reachable again.
  @Test(arguments: [BrowserEngine.chrome])
  func desktopSidebarCollapseSetsInertSyncsAriaAndExcludesCollapsedControlsFromTabOrder(engine: BrowserEngine)
    async throws
  {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: Viewport(width: 1280, height: 900)) { page in
      try await page.openHydrated("/lexico-records")

      let sidebar = page.locator("#page-sidebar")
      let menuBtn = page.locator(".sidebar-menu-btn")
      try await expect(sidebar).toHaveCount(1)
      try await expect(sidebar).not.toHaveAttribute("inert")
      try await expect(menuBtn).toHaveAttribute("aria-controls", "page-sidebar")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "true")

      // Cloned mobile drawer sidebar has a distinct suffixed ID and no `inert`.
      let cloneState = try await page.evaluate(
        """
        (() => {
          const clone = document.querySelector('#navbar-slide-sidebar-slot .sidebar-view');
          return {
            exists: !!clone,
            id: clone?.id ?? '',
            hasInert: clone?.hasAttribute('inert') ?? true,
            collapsed: clone?.classList.contains('sidebar-collapsed') ?? true,
            pageSidebarCount: document.querySelectorAll('#page-sidebar').length,
          };
        })()
        """, as: CloneState.self)
      #expect(cloneState.exists, "Mobile slide slot should contain cloned sidebar")
      #expect(cloneState.id == "page-sidebar-slide", "Cloned sidebar ID should be suffixed: \(cloneState.id)")
      #expect(!cloneState.hasInert, "Cloned mobile sidebar must not inherit inert")
      #expect(!cloneState.collapsed, "Cloned mobile sidebar must not inherit sidebar-collapsed")
      #expect(cloneState.pageSidebarCount == 1, "Only the desktop sidebar may carry #page-sidebar")

      // Collapse desktop sidebar.
      try await menuBtn.click()
      try await expect(sidebar).toHaveAttribute("inert")
      try await expect(menuBtn).toHaveAttribute("aria-controls", "page-sidebar")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "false")
      let collapsedClass = try await page.evaluate(
        "document.getElementById('page-sidebar')?.classList.contains('sidebar-collapsed') ?? false", as: Bool.self)
      #expect(collapsedClass, "Collapsed desktop sidebar must carry sidebar-collapsed")

      // Keyboard Tab traversal from the hamburger button must never enter the
      // collapsed sidebar and must reach interactive content outside it.
      try await menuBtn.focus()
      var enteredCollapsedSidebar = false
      var reachedPageContent = false
      for _ in 0..<16 {
        try await page.keyboard.press("Tab")
        let step = try await page.evaluate(
          """
          (() => {
            const el = document.activeElement;
            return {
              inSidebar: !!el && !!el.closest('#page-sidebar'),
              inMainOrFooter: !!el && (!!el.closest('main') || !!el.closest('footer')),
            };
          })()
          """, as: TabProbe.self)
        if step.inSidebar { enteredCollapsedSidebar = true }
        if step.inMainOrFooter { reachedPageContent = true }
      }
      #expect(!enteredCollapsedSidebar, "Tab focus must never enter a collapsed desktop sidebar")
      #expect(reachedPageContent, "Tab focus should advance into page content past the collapsed sidebar")

      // Expand desktop sidebar: inert is cleared and controls become focusable.
      try await menuBtn.click()
      try await expect(sidebar).not.toHaveAttribute("inert")
      try await expect(menuBtn).toHaveAttribute("aria-controls", "page-sidebar")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "true")
      let searchInput = page.locator("#page-sidebar .search-bar-input")
      try await searchInput.focus()
      try await expect(searchInput).toBeFocused()

      try await page.expectNoErrors()
    }
  }

  /// An SSR cookie-collapsed sidebar emits `inert` on load, strips `inert` from
  /// the cloned mobile drawer copy, hands `aria-controls` / `aria-expanded` to
  /// `#navbar-slide-menu` when resized below 1025px, and restores desktop
  /// `#page-sidebar` control state when resized back.
  @Test(arguments: [BrowserEngine.chrome])
  func ssrCookieCollapsedSidebarEmitsInertAndResizeHandsOffAriaControlsToMobileSlideMenu(engine: BrowserEngine)
    async throws
  {
    try gnorium.requireEngine(engine)
    let collapsedCookie = Cookie(
      name: "gnorium-sidebar-collapsed", value: "true", url: gnorium.baseURL, httpOnly: false)
    try await withPage(
      engine, gnorium, viewport: Viewport(width: 1280, height: 900), cookies: [collapsedCookie]
    ) { page in
      try await page.openHydrated("/lexico-records")

      let sidebar = page.locator("#page-sidebar")
      let menuBtn = page.locator(".sidebar-menu-btn")
      try await expect(sidebar).toHaveAttribute("inert")
      try await expect(menuBtn).toHaveAttribute("aria-controls", "page-sidebar")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "false")

      // Clone must strip both `inert` and `sidebar-collapsed` from SSR cookie state.
      let cloneUsable = try await page.evaluate(
        """
        (() => {
          const clone = document.querySelector('#navbar-slide-sidebar-slot .sidebar-view');
          return !!clone && !clone.hasAttribute('inert') && !clone.classList.contains('sidebar-collapsed');
        })()
        """, as: Bool.self)
      #expect(cloneUsable, "Cloned mobile sidebar must strip SSR inert and sidebar-collapsed")

      // Resize across desktop -> mobile breakpoint (< 1025px).
      try await page.setViewport(width: 390, height: 844)
      try await expect(menuBtn).toHaveAttribute("aria-controls", "navbar-slide-menu")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "false")

      // Open mobile slide drawer and confirm cloned controls are focusable.
      try await menuBtn.click()
      try await expect(page.locator(".navbar-slide-wrapper")).toHaveAttribute("data-state", "open")
      try await expect(menuBtn).toHaveAttribute("aria-controls", "navbar-slide-menu")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "true")
      let mobileSearch = page.locator("#navbar-slide-sidebar-slot .search-bar-input")
      try await mobileSearch.focus()
      try await expect(mobileSearch).toBeFocused()

      // Close drawer via Escape.
      try await page.keyboard.press("Escape")
      try await expect(page.locator(".navbar-slide-wrapper")).toHaveAttribute("data-state", "closed")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "false")

      // Resize back across mobile -> desktop breakpoint (>= 1025px).
      try await page.setViewport(width: 1280, height: 900)
      try await expect(menuBtn).toHaveAttribute("aria-controls", "page-sidebar")
      try await expect(menuBtn).toHaveAttribute("aria-expanded", "false")
      try await expect(sidebar).toHaveAttribute("inert")

      try await page.expectNoErrors()
    }
  }

  /// Settings (`#navbar-ellipsis-menu`) renders closed with `inert` and dialog
  /// ARIA semantics, removes `inert` and focuses its first control on open,
  /// inerts covered page content outside the navbar, traps Tab / Shift+Tab
  /// inside the sheet, and restores focus to its opener on Escape.
  @Test(arguments: [BrowserEngine.chrome])
  func settingsOverlayInertsBackgroundTrapsKeyboardTabAndRestoresFocusOnEscape(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: Viewport(width: 1280, height: 900)) { page in
      try await page.openHydrated("/lexico-records")

      let menu = page.locator("#navbar-ellipsis-menu")
      let ellipsisBtn = page.locator("[data-navbar-ellipsis] .navbar-ellipsis-btn")

      // Closed SSR / initial state.
      try await expect(menu).toHaveAttribute("role", "dialog")
      try await expect(menu).toHaveAttribute("aria-modal", "true")
      try await expect(menu).toHaveAttribute("aria-label", "Settings")
      try await expect(menu).toHaveAttribute("data-state", "closed")
      try await expect(menu).toHaveAttribute("aria-hidden", "true")
      try await expect(menu).toHaveAttribute("inert")
      try await expect(ellipsisBtn).toHaveAttribute("aria-expanded", "false")

      // Keyboard-activate Settings.
      try await ellipsisBtn.focus()
      try await expect(ellipsisBtn).toBeFocused()
      try await page.keyboard.press("Enter")

      try await expect(menu).toHaveAttribute("data-state", "open")
      try await expect(menu).toHaveAttribute("aria-hidden", "false")
      try await expect(menu).not.toHaveAttribute("inert")
      try await expect(ellipsisBtn).toHaveAttribute("aria-expanded", "true")

      // Background outside navbar/ellipsis sheet is inert, navbar itself stays active,
      // and focus moved to the first focusable control inside Settings.
      let openState = try await page.evaluate(
        """
        (() => {
          const menu = document.getElementById('navbar-ellipsis-menu');
          const middle = document.querySelector('.layout-middle-wrapper');
          const footer = document.querySelector('.layout-footer-wrapper');
          const nav = document.querySelector('.navbar-view');
          const focusable = [...menu.querySelectorAll(
            'button:not([disabled]):not([tabindex="-1"]), a[href]:not([tabindex="-1"]), input:not([disabled]):not([type="hidden"]):not([tabindex="-1"]), [tabindex]:not([tabindex="-1"])'
          )].filter(el => {
            if (el.closest('[hidden], [inert]')) return false;
            const r = el.getBoundingClientRect();
            return r.width > 0 || r.height > 0;
          });
          return {
            focusableCount: focusable.length,
            activeIsFirst: focusable.length > 0 && document.activeElement === focusable[0],
            activeInsideMenu: !!document.activeElement && menu.contains(document.activeElement),
            middleInert: !!middle && middle.hasAttribute('inert') && middle.getAttribute('data-navbar-ellipsis-inert') === 'true',
            footerInert: !!footer && footer.hasAttribute('inert') && footer.getAttribute('data-navbar-ellipsis-inert') === 'true',
            navInert: !!nav && !!nav.closest('[inert]'),
          };
        })()
        """, as: SettingsOpenState.self)
      #expect(openState.focusableCount >= 5, "Settings menu should expose multiple focusable controls")
      #expect(openState.activeInsideMenu, "Opening Settings must move focus inside #navbar-ellipsis-menu")
      #expect(openState.activeIsFirst, "Opening Settings must focus the first focusable control")
      #expect(openState.middleInert, "Main page content behind Settings must be inert")
      #expect(openState.footerInert, "Footer behind Settings must be inert")
      #expect(!openState.navInert, "Top navbar above Settings must remain interactive")

      // Shift+Tab on the first control wraps to the last control inside Settings.
      try await page.keyboard.press("Shift+Tab")
      let wrappedToLast = try await page.evaluate(
        """
        (() => {
          const menu = document.getElementById('navbar-ellipsis-menu');
          const focusable = [...menu.querySelectorAll(
            'button:not([disabled]):not([tabindex="-1"]), a[href]:not([tabindex="-1"]), input:not([disabled]):not([type="hidden"]):not([tabindex="-1"]), [tabindex]:not([tabindex="-1"])'
          )].filter(el => {
            if (el.closest('[hidden], [inert]')) return false;
            const r = el.getBoundingClientRect();
            return r.width > 0 || r.height > 0;
          });
          return focusable.length > 0 && document.activeElement === focusable[focusable.length - 1];
        })()
        """, as: Bool.self)
      #expect(wrappedToLast, "Shift+Tab from first Settings control must wrap to last Settings control")

      // Tab from the last control wraps back to the first, and continued Tabbing
      // never escapes into the underlying page.
      for step in 0..<(openState.focusableCount + 3) {
        try await page.keyboard.press("Tab")
        let inside = try await page.evaluate(
          "(() => { const m = document.getElementById('navbar-ellipsis-menu'); return !!document.activeElement && m.contains(document.activeElement); })()",
          as: Bool.self)
        #expect(inside, "Tab step \(step) escaped #navbar-ellipsis-menu")
      }

      // Press Escape from an interior control: sheet becomes inert immediately,
      // background inertness clears, and focus returns to the Settings button.
      try await page.keyboard.press("Escape")
      let immediateInert = try await page.evaluate(
        "document.getElementById('navbar-ellipsis-menu')?.hasAttribute('inert') ?? false", as: Bool.self)
      #expect(immediateInert, "Closing Settings must apply inert immediately before transition ends")

      try await expect(ellipsisBtn).toBeFocused()
      try await expect(ellipsisBtn).toHaveAttribute("aria-expanded", "false")
      try await expect(menu).toHaveAttribute("aria-hidden", "true")
      try await expect(menu).toHaveAttribute("data-state", "closed")
      try await expect(menu).toHaveAttribute("inert")

      let remainingInert = try await page.evaluate(
        "document.querySelectorAll('[data-navbar-ellipsis-inert=\"true\"]').length", as: Int.self)
      #expect(remainingInert == 0, "Closing Settings must remove all background inert markers")

      try await page.expectNoErrors()
    }
  }

  /// Switching directly from Settings to Search (desktop) or the mobile slide
  /// menu closes Settings with `restoreFocus: false` so focus lands inside the
  /// newly opened menu instead of snapping back to the Settings button, and
  /// closing Settings makes its panel immediately inert to Tab during close.
  @Test(arguments: [BrowserEngine.chrome])
  func switchingFromSettingsToSearchOrSlideDoesNotStealFocusAndClosesSheetInertly(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: Viewport(width: 1280, height: 900)) { page in
      try await page.openHydrated("/lexico-records")

      let menu = page.locator("#navbar-ellipsis-menu")
      let ellipsisBtn = page.locator("[data-navbar-ellipsis] .navbar-ellipsis-btn")
      let searchTrigger = page.locator("[data-search-trigger='true'] button").first
      let searchMenu = page.locator("[data-search-menu='true']")
      let searchInput = page.locator(".search-menu-typeahead input")

      // Open Settings, then switch directly to Search.
      try await ellipsisBtn.click()
      try await expect(menu).toHaveAttribute("data-state", "open")
      try await searchTrigger.click()

      try await expect(menu).toHaveAttribute("inert")
      try await expect(menu).toHaveAttribute("data-state", "closed")
      try await expect(searchMenu).toHaveAttribute("data-state", "open")
      try await expect(searchInput).toBeFocused()

      // Dismiss Search via Escape.
      try await page.keyboard.press("Escape")
      try await expect(searchMenu).toHaveAttribute("data-state", "closed")

      // Close Settings and immediately Tab during the closing transition:
      // focus must not re-enter the closing Settings sheet.
      try await ellipsisBtn.click()
      try await expect(menu).toHaveAttribute("data-state", "open")
      try await page.keyboard.press("Escape")
      try await expect(ellipsisBtn).toBeFocused()
      try await page.keyboard.press("Tab")
      let enteredClosingSheet = try await page.evaluate(
        "!!document.activeElement && !!document.activeElement.closest('#navbar-ellipsis-menu')", as: Bool.self)
      #expect(!enteredClosingSheet, "Tab during Settings close transition must not re-enter #navbar-ellipsis-menu")
      try await expect(menu).toHaveAttribute("data-state", "closed")

      // Mobile handoff: open Settings at 390px, then click hamburger to open slide menu.
      try await page.setViewport(width: 390, height: 844)
      let menuBtn = page.locator(".sidebar-menu-btn")
      try await expect(menuBtn).toHaveAttribute("aria-controls", "navbar-slide-menu")
      try await ellipsisBtn.click()
      try await expect(menu).toHaveAttribute("data-state", "open")

      try await menuBtn.click()
      try await expect(menu).toHaveAttribute("data-state", "closed")
      try await expect(page.locator(".navbar-slide-wrapper")).toHaveAttribute("data-state", "open")
      try await expect(page.locator("#navbar-slide-menu .navbar-slide-close-btn")).toBeFocused()

      try await page.expectNoErrors()
    }
  }

  private struct CloneState: Decodable {
    let exists: Bool
    let id: String
    let hasInert: Bool
    let collapsed: Bool
    let pageSidebarCount: Int
  }

  private struct TabProbe: Decodable {
    let inSidebar: Bool
    let inMainOrFooter: Bool
  }

  private struct SettingsOpenState: Decodable {
    let focusableCount: Int
    let activeIsFirst: Bool
    let activeInsideMenu: Bool
    let middleInert: Bool
    let footerInert: Bool
    let navInert: Bool
  }
}
