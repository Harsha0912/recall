# Consent for one meeting

`MeetingConsent` tracks one app and process ID at a time. Each app defaults to Off. An omitted preference also means Off. The model stores no data outside its own lifetime.

## When consent applies

- Ask offers one prompt on the first possible or confirmed Teams or Webex signal. Confirmation keeps the same prompt open. Accepting before confirmation moves the endpoint to `waiting`. Accepting after confirmation moves it to `active` immediately.
- Always skips the prompt for Teams and Webex. A possible endpoint waits for confirmation. Only a confirmed matching endpoint can start or renew system audio.
- Show only Off and Ask for Zoom. The reader lacks a reliable Zoom call assertion. A possible signal can offer a microphone-only notes range. Explicit acceptance sets `active` for that range. Ignore Always and reject a purported Zoom confirmation. Never grant Zoom system audio.

## When consent ends

Skip, stop, interruption, uncertainty, a return from confirmed to possible, or a switch to another endpoint clears the old prompt, waiting permission and active range. The old endpoint stays suppressed until a definite `.none`. A different app or process ID needs its own decision. A return to the old process before absence cannot revive its consent.

Apply preference changes on the next observation. Moving from Ask to Always replaces the offer with the confirmation rule. Turning consent off or downgrading Always to Ask ends the current episode. Switching preferences cannot undo a skip or stop.

## Integration

Keep one model and serialize observations, preference updates and user actions. Treat `prompt` as the current offer. Present it once and bind actions to that presentation. Discard stale sensor results and callbacks when the presentation or episode ends. The model ignores answers for a different endpoint or a closed prompt. An app can reuse its process ID across calls, so the endpoint alone cannot distinguish two presentations after absence.

On lock, pause, lost observation or a failed start, call `interrupt()` and revoke automatic audio immediately. Use `stop()` for a user stop and `decline(_:)` for a skipped prompt. Reserve `.none` for observed absence. A disabled reader returns uncertainty without sampling. If only some apps are enabled, remaining activity or a known call assertion from a disabled app still prevents a false end to the episode.

Reconcile `active` after every action. Close the old range and revoke its audio before switching endpoints. Renew only Teams or Webex audio on fresh confirmation. Neither `prompt` nor `waiting` grants capture. The model performs no recording and does not change manual Call Mode.
