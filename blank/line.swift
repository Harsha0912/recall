import SwiftUI
import WebKit

@main struct InApp: App {
    var body: some Scene { WindowGroup { Page().ignoresSafeArea(edges: .bottom) } }
}
struct Page: UIViewRepresentable {
    func makeCoordinator() -> Boss { Boss() }
    func makeUIView(context: Context) -> WKWebView { context.coordinator.start(); return context.coordinator.page }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
@MainActor final class Boss: NSObject, WKNavigationDelegate {
    let page = WKWebView()
    var walked = false
    func say(_ s: String) { print("APP", s); fflush(stdout) }
    func start() {
        page.navigationDelegate = self
        let address = CommandLine.arguments.last { $0.hasPrefix("http") } ?? "about:blank"
        page.load(URLRequest(url: URL(string: address)!))
    }
    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { say("stopped \(e.localizedDescription)") }
    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler d: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let file = a.request.url?.pathExtension == "dmg"
        if file { say("the page asked for the .dmg") }
        d(file ? .cancel : .allow)
    }
    func ask(_ code: String) async -> String { ((try? await page.evaluateJavaScript(code)) as? String) ?? "no answer" }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        guard !walked else { return }
        walked = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            say("facts " + (await ask("""
            JSON.stringify({platform:navigator.platform,touch:navigator.maxTouchPoints,mac:/Macintosh/.test(navigator.userAgent),wide:innerWidth,content:document.documentElement.scrollWidth,
            marked:document.documentElement.classList.contains('handheld'),
            lines:[...document.querySelectorAll('.handy')].filter(e=>e.offsetParent).map(e=>e.innerText),
            files:[...document.querySelectorAll('a[href$=".dmg"]')].filter(e=>e.offsetParent).length,
            heroOverflow:(()=>{const h=document.querySelector('.hero').getBoundingClientRect(),t=document.querySelector('.hero-text').getBoundingClientRect(),l=document.querySelector('.legend').getBoundingClientRect();return {top:Math.round(t.top-h.top),toLegend:Math.round(l.top-t.bottom)}})()})
            """)))
            say("shot top"); try? await Task.sleep(for: .seconds(6))
            _ = await ask("document.querySelector('.hero a.btn.solid').click();'ok'")
            try? await Task.sleep(for: .seconds(3))
            say("top button leads to " + (await ask("location.hash+' '+Math.round(document.querySelector('#install').getBoundingClientRect().top)")))
            say("shot install"); try? await Task.sleep(for: .seconds(6))
            say("pressed " + (await ask("(()=>{const b=[...document.querySelectorAll('#install .btn.sun')].filter(e=>e.offsetParent);b[0].click();return b.map(e=>e.innerText).join(' + ')})()")))
            try? await Task.sleep(for: .seconds(1))
            say("then " + (await ask("[...document.querySelectorAll('#install .btn.sun')].filter(e=>e.offsetParent).map(e=>e.innerText).join(' + ')")))
            say("copied " + (UIPasteboard.general.hasStrings ? "something" : "nothing"))
            say("shot pressed"); try? await Task.sleep(for: .seconds(5))
            say("end")
        }
    }
}
