# Long clips are transcribed one window at a time

Recall saves speech in clips of up to 30 seconds. The speech model reads 15 seconds at a time, so the speech library splits a longer clip into two or three overlapping windows and, by default, runs up to four at once. Each one needs its own working memory. Recall now runs them one after another, on every Mac.

Each window starts from a fresh state and the results are joined in order afterwards, so the order they run in doesn't change the words.

## Measured

Release builds before and after took turns on 10 GB cloud Macs, five runs each, transcribing 36 generated voices. Each Mac had different sentences.

| | Four at once | One at a time |
| --- | --- | --- |
| Extra memory at the peak, middle run on each of five Macs | 194 to 197 MB | 74 to 75 MB |
| CPU, middle run | | 11% to 35% less |
| Time to transcribe, middle run | 7.1 to 8.2 ms for each second of speech | 10.7 to 13.3 ms |

The words and their times were identical in all 21 runs on each Mac. The same build compared with itself moved by 2.2 MB at most.

## What it costs

A clip takes longer to transcribe. In an earlier run on one Mac, the slowest clip took 0.46 seconds instead of 0.31. With this change, two five-minute calls played at double speed, with both sides talking, showed no clip waiting. That was on a Mac with nothing else to do. A Mac that was busy and short of memory was only tried before this change, and it kept up. Transcribing a long file from the command line also takes longer.

## Not known

- These cloud Macs are virtual and have no Neural Engine. On a real Mac the model mostly runs there, so the memory and CPU savings may differ.
- Only the English model was measured. The multilingual one uses the same setting.
- The voices were clean text to speech.
