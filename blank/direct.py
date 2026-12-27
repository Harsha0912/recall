"""Lets both top buttons start the download on a Mac, and still jump to the steps.

direct.py <site.js>

Needs the phone line (class "handheld"). Stops without writing if the place isn't there exactly once.
"""
import sys

OLD = 'const visit = { log: () => {} };\n'
NEW = '''
(() => {
  if (document.documentElement.classList.contains("handheld") || !/Mac/.test(navigator.platform)) return;
  const file = $("#install a.btn.sun");
  for (const button of $$(".top a.get, .hero a.btn.solid")) button.addEventListener("click", (e) => {
    if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    if (location.hash !== "#install") history.pushState(null, "", "#install");
    $("#install").scrollIntoView();
    file.click();
  });
})();
'''
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
if text.count(OLD) != 1:
    sys.exit(f"STOPPED, nothing written: {text.count(OLD)} times in {path}")
with open(path, "w", encoding="utf-8") as f:
    f.write(text.replace(OLD, OLD + NEW))
print("changed", path)
