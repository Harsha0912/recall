"""Puts the phone line into a page, a style file and a script file.

apply.py <index.html or page.html> <site.css> <site.js>

Stops without writing anything if it's already in, or if one of the places isn't there exactly once.
"""
import sys

LINE = ('<p class="handy">On your <span class="device">phone</span>? '
        'Open <b>recall-memory.com</b> on your Mac.</p>')

HEAD = '  <link rel="stylesheet" href="site.css">\n'
MARK = ('  <script>if (/iPhone|iPod|iPad|Android/.test(navigator.userAgent) || '
        '(navigator.maxTouchPoints > 1 && (/Mac/.test(navigator.platform) || '
        '(/Linux/.test(navigator.platform) && matchMedia("(hover: none) and (pointer: coarse)").matches)))) '
        'document.documentElement.classList.add("handheld");</script>\n')

HERO = '        <p class="fine">Free and open source, for Apple Silicon</p>\n'
BUTTON = ('            <a class="btn sun" href="https://github.com/Harsha0912/recall/releases/'
          'latest/download/Recall.dmg">Download for Mac</a>\n')
COPY = ('            <button class="btn sun copylink" type="button">Copy link</button>'
        '<span class="sr copied" role="status"></span>\n')

STYLE = '.btn small { font: inherit; opacity: .68; }\n'
STYLES = '''.handy, .copylink { display: none; }
.handheld .handy { display: block; font-weight: 560; }
.handheld .handy b { font-weight: 680; white-space: nowrap; -webkit-user-select: all; user-select: all; }
.handheld .get-it .handy { margin-bottom: 1.1rem; }
.handheld .copylink { display: inline-flex; white-space: normal; }
.handheld .get-it a.btn.sun { display: none; }
.handheld .hero .handy { font-size: 1.08rem; margin-top: 1rem; }
.handheld .hero .handy + .fine { margin-top: .5rem; }
'''
TALL = '  .hero { height: clamp(40rem, 100svh, 54rem); background-size: auto 100%; }\n'
TALLER = '  .handheld .hero { height: clamp(46rem, 100svh, 54rem); }\n'

SCRIPT = 'const visit = { log: () => {} };\n'
SCRIPTS = '''
(() => {
  if (!document.documentElement.classList.contains("handheld")) return;
  const agent = navigator.userAgent;
  const small = Math.min(screen.width, screen.height) < 600;
  const device = /iPad/.test(agent) ? "iPad"
    : /iPhone|iPod|Android.*Mobile/.test(agent) || small ? "phone"
    : /Mac/.test(navigator.platform) ? "iPad" : "tablet";
  for (const e of $$(".device")) e.textContent = device;
  const button = $(".copylink");
  const status = $(".copied");
  let timer;
  button.addEventListener("click", async () => {
    clearTimeout(timer);
    status.textContent = "";
    try {
      await navigator.clipboard.writeText("https://recall-memory.com");
      button.textContent = status.textContent = "Link copied";
      timer = setTimeout(() => (button.textContent = "Copy link"), 4000);
    } catch {
      button.textContent = status.textContent = "Press and hold the address to copy it";
    }
  });
})();
'''

page, css, js = sys.argv[1:4]
plan = {
    page: [(HEAD, HEAD + MARK), (HERO, "        " + LINE + "\n" + HERO),
           (BUTTON, "            " + LINE + "\n" + COPY + BUTTON)],
    css: [(STYLE, STYLE + STYLES), (TALL, TALL + TALLER)],
    js: [(SCRIPT, SCRIPT + SCRIPTS)],
}
done = {}
for path, pairs in plan.items():
    text = open(path, encoding="utf-8").read()
    if "handheld" in text:
        sys.exit(f"STOPPED, nothing written: the phone line is already in {path}")
    for old, new in pairs:
        if text.count(old) != 1:
            sys.exit(f"STOPPED, nothing written: {text.count(old)} times in {path}: {old.strip()[:70]}")
        text = text.replace(old, new)
    done[path] = text
for path, text in done.items():
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
print("changed", *done)
