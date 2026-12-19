# Spoken detail drops a local-only screen when the set of displays changes

The detail view for a spoken moment keeps checking for saved screens for a short time after it opens. If a second display's local-only screen turns up during that time, the view now drops the picture it took from the first display and asks again. With two displays and no saved frame to prefer one, the lookup says more than one screen matches and shows none.

Before this, the view kept the first display's picture because that picture still covered the second, so it showed a guess that Replay already refuses to make. Replay clears its local picture in the same case in `TimelinePlayerModel.useLocal`.

An in-flight request for the previous display set is cancelled and its late reply is ignored. The new request bypasses the playback throttle when the display set changes. The cost is one more lookup when the displays change. A picture can briefly disappear before the new answer arrives.

Read `Sources/RecallApp/MomentDetailModel.swift` and `Tests/RecallAppTests/SpokenDisplayChangeTests.swift`.
