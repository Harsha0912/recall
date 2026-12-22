# Drop late sound from a pause after Resume

After Resume, Recall keeps only sound that macOS recorded after Resume. A pause that any recorder notices reaches all of them.

- **After Resume, a piece of sound is kept only if macOS recorded all of it after Resume.** Recall takes the first piece that arrives after Resume as the moment to compare with. A piece that lies across it is dropped whole. That normally loses up to about 0.2 seconds of new sound, and more when macOS hands sound over late or in longer pieces.
- **A microphone or system sound input that has just opened refuses sound recorded before it opened.** The recorders can close during a pause and open again after Resume. This applies every time an input opens, not only after a pause. If macOS gives no usable time, the first 2 seconds after opening are dropped too.
- **Both times come from the clock macOS uses for sound.** It stands still while the Mac sleeps and does not follow changes to the date and time.
- **If macOS gives no usable time, sound is dropped for 2 seconds after Resume.** Sound normally arrives within a few hundredths of a second, so 2 seconds leaves room for a slow Mac. Then recording goes on, so sound cannot stay off. A time in the future or 60 seconds old or more is not usable.
- **The dates that are saved do not change,** so sound and pictures line up as before. Without a pause or a lock, late sound from an input that stays open is kept as before.
- **A pause that a recorder or the half-second check saw is passed on to the recorders,** even if recording has resumed by then. It is the normal pause, with its normal rules. Sound and video from between Resume and that moment are dropped too, and an automatic meeting recording ends, as with any pause. The recorders then follow the current switches. A `control.json` that could not be read for a moment does not count as such a pause.

The rule for sound applies after a lock too, because it uses the same check. It also applies after a delete of recent history, which drops the sound still in memory.
