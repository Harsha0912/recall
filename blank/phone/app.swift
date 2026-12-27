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
    func start() { page.navigationDelegate = self; page.load(URLRequest(url: URL(string: "https://recall-memory.com")!)) }
    func webView(_ v: WKWebView, didFail n: WKNavigation!, withError e: Error) { say("failed \(e.localizedDescription)") }
    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { say("stopped \(e.localizedDescription)") }
    func webView(_ v: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler d: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        say("answer \(r.response.mimeType ?? "?") can be shown: \(r.canShowMIMEType)"); d(r.canShowMIMEType ? .allow : .cancel)
    }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        say("loaded"); guard !walked else { return }; walked = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            let facts = "JSON.stringify({wide:innerWidth,content:document.documentElement.scrollWidth,high:document.documentElement.scrollHeight,h1:getComputedStyle(document.querySelector('h1')).fontSize,small:[...document.querySelectorAll('p,li,a,button')].filter(e=>e.offsetParent&&parseFloat(getComputedStyle(e).fontSize)<12).length,over:[...document.querySelectorAll('main *')].filter(e=>e.offsetParent&&e.getBoundingClientRect().right>innerWidth+2).slice(0,8).map(e=>e.tagName+'.'+e.className)})"
            say("facts \((try? await page.evaluateJavaScript(facts)) ?? "none")")
            for i in 0..<10 {
                _ = try? await page.evaluateJavaScript("scrollTo({top:(document.documentElement.scrollHeight-innerHeight)*\(i)/9,behavior:'instant'});0")
                say("part \(i)"); try? await Task.sleep(for: .seconds(5))
            }
            _ = try? await page.evaluateJavaScript("document.querySelector('#install').scrollIntoView({behavior:'instant'});0")
            say("part install"); try? await Task.sleep(for: .seconds(5))
            _ = try? await page.evaluateJavaScript("document.querySelector('#install a.btn').click();0")
            try? await Task.sleep(for: .seconds(8)); say("part pressed"); try? await Task.sleep(for: .seconds(5)); say("end")
        }
    }
}
