# Stuck system sound

macOS can leave a running system audio capture open and deliver only exact zeros, although an app is playing. In 25 generated runs on virtual Macs with macOS 26.6.2 this happened 8 times, for 55 to 136 seconds. None ended without a new capture. A new capture with the same filter heard the sound at once, except while another program kept changing filters. How often it happens on real Macs is unknown.

Recall opens a second capture beside the first and switches only when the second hears sound that the first does not.

- **When it tries.** 5 seconds of exact zeros while an app that may be recorded has its output on. The state comes from the process list the privacy check already reads. During an accepted meeting the check reads it only while zeros arrive. Without that list Recall never tries.
- **How often.** At least 30 seconds between tries, then 60, 120, 300 and 600. After a switch the first wait is 10 seconds, because in generated runs a new capture sometimes got stuck within seconds. Five seconds of steady sound makes the next wait short again, and a new recording session waits at most 30 seconds. Otherwise a capture that gets stuck right after a long real silence can wait up to 10 minutes. At most one second capture is open. A second capture that never answers blocks more tries until it does.
- **What it may hear.** The try starts right after a successful privacy check, with the filter already in use. It does not start or open while a window change still waits for its check. A window change or app launch does not stop a second capture that already listens, or the switch, because the next check still decides what is saved. A pause, lock, deletion, changed filter or failed check ends it. The second capture only reports whether its samples are zero until the switch. Nothing it heard before is kept.
- **The switch.** It needs 0.3 seconds of sound from the second capture, only zeros from the first, and the same permission, pause and filter checks as a start. From then on only the second capture is accepted, and pieces that begin before the first one's last piece ended are dropped. Everything still waits for the next privacy check before it is saved.
- **When it fails.** The first capture stays. Closing waits at most 10 seconds for the second capture, and the status says when one is still closing. The same goes for the old capture after a switch.
- **What the status says.** "only silence arrives while an app plays" while it is unclear. "saving nothing" after a second capture gave no answer or no samples, or while one that never closed blocks more tries. If the second capture hears only zeros too, the app is probably playing silence.

A restart instead of a second capture was rejected. It would lose sound at every wrong guess, and a muted video looks the same as a stuck capture.

Sound is still lost from the moment the capture gets stuck until the switch, about 6 to 10 seconds, and longer while macOS gives a new capture no samples.

With the fix, 20 generated runs had 10 silences. A switch ended 7 of them, 5 within 7 to 8 seconds and 2 in 26 and 39 seconds, before the wait after a switch was shortened. In two others the second capture heard no sound either, and one began just before its run ended. CPU use showed no measurable difference. `ScreenCaptureAudioSource` has no direct test of the second capture. Only these runs with real capture and generated sound cover it.
