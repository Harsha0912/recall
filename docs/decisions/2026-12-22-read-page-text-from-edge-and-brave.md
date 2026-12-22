# Read page text from Edge and Brave

Edge and Brave showed Recall the title and address of a page, but not its text. Like Chrome, they build the page for other apps only after a request (`AXEnhancedUserInterface`), and Recall sent that request only to Chrome.

`AccessibilityReader` now sends it to `com.microsoft.edgemac` and `com.brave.Browser` too, under the rules Chrome already had. The browser is in front, the window is not private, the page is not blocked, its address could be read, and only the browser's own buttons and fields came back. Recall asks once per browser process, and once more after a minute if the browser was not ready.

The request covers the whole browser process, so other windows of that browser build their pages too. Recall still checks every window before it reads any text. The tests are in `BrowserDocumentTests.swift`.

**Cost.** Measured on one cloud Mac per browser, two runs before and two after, with a new page every 3 seconds. The browser went from about 4% to about 14% of one processor core, used about 200 MB more memory, and pages took about 115 ms to open instead of about 45. Recall itself went from about 1% to about 3%. Chrome is asked in both versions and used about the same as Edge and Brave do now. On pages that stay open the browser's own difference was within a few percent.

**Limits.** Only Edge 159 and Brave 159 on macOS 26.6.2 were checked, with generated pages. Vivaldi and Opera are not asked.
