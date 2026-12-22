# Retry the speech model on a timer only after network failures

When the speech model cannot be reached, recorded audio stays saved and Recall tries again after 1, 2, 4, 8 and then every 10 minutes while recording. Both streams share one timer, and speech that loads the model brings back the clips waiting in both. If recording has stopped by then, they wait until it resumes.

Other failures wait for new speech. FluidAudio can delete and download the model again when a load fails for another reason, so a timer could repeat a large download all night on a Mac that can never run the model.

A timed try leaves clips from the last minute for the next one, so what the other side of a call was saying is there to compare them with. Speech that loads the model does the same for the clips it brings back.

The recorder turns the timer on and off without waiting for the transcription workers. Waiting for them would let a busy database delay Pause.
