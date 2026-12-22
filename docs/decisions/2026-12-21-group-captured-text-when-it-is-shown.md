# Group captured text when it is shown

Recall saves screen text as lines in window order. Menus, buttons and sidebars usually come first, so an opened moment began with words nobody was reading.

An opened moment now shows the sentences first, with likely headings in bold. Runs of short lines before or after them follow under **Also on screen**, in smaller, quieter type. Every line is still on the page, in order within its part, without a click.

**Rules**

- This only changes how text is drawn. Saved text, search, exports and AI answers are unchanged, and Copy and Command-C still copy the text exactly as it was saved.
- If there are no sentences, or the text is indented like code, it is shown as it was.
- Text you selected yourself is what Command-C copies, as it looks on the page, so selecting everything also copies **Also on screen**. With nothing selected, it copies all of the saved text. Nothing is copied before the moment has opened, or once it is gone.
- Lines around a clock time keep their lines, because they are often conversations. A menu or sidebar before them still moves down.
- A long list between two sentences stays in its place, but its lines run together with dots between them. Copy keeps the original lines.
- It is all one piece of text, so a selection can still cross every part.
- Marked words and Go to match work in the quiet part too, after the main text.

Guessing from line shape can be wrong. A wrong guess moves a short line lower or makes it smaller. It never removes one.

Timeline rows use the same grouping to choose their few lines.

See CapturedTextTests and CopyOpenedTextTests.
