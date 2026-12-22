# A few Recall colors, in one place

`RecallPalette` holds the only colors that belong to Recall. There are three, each with a light, dark and Increase Contrast value:

- **accent** for active filters, icons that are on and sliders
- **button** for the main button, under white words or a white symbol, and faintly behind selected and marked rows, where it is called `selection`
- **recording** for the live recording mark

Everything else keeps the standard macOS colors, including warnings, errors, granted permissions and matched words.

Accent and button differ in dark mode because one blue can't do both jobs: a blue light enough to read on a dark window is too light under white words. On a plain window, accent and recording reach at least 4.5 to 1. On the button, white words reach at least 4.5 to 1, and the button itself at least 3 to 1 against the window. Tests check these. They don't cover a color someone chose in macOS. Behind rows, the deeper button blue keeps small gray text readable in dark mode.

Increase Contrast is read from the system setting as well as from the window, because a window doesn't always say so to SwiftUI.

A color never says something alone. The live mark keeps its dot and the word Live, marked rows keep the count, and Differentiate Without Color still adds its symbols.

If someone chose an accent color in macOS, it wins over accent and button, as in other Mac apps. The cost is that they see less of Recall's own look. Recording keeps its color either way. The Timeline and an opened moment used to be blue whatever was chosen, and now follow the same rule. macOS has no public way to tell "Multicolor" from a chosen blue, so this reads the setting `AppleAccentColor`. If macOS ever stops storing it, everyone gets Recall's blue.

An accent color in the app's asset catalog would follow the setting by itself, but it would also color every checkbox, menu and switch, allows only one blue per appearance, and needs an extra build step.
