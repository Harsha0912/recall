# Video checks for a delete that is still waiting

`recall delete` first asks the running app to drop what it holds, waits up to 3 seconds, and then deletes. The app passes the request on to its recorders one after another, and may wait up to 10 seconds for each. Sound already looks at the request itself before each save. Video didn't, so a piece of video that ended before the video recorder was told could be saved after the delete, with pictures from the deleted time.

Video now looks at the request in the control file too, just before a save and again right after it. If the recorder hasn't been told about that request yet and the piece began before it, or less than 5 seconds after it, the piece is dropped. The 5 seconds cover the 3 seconds the command waits, the full second the request is rounded to, and a second to spare. If the command then has to wait for the database, a piece that began later than that can be kept. It holds only pictures from after the request.

A request the recorder already knows, or one from before it was made, changes nothing. So the only video lost is what the request would have dropped anyway, or a piece that began within those 5 seconds. Such a piece is usually up to 5 minutes long, and longer on a screen that doesn't change. That can also happen once on each screen when recording starts within 5 seconds after a request that nobody told the recorder about, for example when the Mac wakes. The command may still be about to delete then, so the piece isn't kept.

Rare gaps stay. If the control file can't be read at the check after the save, video counts that as no request. And if the Mac's clock was set back while a piece was open, the piece can look newer than the request. If the clock was ahead when a delete was asked for while recording was off, and was corrected later, video is dropped until that time has passed, the next delete that reaches the recorder, or until Recall is opened again.

See LateDeleteVideoTests.
