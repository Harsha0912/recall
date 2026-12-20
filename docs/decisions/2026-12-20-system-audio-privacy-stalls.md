# Bound the entire system audio privacy check

System audio first lists the apps available to the capture source. It then checks which apps to silence. Both steps can ask the system for window information. The first step used to release its place as soon as the list arrived. If the second step stopped answering, each retry could leave another check waiting and keep a stopped input alive.

Allow one survey per input across both steps, including across stop and restart. The existing five-second deadline still ends the wait for a decision. Cancellation cannot guarantee that the underlying call has ended. Keep its place until it returns, without holding the input alive across either asynchronous read. This limit is separate from the [filter update limit](2026-12-19-stalled-audio-filter.md).

A conflicting attempt fails closed, even when a previous session's survey is still within its deadline. A late answer cannot release held samples, start a stream or renew meeting consent. An active stream with periodic checks requests a fresh survey when overdue work ends. A stopped stream stays stopped. A new start can require a retry or fresh meeting approval. If the service never answers, system audio can stay unavailable. Microphone delivery and retry policy are unchanged.

Run the synthetic cases with `swift test --filter SystemAudioPrivacyStallTests`. They measure outstanding reads, generated sample delivery, permission checks and input lifetime. They cannot establish when macOS releases native resources.
