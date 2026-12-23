# A picture of a Recall window keeps the meeting notes

While the meeting notes were open, Recall compared all of its sharing settings twice a second and closed the page if anything differed. One part of them is not a rule: `windowCopies`, the range of saved pictures of Recall's own windows that may be shown. It changes with every such picture. With **Record Recall's Own Windows** on **Always**, or on **While Marking** with a mark open, bringing another Recall window to the front could close the page and lose the edits without asking.

The page now leaves `windowCopies` out of that comparison. Hidden apps, sites and times still count, and so does a settings file Recall can't read. The notes never show pictures of Recall's windows, and they don't use that range to choose which speech to show.

If such pictures exist, `windowCopies` also changed with the settings for what Recall records: apps and sites under Never Recorded, and private windows. So changing those could close the page too. It no longer does. They decide what Recall records from then on, and don't hide earlier speech from the notes.

Search and the answers to AI apps keep the full comparison, because their results can include those pictures.

See `TimelineLocalScreen.hideRulesUnchanged` and `MeetingNotesHideRulesTests`.
