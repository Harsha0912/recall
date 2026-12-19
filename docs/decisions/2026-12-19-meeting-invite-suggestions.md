# Look up an invite only when the user asks

Call MeetingInviteReader.match only from the invite action for a completed meeting.
Opening or refreshing notes never fetches events. The reader requires full access. Only the explicit Use Calendar Suggestions button in a normal app can ask macOS for it on first use. No calendar event is edited. It checks at most one day to limit local reads.

MeetingInvite.swift requires one overlapping eligible event with an HTTPS URL
on the native provider’s domain. Links in notes or locations alone will be missed.
Restrictive text filtering may omit valid names and titles. Keep the suggestion
local and temporary. Label people as invited. An invitation proves neither
attendance nor speaker identity and cannot trigger recording.

MeetingInviteTests.swift uses synthetic events and injected access checks.

Use Calendar Suggestions fills only empty fields. Edits made during lookup take priority.
Reject the entire lookup above 256 events or 256 attendees on any event to avoid
choosing from an incomplete set. Discard canceled results and check authorization
again before applying them. After accepting a suggestion, the review checks
continued access and closes if access ends. Edited invitation labels retain
their unverified origin in both copy actions.
