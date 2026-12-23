# A pointer at rest counts as a change

A picture of Recall's own window is kept only when enough of a small copy of it changed. A pointer is too small for that, so pointing at something without clicking often gave no new picture.

- Each drawing says where it put the pointer. When the pointer has rested for 0.2 seconds, at least 4 points from its place in the last kept picture, the drawing is kept even if nothing else changed. A movement of less than 2 points still counts as resting.
- With Steady Video Sampling, the video drops any picture of the same page that comes less than 0.9 seconds after the last one, changed or not. So a picture kept only for the pointer waits until 0.95 seconds have passed. When a changed page is pictured sooner than that, for example after a click, the pointer is pictured once more afterwards.
- A pointer that keeps moving or barely moves gives no extra picture. One outside the window can cost an extra drawing, which is thrown away.
- Only the window's frame is checked. A pointer over another window in front of Recall can still be drawn, as before. Nothing of that other window is in the picture.
- Pictures of a still page can now add small video files, up to about two for each time the pointer stops. When nothing changes and the pointer stays still, nothing is added.
- This applies only with Steady Video Sampling on, because only then is the pointer drawn at all.
- What may be shown doesn't change. The window still needs its approval and no pause, before and after each drawing.
