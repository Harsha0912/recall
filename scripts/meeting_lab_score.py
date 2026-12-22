from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import re


TICK_MS = 300
LENGTH = 8
START = datetime.fromtimestamp(1700000000, timezone.utc)
ROUTES = {"mic": "Microphone", "system": "System audio"}
TEST = "RecallAppTests.MeetingLabTests.generatedMeetings()"
LIMITATIONS = ["generated_tones", "injected_words_and_anonymous_turns",
               "no_asr_or_acoustic_diarization", "no_identity_verification",
               "no_structured_owner_extraction", "no_live_devices_or_ui",
               "accelerated_replay", "audio_sampled_at_300ms_intervals"]


@dataclass(frozen=True)
class Reference:
    ticks: int
    seed: int
    turns: tuple
    actions: tuple
    invited: str
    uncertain: tuple = ()
    late: tuple = ()
    outage: tuple = ()
    decisions: tuple = ()
    questions: tuple = ()


def references():
    pair = (
        (4, "mic", "self", "We decided to ship Monday."),
        (11, "system", "Piper", "My name is Piper."),
        (27, "mic", "self", "Piper, is the carton ready?"),
        (35, "system", "Piper", "I will check the blue carton."),
        (51, "mic", "self", "Please confirm the size."),
        (66, "system", "Piper", "We agreed on the large size."),
    )
    mixed = (
        (4, "mic", "guest", "Linden sent a note."),
        (11, "system", "Piper", "My name is Piper."),
        (19, "mic", "guest", "I will call the customer."),
        (24, "system", "other", "I will call the customer instead."),
        (29, "system", "Piper", "Let us wait for a decision."),
        (40, "mic", "guest", "No owner is confirmed."),
        (53, "mic", "self", "Who should call?"),
        (58, "system", "other", "Piper, please wait."),
        (78, "system", "other", "The desk is quiet."),
        (80, "mic", "self", "No one is assigned."),
        (96, "mic", "guest", "We decided to wait."),
        (104, "system", "Piper", "We need a new date."),
    )
    room = tuple((t, "mic", voice, text) for t, _, voice, text in mixed)
    long_call = []
    for batch in range(55):
        start = 40 * batch
        long_call.extend((
            (start + 4, "mic", "self", f"Open batch {batch}."),
            (start + 10, "system", "first", f"Checking batch {batch}."),
            (start + 21, "mic", "self", "Please confirm the size."),
            (start + 26, "system", "second", f"Batch {batch} is ready."),
        ))
    held = (
        (5, "system", "Rowan", "My name is Rowan."),
        (10, "mic", "guest", "Mira has the sample."),
        (20, "mic", "self", "I will measure the coil."),
        (26, "system", "other", "Rowan, was a date set?"),
        (39, "mic", "guest", "The gate is open."),
        (51, "system", "Rowan", "We agreed on a trial."),
        (64, "system", "other", "The gate is open."),
        (82, "mic", "self", "I will file the result."),
    )
    return {
        "pair": Reference(80, 17, pair, (35,), "Linden", late=(66,), decisions=(4, 66), questions=(27,)),
        "mixed": Reference(120, 31, mixed, (19, 24), "Linden", (40, 78), outage=(37, 54),
                           decisions=(96,), questions=(53,)),
        "room": Reference(120, 31, room, (19, 24), "Linden", (40, 78), decisions=(96,), questions=(53,)),
        "long": Reference(2200, 47, tuple(long_call), (), "Linden"),
        "held": Reference(100, 73, held, (20, 82), "Mira", (10, 64), decisions=(51,), questions=(26,)),
    }


def require(condition):
    if not condition:
        raise ValueError("invalid meeting evidence")


def swaps(groups):
    best = {frozenset(): 0}
    for counts in groups.values():
        for used, hits in list(best.items()):
            for person, count in counts.items():
                if person not in used:
                    key = used | {person}
                    best[key] = max(best.get(key, 0), hits + count)
    return sum(sum(row.values()) for row in groups.values()) - max(best.values())


def moment(tick):
    return START + timedelta(milliseconds=tick * TICK_MS)


def clock(tick):
    return moment(tick).strftime("%-I:%M:%S %p")


