# Check the selected transcript again when opening a search result

A search result can outlive the speech it refers to. Deletion can also free its numeric ID for another record. Native Search looks up the selected row before showing details. If its stream, time range or text changed, or it now points to a different recording, the existing unavailable message replaces the details. The search stays open.

A speaker correction can change or clear the label. Audio can expire while its transcript remains. Show the current label and use only the current audio link. The selected row can fall outside the short list of nearby results, so opening a transcript looks it up directly. If there is linked audio, check the link again after finding the clip and before requesting its file. An expired clip’s ID can be reused while the detail is opening. A replacement identical in every checked field cannot be distinguished from the original.

See `MomentDetailMedia.swift`, `MomentDetailModel.swift` and `MomentDetail.swift` in `Sources/RecallApp`. The tests `detailRejectsDeletedSpeechAndAReusedTranscriptID` and `detailKeepsUnlinkedSpeechWithoutPlayingAReplacement` in `Tests/RecallAppTests/MomentDetailTests.swift` cover the two cases.
