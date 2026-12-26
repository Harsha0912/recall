# Verify recorded screen images through Codex

Use this check when a recorded moment plays locally but an agent cannot see it. It tests the images that reach the Codex client. A local test endpoint gives Codex a fixed sequence of requests and inspects the returned JPEGs. It makes no request to a remote model. It cannot tell whether a model would interpret the images correctly.

## Pick a check

| Mode | What a pass establishes | What it leaves open |
| --- | --- | --- |
| `doctor` | The signed native Codex executable runs in an empty profile. The pattern generator and pixel checks work. | No image request, capture or app launch. Check `dependencies_prepared` before generated mode. |
| `transport` | The native client discovers a fixture tool and delivers image bytes to the local endpoint. | The tool, refusal and disconnect are simulated. Recall does not run. |
| `generated` | Recall records generated frames into encrypted video, serves its real MCP discovery and image requests, and delivers distinct images through Codex. | The screen source, client identity evidence at the server, permission changes and foreground observations are test inputs. |
| `desktop` | A person observes the signed verification app, a generated window and a real Codex connection. The check exercises macOS capture, the signed relay and a temporary image grant. | This is a one-display test with a steady sampling trial. It does not exercise the marker shortcut, microphone, production data, multiple displays or a cloud model. |

## Run without a desktop

Use a clean checkout on an Apple Silicon Mac with Xcode, its Python 3, and the signed native Codex CLI. The verifier checks the Codex identifier, signing team, runtime and entitlements before running a private copy. Pass `--codex /absolute/path/to/codex` if the signed binary is outside the normal search paths. A shell wrapper is insufficient. No Codex login is needed.

```sh
/usr/bin/python3 -IB scripts/verify-screen-images.py doctor
/usr/bin/python3 -IB scripts/verify-screen-images.py transport
```

For the generated video run, prepare the checkout's pinned Swift dependencies first. This preparation can download packages. The verifier runs SwiftPM with outbound IP connections blocked and rebuilds the selected test. Its local client can contact only the test endpoint and private Unix sockets.

```sh
taskpolicy -b nice -n 10 swift package resolve --force-resolved-versions
taskpolicy -b nice -n 10 /usr/bin/python3 -IB scripts/verify-screen-images.py generated
```

For a repeatability check, append `--repeat 3`. Each run creates new patterns, a new client profile and a new library. The first failure stops the batch. For revision-specific evidence, supply `--revision` with the full reviewed commit. That rejects a modified checkout. A development run with `dirty: true` includes uncommitted changes.

### What generated mode checks

1. The test sends 22 generated frames through Recall’s recording and storage code. It checks that the saved file is in Recall’s encrypted format, that a direct media read finds no playable video, and that opening it with the fixture key yields 22 samples.
2. Codex discovers `get_screen_image` through the Swift server. A missing time must return the standard unavailable message without a request ID, images or extra fields.
3. A 26-second interval must produce three distinct, correctly ordered patterns. Each encodes a fresh 64-bit value as pairs of dark and light cells. The numbers are never put in the on-screen text. The check compares the pixels, display, times and offsets. The exact timestamp returned for the last image must retrieve the same bytes.
4. Hiding the generated app must give the same result as a missing time. Removing the rule must restore the verified image. Withdrawing permission must return no image. The test removes the simulated registration and requires a new connection using that old ID to fail.
5. A second Codex process uses a new simulated registration. A gap in the video allows a lookup 4,999 ms after the first returned timestamp, refuses one at 5,001 ms, then allows the first lookup again. A stopped server cannot pass that sequence.

## Run with a person at the test Mac

This check can't pass in the current version, because Recall doesn't send screen images to AI apps yet. The other checks still work.

Follow [test Mac preparation](test-mac.md) and [verification build instructions](verification-builds.md). Use a dedicated, empty standard account with a local console, one awake display and a stable path ending in `app/Recall.app`. Close unrelated apps. Sign out of personal accounts and suppress notifications before starting. **The recorder can capture the entire display, including alerts or another window.** The pixel checks cover the pattern and sample its margins. They cannot guarantee that nothing else appeared on screen.