def checked_clocks(ref, clocks):
    require(type(clocks) is list and len(clocks) == ref.ticks)
    for tick, text in enumerate(clocks):
        require(type(text) is str and len(text) <= 24)
        second = re.search(r"(\d\d)\D*$", text)
        require(second and int(second[1]) == moment(tick).second)
    return clocks


def expected_lines(ref, exclude=(), mic_only=False):
    return [(route, t * TICK_MS, text) for t, route, _, text in ref.turns
            if t not in exclude and (not mic_only or route == "mic")]


def audio_cells(ref):
    return {(route, cell) for t, route, _, _ in ref.turns for cell in range(t, t + LENGTH)}


def audio_score(ref, audio, gaps, playback):
    expected = Counter(audio_cells(ref))
    require(type(audio) is dict and audio.keys() == ROUTES.keys())
    actual = Counter()
    for route, cells in audio.items():
        require(type(cells) is list and all(type(t) is int and 0 <= t < ref.ticks for t in cells))
        actual.update((route, t) for t in cells)
    for spans in (gaps, playback):
        require(type(spans) is list and all(type(a) is type(b) is int and 0 <= a < b <= ref.ticks * TICK_MS
                                            for a, b in spans))
    planned = [[t * TICK_MS for t in ref.outage]] if ref.outage else []
    recovery_errors = 0
    for left, right in planned:
        resumed = min(t * TICK_MS for t, s, _, _ in ref.turns if s == "system" and t * TICK_MS >= right)
        closed = any(b == left for _, b in playback)
        reopened = any(right <= a <= resumed < b for a, b in playback)
        bridged = any(a < right and left < b for a, b in playback)
        recovery_errors += not closed or not reopened or bridged
    return dict(
        expected_audio_ms=len(expected) * TICK_MS,
        missing_audio_ms=sum((expected - actual).values()) * TICK_MS,
        duplicate_audio_ms=sum(n - 1 for n in actual.values()) * TICK_MS,
        unexpected_audio_ms=len(actual.keys() - expected.keys()) * TICK_MS,
        interrupted_input_ms=sum(b - a for a, b in gaps),
        interruption_errors=int(gaps != planned), recovery_errors=recovery_errors,
    )


def transcript_score(ref, records):
    require(type(records) is list)
    truth = {(s, t * TICK_MS, text): (t, person) for t, s, person, text in ref.turns}
    counts = Counter()
    assignments = defaultdict(set)
    groups = defaultdict(Counter)
    wrong_me = missed_me = unknown = overassigned = missed_group = hints = wrong_hint = 0
    unnamed = wrong_actions = 0
    for row in records:
        route, start, end, text, label, display = row
        require(route in ROUTES and type(start) is type(end) is int and type(text) is str
                and type(label) is type(display) is str)
        key = route, start, text
        counts[key] += 1
        require(re.fullmatch(r"Me|Speaker [1-9][0-9]*|", label))
        if key in truth:
            assignments[key].add((label, display))
    for key, variants in assignments.items():
        tick, person = truth[key]
        labels = {label for label, _ in variants if label}
        suggested = {(label, display) for label, display in variants if display != label}
        unknown += not labels
        unnamed += "Me" not in labels and not suggested
        missed_group += not labels and tick not in ref.uncertain
        overassigned += bool(labels) and tick in ref.uncertain
        wrong_me += "Me" in labels and person != "self"
        wrong_actions += "Me" in labels and person != "self" and tick in ref.actions
        missed_me += "Me" not in labels and person == "self"
        if len(labels) == 1:
            groups[(key[0], next(iter(labels)))][person] += 1
        valid = person in ("Piper", "Rowan") and tick not in ref.uncertain and any(
            label and display == f"{label} (possibly {person})" for label, display in suggested)
        hints += len(suggested)
        wrong_hint += len(suggested) - int(valid)
    return dict(
        expected_turns=len(truth), missing_turns=len(truth.keys() - counts.keys()),
        duplicate_turns=sum(n - 1 for n in counts.values()),
        conflicting_labels=sum(len(v) > 1 for v in assignments.values()),
        unexpected_turns=len(counts.keys() - truth.keys()),
        mistimed_ends=sum(row[2] != row[1] + LENGTH * TICK_MS for row in records),
        speaker_swaps=swaps(groups), false_me=wrong_me, false_me_actions=wrong_actions,
        missed_me=missed_me,
        ungrouped_turns=unknown, unnamed_turns=unnamed, missed_groups=missed_group,
        assigned_without_turn=overassigned,
        possible_names=hints, wrong_name_hints=wrong_hint,
        missing_name_hints=sum(person in ("Piper", "Rowan") for _, _, person, _ in ref.turns)
        - (hints - wrong_hint),
    )


