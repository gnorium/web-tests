import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Razorpay sponsorship checkout", .serialized)
struct SponsorCheckoutTests {
  private struct CheckoutRequestBody: Decodable, Sendable {
    let amount: String?
    let frequency: String?
    let showOnProfile: Bool?
  }

  private struct CheckoutRequestCall: Decodable, Sendable {
    let method: String?
    let url: String?
    let body: CheckoutRequestBody?
  }

  private struct OnceCheckoutSnapshot: Decodable, Sendable {
    let callCount: Int
    let call: CheckoutRequestCall?
    let razorpayAmount: Int?
    let razorpayOrderID: String?
    let razorpayKey: String?
  }

  private struct ConfirmSnapshot: Decodable, Sendable {
    let callCount: Int
    let method: String?
    let url: String?
    let statusToken: String?
    let paymentID: String?
    let orderID: String?
    let signature: String?
    let hasGrossUSD: Bool
    let hasNetUSD: Bool
  }

  private struct MonthlyCheckoutSnapshot: Decodable, Sendable {
    let callCount: Int
    let call: CheckoutRequestCall?
    let razorpaySubscriptionID: String?
  }

  private struct CancelRequestBody: Decodable, Sendable {
    let cancelNonce: String?
  }

  private struct CancelRequestCall: Decodable, Sendable {
    let method: String?
    let url: String?
    let body: CancelRequestBody?
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func serverIssuedCheckoutAndReceipt(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    guard let fixture = ProcessInfo.processInfo.environment["GNORIUM_SPONSOR_CHECKOUT_FIXTURE_PATH"],
      let receiptFixture = ProcessInfo.processInfo.environment["GNORIUM_SPONSOR_RECEIPT_FIXTURE_PATH"] else {
      try Test.cancel("Export actual checkout and receipt views first.")
    }
    let checkoutUUID = "01940000-0000-7000-8000-000000000001"
    let name = "sponsor-checkout-\(UUID().uuidString).html"
    let receiptName = "sponsor-receipt-\(UUID().uuidString).html"
    let directory = WebTestServer.publicDirectory
    let file = directory.appendingPathComponent(name), receiptFile = directory.appendingPathComponent(receiptName)
    try Data(contentsOf: URL(fileURLWithPath: fixture)).write(to: file)
    try Data(contentsOf: URL(fileURLWithPath: receiptFixture)).write(to: receiptFile)
    defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: receiptFile) }
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/\(name)")
      #expect(
        try await page.evaluate("new URL(document.baseURI).origin === location.origin", as: Bool.self),
        "Checkout fixture must inherit managed server origin, not localhost:8080")
      try await expect(page.locator(".sponsor-content")).toContainText("Test checkout: no money will be charged")
      try await expect(page.locator(".sponsor-content")).toContainText("120 payments")
      _ = try await page.evaluate("""
        (() => {
          window.__sponsorCalls = [];
          window.__checkoutFailure = false;
          window.__checkoutOpenCount = 0;
          const original = window.fetch;
          window.fetch = async (url, options) => {
            const target = String(url);
            if (target.startsWith('/sponsor-gnorium/checkout')) {
              const method = (options?.method || 'GET').toUpperCase();
              const body = options?.body ? JSON.parse(options.body) : null;
              window.__sponsorCalls.push({ method, url: target, body });
              if (window.__checkoutFailure) return new Response(JSON.stringify({reason:'Please try again.'}), {status:503});
              if (target === '/sponsor-gnorium/checkout/\(checkoutUUID)/session') {
                return new Response(JSON.stringify({receiptURL:'/sponsor-gnorium/receipts/\(checkoutUUID)'}), {status:200, headers:{'Content-Type':'application/json'}});
              }
              if (target === '/sponsor-gnorium/checkout/\(checkoutUUID)/confirm') {
                return new Response(JSON.stringify({status:'captured'}), {status:200, headers:{'Content-Type':'application/json'}});
              }
              if (target === '/sponsor-gnorium/checkout') {
                const result = {
                  checkoutID:'\(checkoutUUID)', keyID:'rzp_test_fixture',
                  orderID:body?.frequency==='once'?'order_fixture':null,
                  subscriptionID:body?.frequency==='monthly'?'sub_fixture':null,
                  amount:60000,currency:'INR',monthlyCycles:120,statusToken:'fixture-token'
                };
                return new Response(JSON.stringify(result), {status:200, headers:{'Content-Type':'application/json'}});
              }
              return new Response(JSON.stringify({reason:'Unexpected checkout endpoint: ' + target}), {status:404});
            }
            return original(url, options);
          };
          window.Razorpay = class {
            constructor(options) { window.__razorpayOptions = options; }
            on() {}
            open() { window.__checkoutOpenCount += 1; }
          };
          return true;
        })();
        """, as: Bool.self)
      try await expect(page.locator("[data-dropdown-id=sponsor-frequency] button")).toHaveCSS("background-color", "rgb(255, 255, 255)")
      let frequencyStyle = try await page.evaluate("""
        (()=>{const b=document.querySelector('[data-dropdown-id=sponsor-frequency] button');
          const text=b.querySelector('.dropdown-selected-text');const form=document.querySelector('#sponsor-checkout-form');
          const font=getComputedStyle(text).fontSize, width=b.getBoundingClientRect().width, parentWidth=form.getBoundingClientRect().width, background=getComputedStyle(b).backgroundColor;
          const probe=document.createElement('span');probe.style.backgroundColor='var(--background-color-base)';document.body.append(probe);
          const white=getComputedStyle(probe).backgroundColor;probe.remove();
          return JSON.stringify({ok:!b.disabled && font==='16px' && Math.abs(width-parentWidth)<2 && background===white,font,width,parentWidth,background,white});})()
        """, as: String.self)
      #expect(frequencyStyle.contains("\"ok\":true"), Comment(rawValue: frequencyStyle))
      try await expect(page.locator("#sponsor-amount")).toHaveAttribute("min", "1")
      #expect(try await page.evaluate("""
        (()=>{const label=document.querySelector('label[for=sponsor-profile]');
          return getComputedStyle(label).fontSize==='16px' && getComputedStyle(document.querySelector('#sponsor-amount')).fontSize==='16px'
            && [...document.querySelectorAll('.sponsor-content > p')].every(p=>getComputedStyle(p).fontSize==='16px');})()
        """, as: Bool.self), "Body, amount and explication checkbox use consistent 16px text")
      try await expect(page.locator("#sponsor-profile")).toBeChecked(false)
      try await page.locator("#sponsor-amount").fill("500")
      try await page.locator("#sponsor-profile").check()
      try await page.locator("#sponsor-checkout-form button[type=submit]").click()
      try await expect(page.locator("#sponsor-checkout-receipt a")).toContainText("View Sponsorship Receipt")
      try await expect(page.locator("#sponsor-checkout-receipt a")).toHaveAttribute(
        "href", "/sponsor-gnorium/receipts/\(checkoutUUID)")
      #expect(
        try await page.evaluate("window.__checkoutOpenCount === 1", as: Bool.self),
        "Razorpay.open() must be invoked once for one-time checkout")
      let once = try await page.evaluate("""
        (() => ({
          callCount: window.__sponsorCalls.filter(c => c.url === '/sponsor-gnorium/checkout').length,
          call: window.__sponsorCalls.find(c => c.url === '/sponsor-gnorium/checkout') ?? null,
          razorpayAmount: window.__razorpayOptions?.amount ?? null,
          razorpayOrderID: window.__razorpayOptions?.order_id ?? null,
          razorpayKey: window.__razorpayOptions?.key ?? null
        }))()
        """, as: OnceCheckoutSnapshot.self)
      #expect(once.callCount == 1)
      #expect(once.call?.method == "POST")
      #expect(once.call?.url == "/sponsor-gnorium/checkout")
      #expect(once.call?.body?.amount == "500")
      #expect(once.call?.body?.frequency == "once")
      #expect(once.call?.body?.showOnProfile == true)
      #expect(once.razorpayAmount == 60000, "Checkout uses server-issued amount, not editable browser input")
      #expect(once.razorpayOrderID == "order_fixture")
      #expect(once.razorpayKey == "rzp_test_fixture")
      _ = try await page.evaluate("""
        (async () => { await window.__razorpayOptions.handler({razorpay_payment_id:'pay_fixture',razorpay_order_id:'order_fixture',razorpay_signature:'signature-fixture'}); return true; })();
        """, as: Bool.self)
      try await expect(page.locator("#sponsor-checkout-status")).toContainText("Your sponsorship receipt shows")
      let confirm = try await page.evaluate("""
        (() => {
          const confirms = window.__sponsorCalls.filter(c => c.url.endsWith('/confirm'));
          const call = confirms[confirms.length - 1] ?? null;
          const body = call?.body ?? null;
          return {
            callCount: confirms.length,
            method: call?.method ?? null,
            url: call?.url ?? null,
            statusToken: body?.statusToken ?? null,
            paymentID: body?.paymentID ?? null,
            orderID: body?.orderID ?? null,
            signature: body?.signature ?? null,
            hasGrossUSD: Boolean(body && 'grossUSD' in body),
            hasNetUSD: Boolean(body && 'netUSD' in body)
          };
        })()
        """, as: ConfirmSnapshot.self)
      #expect(confirm.callCount == 1)
      #expect(confirm.method == "POST")
      #expect(confirm.url == "/sponsor-gnorium/checkout/\(checkoutUUID)/confirm")
      #expect(confirm.statusToken == "fixture-token")
      #expect(confirm.paymentID == "pay_fixture")
      #expect(confirm.orderID == "order_fixture")
      #expect(confirm.signature == "signature-fixture")
      #expect(!confirm.hasGrossUSD && !confirm.hasNetUSD)
      // Exercise the actual control: setting its hidden input bypasses broken menus.
      try await page.locator("[data-dropdown-id=sponsor-frequency] button").click()
      try await expect(page.locator("#sponsor-checkout-form .dropdown-view [data-dropdown-menu]")).toHaveAttribute("data-open", "true")
      try await page.locator("#sponsor-checkout-form .dropdown-view [data-dropdown-option][data-value=monthly]").click()
      try await expect(page.locator("[data-dropdown-id=sponsor-frequency] .dropdown-selected-text")).toContainText("Monthly")
      try await expect(page.locator("#sponsor-checkout-form .dropdown-view [data-dropdown-menu]")).toHaveAttribute("data-open", "false")
      #expect(try await page.evaluate("document.querySelector('[name=frequency]').value === 'monthly'", as: Bool.self))
      try await page.locator("#sponsor-checkout-form button[type=submit]").click()
      let monthlyReady = try await page.evaluate("""
        (async () => {
          for (let i = 0; i < 200; i++) {
            if (window.__sponsorCalls.filter(c => c.url === '/sponsor-gnorium/checkout').length >= 2 && window.__razorpayOptions?.subscription_id === 'sub_fixture') return true;
            await new Promise(r => setTimeout(r, 10));
          }
          return false;
        })()
        """, as: Bool.self)
      #expect(monthlyReady, "Monthly checkout did not initialize Razorpay with subscription_id")
      #expect(
        try await page.evaluate("window.__checkoutOpenCount === 2", as: Bool.self),
        "Razorpay.open() must be invoked again for monthly checkout")
      try await expect(page.locator("#sponsor-checkout-receipt a")).toHaveAttribute(
        "href", "/sponsor-gnorium/receipts/\(checkoutUUID)")
      let monthly = try await page.evaluate("""
        (() => {
          const checkouts = window.__sponsorCalls.filter(c => c.url === '/sponsor-gnorium/checkout');
          return {
            callCount: checkouts.length,
            call: checkouts[checkouts.length - 1] ?? null,
            razorpaySubscriptionID: window.__razorpayOptions?.subscription_id ?? null
          };
        })()
        """, as: MonthlyCheckoutSnapshot.self)
      #expect(monthly.callCount == 2)
      #expect(monthly.razorpaySubscriptionID == "sub_fixture")
      #expect(monthly.call?.method == "POST")
      #expect(monthly.call?.url == "/sponsor-gnorium/checkout")
      #expect(monthly.call?.body?.frequency == "monthly", "A genuine Monthly selection must reach the checkout request")
      #expect(monthly.call?.body?.amount == "500")
      #expect(monthly.call?.body?.showOnProfile == true)
      _ = try await page.evaluate("window.__razorpayOptions.modal.ondismiss(); window.__checkoutFailure=true; true;", as: Bool.self)
      try await page.locator("#sponsor-checkout-form button[type=submit]").click()
      try await expect(page.locator("#sponsor-checkout-status")).toContainText("Please try again")
      #expect(try await page.evaluate("!document.querySelector('#sponsor-checkout-form button[type=submit]').disabled", as: Bool.self))
      #expect(
        try await page.evaluate("window.__checkoutOpenCount === 2", as: Bool.self),
        "Failed checkout must not open Razorpay")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
      try await page.openHydrated("/\(receiptName)")
      #expect(
        try await page.evaluate("new URL(document.baseURI).origin === location.origin", as: Bool.self),
        "Receipt fixture must inherit managed server origin, not localhost:8080")
      _ = try await page.evaluate("""
        (() => {
          window.__cancelCalls = [];
          const original = window.fetch;
          window.fetch = async (url, options) => {
            const target = String(url);
            if (target.endsWith('/sponsor-gnorium/checkout/\(checkoutUUID)/cancel')) {
              const method = (options?.method || 'GET').toUpperCase();
              const body = options?.body ? JSON.parse(options.body) : null;
              window.__cancelCalls.push({ method, url: target, body });
              return new Response(JSON.stringify({ status: 'cancelled', subscriptionStatus: 'cancelled', canCancel: false }), { status: 200, headers: { 'Content-Type': 'application/json' } });
            }
            return original(url, options);
          };
          return true;
        })();
        """, as: Bool.self)
      try await page.locator("#sponsor-cancel-form button").click()
      try await expect(page.locator("#sponsor-cancel-status")).toContainText("No further payments")
      let cancelCalls = try await page.evaluate("window.__cancelCalls", as: [CancelRequestCall].self)
      #expect(cancelCalls.count == 1)
      let cancelCall = try #require(cancelCalls.first)
      #expect(cancelCall.method == "POST")
      #expect(cancelCall.url?.hasSuffix("/sponsor-gnorium/checkout/\(checkoutUUID)/cancel") == true)
      #expect(
        try await page.evaluate(
          "new URL(window.__cancelCalls[0].url, location.origin).origin === location.origin",
          as: Bool.self),
        "Cancel request must target the managed server origin")
      #expect(cancelCall.body?.cancelNonce == "fixture-nonce")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }
}
