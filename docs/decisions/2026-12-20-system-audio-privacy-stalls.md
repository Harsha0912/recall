# Bound the entire system audio privacy check

System audio first lists the apps available to the capture source. It then checks which apps to silence. Both steps can ask the system for window information. The first step used to release its place as soon as the list arrived. If the second step stopped answering, each retry could leave another check waiting and keep a stopped input alive.

Allow one survey per input across both steps, including across stop and restart. The existing five-second deadline still ends the wait for a decision. Cancellation cannot guarantee that the underlying call has ended. Keep its place until it returns, without holding the input alive across either asynchronous read. This limit is separate from the [filter update limit](2026-12-19-stalled-audio-filter.md).

A replacement waits for an ordinary in-progress survey within its own five-second deadline. The input stays closed while waiting. Once the previous survey finishes, the replacement checks its current authorization and requests its own app list and privacy decision. An overdue survey blocks further attempts until the service returns.

Drop samples while a survey is overdue. When the service returns, move the earliest allowed sample time forward on the continuous clock so delayed packets from the gap cannot be saved. A late answer cannot release held samples, start a stream or renew meeting consent. An active stream with periodic checks requests a fresh survey when overdue work ends. A stopped stream stays stopped. A new start can require a retry or fresh meeting approval. If the service never answers, system audio can stay unavailable. Microphone delivery and retry policy are unchanged.

Run the synthetic cases with `swift test --filter SystemAudioPrivacyStallTests`. They measure outstanding reads, generated sample delivery, recorder retries, permission checks and input and driver lifetime. They cannot establish when macOS releases native resources.
