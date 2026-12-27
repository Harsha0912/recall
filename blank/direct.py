"""Lets the big top button start the download on a Mac, and still jump to the steps.

direct.py <site.js>

Works with and without the phone line. Stops without writing if the place isn't there exactly once.
"""
import sys

OLD = 'const visit = { log: () => {} };\n'
NEW = '''
(() => {
  if (!/Mac/.test(navigator.platform) || navigator.maxTouchPoints > 1) return;
  $(".hero a.btn.solid").addEventListener("click", (e) => {
    if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    if (location.hash !== "#install") history.pushState(null, "", "#install");
    $("#install").scrollIntoView();
    $("#install a.btn.sun").click();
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
