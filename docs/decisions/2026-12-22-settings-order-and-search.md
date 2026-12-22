# Order Settings by use and let people search it

Settings had eight sections. General, Advanced and Diagnostics didn't say what was in them, and sound, meeting notes and shortcuts were hard to find.

The sidebar now goes from what people change most to least, in three groups. The order is a judgment; nobody has measured use. Every page starts with one line that says what it is for. No setting, choice, default or warning was removed.

- **Calls & Sound** came out of Recording. **Shortcuts** and **Developer** came out of Advanced.
- **Hidden from AI** was Hidden Apps. The old name sounded like Recall didn't record those apps. It does.
- **Startup & Updates** was General, and **Status** was Diagnostics.
- Settings opens on Recording, the first section. Opening it still starts the same local update check as before.
- The search shortcut was listed twice. It is now shown once, in the row that changes it.

**Record Recall’s Own Windows** had eight lines of text. What else gets recorded and what a delete also removes stay in view. What Recall leaves out is under **Learn more**.

**Search**

Each setting has its own name and a few everyday words, so "incognito" finds Private windows and "Grok" finds Remote MCP. Only settings that are on screen in this copy can be found. Names of hidden apps are never results, and nothing typed is saved.

Typing only lists matches. Return or a click opens the page, scrolls to the setting and marks it. Finding a setting never changes it. Escape clears the search first, then leaves Settings.

Recall's own windows are not recorded while the search field has text or the keyboard. Recording and Calls & Sound are not recorded while a meeting offer is showing.

Going to the search field ends recording a new shortcut. Beside the Remote MCP page, Escape clears the search before it leaves, and finding Remote MCP again stays there.

SwiftUI's own way to scroll to a row did nothing in this form on macOS 26.6, so the mark itself brings its row into view.

See SettingsSearchTests and SettingsFocusTests.
