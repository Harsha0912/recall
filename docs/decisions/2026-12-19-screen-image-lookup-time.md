# Make a returned image time usable for a second lookup

The image tool accepts UTC timestamps to the millisecond. Rounding a frame time down can put an exact lookup before that frame, so using the returned time for a close-up may fail or select an earlier picture.

Report the first millisecond at or after the capture, carrying into the next second when needed. Calculate the displayed offset from that same time. A capture time already representable in the tool stays unchanged. A reported time can equal the exclusive end of the request when the capture occurred less than a millisecond earlier.

Requests still compare the original stored times. A lookup never selects a future frame. A later lookup can still be refused when the recording, privacy checks or available frames differ.
