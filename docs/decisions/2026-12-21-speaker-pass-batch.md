# The slower speaker pass reads 8 windows at a time

After a stretch of speech ends, a second pass can label its speakers again. While recording, it runs by default only on Macs with 16 GB of memory or more. The `transcriptionTier` setting can change that. Transcribing a file from the command line can run it on any Mac.

The library cuts the audio into 10 second windows, one every 2 seconds, and by default runs 32 of them through the model at once. Memory grows with that number, at about 13 MB a window according to the library. Recall now runs 8 at a time. The library's authors say smaller batches don't change the output, and that 8 runs at about the same speed as 32.

## Measured

Ten minutes of generated speech from four voices, on five cloud Macs. A stretch stops growing at about ten minutes, so this is close to the biggest case while recording. On each Mac, builds with 32 and with 8 took turns, five runs each.

| | 32 at a time | 8 at a time |
| --- | --- | --- |
| Added memory at the peak, middle run on each Mac | 456 to 457 MB | 166 to 167 MB |

The speaker turns were identical in every run on the same Mac. Middle times ranged from 4% faster to 1% slower, and CPU from 1% less to 4% more. The same build compared with itself moved by 0.3 MB at most.

Batches of 4 and 1 saved another 42 and 77 MB on one Mac. The library's authors only vouch for the speed of 8, so Recall stops there.

## Not known

- No physical Mac was measured, for memory or for speed.
- The voices were clean text to speech. Real meetings have more moments where two answers are nearly tied, so a small difference there is unlikely but untested.
- Speech shorter than about 16 seconds fits in 8 windows, so it gains nothing.
