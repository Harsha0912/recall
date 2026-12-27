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
    var walked = false, files = 0
    func say(_ s: String) { print("APP", s); fflush(stdout) }
    func judge(_ ok: Bool, _ s: String) { say((ok ? "GOOD " : "MISS ") + s) }
    func start() {
        page.navigationDelegate = self
        let address = CommandLine.arguments.last { $0.hasPrefix("http") } ?? "about:blank"
        page.load(URLRequest(url: URL(string: address)!))
    }
    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { say("stopped \(e.localizedDescription)") }
    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler d: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let file = a.request.url?.pathExtension == "dmg"
        if file { files += 1; say("the page asked for the .dmg") }
        d(file ? .cancel : .allow)
    }
    func ask(_ code: String) async -> String { ((try? await page.evaluateJavaScript(code)) as? String) ?? "no answer" }
    func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    func shot(_ name: String) async { say("shot \(name)"); await rest(6) }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        guard !walked else { return }
        walked = true
        Task { @MainActor in
            await rest(4)
            say("facts " + (await ask("""
            JSON.stringify({platform:navigator.platform,touch:navigator.maxTouchPoints,wide:innerWidth,content:document.documentElement.scrollWidth,
            lines:[...document.querySelectorAll('p')].filter(e=>e.checkVisibility()&&/On your (phone|iPad|tablet)/.test(e.innerText)).map(e=>e.innerText),
            files:[...document.querySelectorAll('a')].filter(e=>e.checkVisibility()&&/\\.dmg$/.test(e.href)).length})
            """)))
            judge(await ask("String(document.documentElement.scrollWidth<=innerWidth)") == "true", "no sideways scrolling")
            let word = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "phone"
            judge(await ask("String([...document.querySelectorAll('p')].filter(e=>e.checkVisibility()&&e.innerText.includes('On your \(word)? Open recall-memory.com on your Mac.')).length)") == "2", "the line for a \(word) is there twice")
            judge(await ask("String([...document.querySelectorAll('a')].filter(e=>e.checkVisibility()&&/\\.dmg$/.test(e.href)).length)") == "0", "no button leads to the file")
            await shot("top")
            for (name, place) in [("top right", ".top a.get"), ("big", ".hero a.btn.solid")] {
                _ = await ask("scrollTo({top:0,behavior:'instant'});document.querySelector('\(place)').click();'ok'")
                await rest(3)
                judge(await ask("String((b=>b.top>-50&&b.top<innerHeight*.6)(document.querySelector('#install').getBoundingClientRect()))") == "true", "the \(name) button leads to the install part")
            }
            await shot("install")
            UIPasteboard.general.items = []
            say("pressed " + (await ask("(()=>{const b=[...document.querySelectorAll('button')].find(e=>e.checkVisibility()&&e.innerText.trim()==='Copy link');b?.click();return b?'Copy link':'nothing'})()")))
            await rest(2)
            judge(UIPasteboard.general.hasStrings, "Copy link copies something")
            await shot("pressed")
            _ = await ask("document.querySelector('.optf').click();'ok'")
            await rest(4)
            judge(await ask("(()=>{const d=document.querySelector('recall-demo'),b=document.querySelector('#demo').getBoundingClientRect();return String(document.activeElement===d&&b.top>-300&&b.top<innerHeight)})()") == "true", "the Option F keys lead to the search field")
            let search = "(()=>{const r=document.querySelector('recall-demo').shadowRoot,q=r.querySelector('.q');q.value='WORD';q.dispatchEvent(new Event('input',{bubbles:true}));return r.querySelector('.lt-count').innerText})()"
            let some = await ask(search.replacingOccurrences(of: "WORD", with: "launch")), none = await ask(search.replacingOccurrences(of: "WORD", with: "zzzzqq"))
            judge(!some.hasPrefix("0 ") && some.contains("moment") && none.hasPrefix("0 "), "the search demo answers: \(some), then \(none)")
            _ = await ask(search.replacingOccurrences(of: "WORD", with: "launch"))
            await shot("search")
            let folds = await ask("(()=>{const all=[...document.querySelectorAll('details')];let n=0;for(const d of all){for(let e=d.parentElement;e;e=e.parentElement)if(e.matches('details'))e.open=true;const h=d.getBoundingClientRect().height,s=d.querySelector('summary');s.click();const up=d.open&&d.getBoundingClientRect().height>h+10;s.click();n+=up&&!d.open}return n+' of '+all.length})()")
            let parts = folds.components(separatedBy: " of ")
            judge(parts.count == 2 && parts[0] == parts[1] && parts[0] != "0", "\(folds) folded parts open and close")
            _ = await ask("(()=>{const d=document.querySelector('details.script');d.open=true;d.scrollIntoView({behavior:'instant'});return 'ok'})()")
            await rest(1); await shot("transcript")
            judge(files == 0, "the page never asked for the file")
            say("end")
        }
    }
}