The launcher expects a standard account by default. If the owner specifically authorizes an existing dedicated administrator test login, add `--allow-admin-test-account` to both commands below. This option permits that account's group membership. It does not elevate the process or permit a remote session. Never run the test with sudo. Do not use a daily login.

The app and embedded command must carry matching Apple signatures, the hardened runtime and the expected verification revision. Ad hoc builds cannot run this trial. Keep the signed app out of Applications. Use the reviewed source and the same full revision for the verifier and the app. Do not copy signing keys, a Codex profile or a recording library to the test Mac.

From the reviewed checkout, set the following three variables to the absolute path of the verification bundle, the independently confirmed commit and the short name of the test account. Run the preflight, then start the trial from the test Mac itself.

```sh
/usr/bin/python3 -IB scripts/verify-screen-images.py doctor \
    --app "$TEST_BUNDLE" --revision "$REVIEWED_COMMIT" --test-account "$TEST_ACCOUNT"
/usr/bin/python3 -IB scripts/verify-screen-images.py desktop \
    --app "$TEST_BUNDLE" --revision "$REVIEWED_COMMIT" --test-account "$TEST_ACCOUNT"
```

1. Read the local confirmation and type **TEST**. The helper sets up a fresh private folder, separate test keys and model folder, no global shortcuts and no Recall HTTP server. It starts the app paused with the microphone omitted, Call Mode off, screen image sharing enabled and steady sampling selected.
2. In Welcome, grant Accessibility and Screen Recording to the test copy if needed. Close Welcome without choosing Start Recording. If macOS asks you to quit and reopen, let the run end. Run the same launcher again. A marked copy exits without its test environment. Stop on an unexpected prompt.
3. Under **Settings → AI Apps on This Mac → Manage**, check the signed Codex session and choose **Allow Full Access** in the Codex row for that test setup. The grant applies to all sessions using this registration and launcher until it is removed. It can expose visible secrets. Use generated material only.
4. Leave the generated window in front. Escape requests cancellation. Keep the test screen clear until pause is confirmed. The runner waits for steady video and saved segments. It checks that screen text and video both report paused before closing the fixture and requesting images.
5. The runner removes the registration, checks that the old relay ends and opens a fresh connection. Leave the final preview unanswered for about 20 seconds. The new client must require individual review for the previously verified frame. A preview status alone does not establish that the window appeared. Record separately whether you saw it.

A separate, short-lived process owns the isolated app. If the supervisor disappears or the capture exceeds its deadline, that process requests pause and quit, then stops only its own child if necessary. A lost supervisor can leave private test files or keys. If the verifier cannot confirm app exit, it retains the workspace to avoid removing a running app's data.

On normal shutdown the runner asks the isolated copy to quit, checks relay shutdown, removes that run’s keys and deletes its workspace. It leaves the prepared test bundle, the build cache and macOS permissions in place. If cleanup is incomplete, confirm the test copy has stopped before retrying. Never discard an unfamiliar directory.

## Read a result

Keep the JSON receipt and the exit code. A green generated check has `mode: generated`, `status: pass`, `attestation: simulated`, `verified_interval_images: 3` and `live_capture: not_started`. Desktop evidence requires a separate successful `desktop` receipt with signed relay attestation. The report contains counts, build and client identifiers, and cleanup states. Keep machine-specific results private.

| Failure | Next check |
| --- | --- |
| `prepare_dependencies` or `generated_server_not_ready` | Check the pinned dependencies, local compiler and available disk space. |
| `image_tool_missing` or `client_exited` | Check that the signed client supports local MCP and that the server advertises the image tool. |
| `wrong_pattern`, `wrong_replay` or `wrong_frame_time` | Check the recorded interval, timestamp selection, JPEG and display geometry. |
| `unproven_refusal`, `unexpected_pixels` or `unapproved_pixels` | Stop. Inspect the relevant exclusion, consent or revocation check using generated data. |
| `waiting_for_video` or `video_not_saved` | Check Screen Recording permission, the foreground window and the video source line. A screen-text tick alone is insufficient. |
| `cleanup_incomplete` | Read the individual cleanup states. Workspace removal alone cannot prove app exit or key deletion. |

The verifier is on demand. It never keeps a worker running or retries a failed check in the background. Change one thing and rerun the failed check, then repeat the complete sequence.
