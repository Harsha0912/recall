# Video checks for a delete that is still waiting

`recall delete` first asks the running app to drop what it holds, waits up to 3 seconds, and then deletes. The app passes the request on to its recorders one after another, and may wait up to 10 seconds for each. Sound already looks at the request itself before each save. Video didn't, so a piece of video that ended before the video recorder was told could be saved after the delete, with pictures from the deleted time.

Video now looks at the request in the control file too, just before a save and again right after it. If the recorder hasn't been told about that request yet and the piece began before it, or up to 5 seconds after it, the piece is dropped. The 5 seconds cover the 3 seconds the command waits, the full second the request is rounded to, and a second to spare.

A request the recorder already knows, or one from before it was made, changes nothing. So the only video lost is what the request would have dropped anyway, or a piece that began within those 5 seconds.

**A rare gap:** a request that came while recording was off, for example during sleep, still counts when recording starts again. If the clock was ahead at that moment and is corrected later, video is dropped until that time has passed, the next delete reaches the recorder or Recall is opened again. Text and sound are still saved.

See LateDeleteVideoTests.