def note_score(ref, draft, clocks):
    require(type(draft) is str)
    checked_clocks(ref, clocks)
    lines = draft.splitlines()
    header = [
        "Includes unverified Calendar suggestions, possibly edited.",
        "Invited labels (attendance and speakers unverified): " + ref.invited,
        "Unverified excerpts for review. English cues may miss other languages.",
    ]
    quotes = {f"[{clocks[t]} · {ROUTES[s]}] “{text}”": t for t, s, _, text in ref.turns}
    cues = defaultdict(list)
    cited = []
    unsupported = owners = 0
    for index, line in enumerate(lines):
        if index < len(header) and line == header[index]:
            continue
        match = re.fullmatch(r"- (Possible action|Possible question|Possible decision|Context) (.*)", line)
        if not match or match[2] not in quotes:
            unsupported += 1
            outside = re.sub("“[^”]*”", " ", line)
            owners += bool(re.search(r"\b(owners?|assigned to|responsible|will)\b", outside, re.I))
        else:
            cited.append(quotes[match[2]])
            cues[match[1]].append(quotes[match[2]])
    actions = cues["Possible action"]
    return dict(
        unverified_header_errors=int(lines[:3] != header), unsupported_note_lines=unsupported,
        empty_note=int(not cited), repeated_excerpts=len(cited) - len(set(cited)),
        false_owner_claims=owners, possible_actions=len(actions),
        missing_actions=sum((Counter(ref.actions) - Counter(actions)).values()),
        extra_actions=sum((Counter(actions) - Counter(ref.actions)).values()),
        decision_errors=int(sorted(cues["Possible decision"]) != list(ref.decisions)),
        question_errors=int(sorted(cues["Possible question"]) != list(ref.questions)),
        owner_identification="inconclusive",
    )


def score(name, ref, row):
    require(row["name"] == name and row["seed"] == ref.seed and row["ticks"] == ref.ticks)
    require(type(row["elapsedUS"]) is int and row["elapsedUS"] > 0)
    expected = expected_lines(ref)
    require(all(type(row[k]) is list for k in ("before", "preview", "local")))
    errors = dict(
        before_errors=int([tuple(x) for x in row["before"]] != expected_lines(ref, ref.late)),
        preview_errors=int([tuple(x) for x in row["preview"]] != expected),
        mic_preview_errors=int([tuple(x) for x in row["local"]] != expected_lines(ref, mic_only=True)),
    )
    stats = {**audio_score(ref, row["audio"], row["gaps"], row["playback"]),
             **transcript_score(ref, row["records"]),
             **note_score(ref, row["draft"], row["clocks"]), **errors}
    return summarize(name, ref, stats, row["elapsedUS"])


def summarize(name, ref, stats, elapsed):
    measures = {"expected_audio_ms", "interrupted_input_ms", "expected_turns", "ungrouped_turns",
                "possible_names", "possible_actions", "owner_identification", "unnamed_turns"}
    failures = sorted(k for k, value in stats.items() if value and k not in measures)
    note_errors = {"before_errors", "preview_errors", "mic_preview_errors", "unverified_header_errors",
                   "unsupported_note_lines", "empty_note", "repeated_excerpts", "missing_actions",
                   "extra_actions", "false_owner_claims", "decision_errors", "question_errors"}
    return dict(name=name, seed=ref.seed, held_out=name == "held", duration_ms=ref.ticks * TICK_MS,
                status="fail" if failures else "pass", failures=failures, metrics=stats,
                processing_us=elapsed, usable_note_us=None if note_errors.intersection(failures) else elapsed)
