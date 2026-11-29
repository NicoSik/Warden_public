# Correction Capture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan wave by wave. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Record a candidate lesson when Nicolai's message looks like a correction, let him mark each candidate real or noise, and count the verdicts for each phrase over a two-week trial.

**Architecture:** A new `correction` mode of `warden-lesson` runs on `UserPromptSubmit` (async). It masks pastes, fences and quotes in the first 500 characters, matches the phrase file and appends one candidate to `<inbox>/corrections.jsonl` under a lock. A new module `warden_corrections.py` owns the candidate file: reading, the trial state, verdicts, the excerpt drops, the status line, the report section, the weekly lines, and the `review` and `mark --correction` commands. The ledger module calls it from `status` and `weekly`.

**Tech Stack:** Python 3 standard library (`fcntl`, `hashlib`, `re`), bash tests on `tests/lib/harness.sh`, macOS `script` for a terminal in tests.

**Spec:** `docs/superpowers/changes/2026-11-correction-capture/spec.md` (approved 2026-11-29, rulings F1 and F2). Intent: `intent.md` beside it.

## Global Constraints

- The correction hook prints nothing on stdout or stderr and exits 0 in every case (REQ-2.1, REQ-2.2).
- `WARDEN_LESSON_OFF=1` makes the correction hook do nothing, not even `trial-start` (REQ-2.3).
- No model call, no network call on the hook path (REQ-2.4).
- `hooks.json`: `UserPromptSubmit`, `"async": true`, no matcher (REQ-2.5).
- The median of 20 hook runs on a 500-character prompt is under 100 ms (REQ-2.6).
- The scan window is the first 500 characters. The excerpt is at most 120 characters (REQ-1.1, REQ-1.8).
- The prompt hash is the first 12 hex characters of SHA-256 of the full prompt in UTF-8.
- A candidate never holds the prompt or the transcript path (REQ-9.3).
- Every new inbox file has mode 0600, as `write_line` makes them.
- Run full suites as `caffeinate -i bash tests/run.sh`. Laptop sleep breaks the timed tests.
- Subagents run no git state command: no `add`, `commit`, `stash`, `checkout` or `switch`.
- Code exploration: if `graphify-out/graph.json` exists, run `graphify query "<question>"` first, `graphify path "<A>" "<B>"` and `graphify explain "<symbol>"` next, read source files only at the lines the graph names, and run `graphify update .` after a code change.

## File map

| File | Responsibility | Task |
|---|---|---|
| `plugins/warden/scripts/warden_corrections.py` | The candidate file, lock, trial, verdicts, drops, views. New | 1, then 4 |
| `tests/warden_corrections_store.sh` | Unit tests for the store and views. New | 1 |
| `README.md` | The correction capture section | 2 |
| `tests/readme_sections.sh` | T64 | 2 |
| `plugins/warden/scripts/warden-lesson` | The hook mode, the matcher, CLI wiring, the report hook, `add_lesson` | 3 |
| `plugins/warden/lessons/correction-phrases.txt` | The phrase file. New | 3 |
| `plugins/warden/hooks/hooks.json` | The `UserPromptSubmit` entry | 3 |
| `tests/warden_hooks.sh` | Six events, the new entry shape | 3 |
| `tests/warden_corrections_hook.sh` | Hook, phrase file, report and lesson tests. New | 3 |
| `tests/fixtures/correction-paste-prompt.txt` | A paste prompt in the real transcript form. New | 3 |
| `tests/warden_corrections_cli.sh` | `review` and `mark --correction` tests. New | 4 |
| `plugins/warden/scripts/warden_ledger.py` | The status line and the weekly lines | 5 |
| `tests/warden_ledger.sh` | Status and weekly tests | 5 |

Task 4 edits `warden_corrections.py` after Task 1 is committed. It adds two functions and touches nothing Task 1 wrote, except to call it.

## Shared interfaces

These definitions are copied into every task that uses them.

**Candidate file** `<inbox>/corrections.jsonl`, one JSON object per line:
- Trial start: `{"t": "trial-start", "ts": "2026-11-30T08:00:00Z"}`. Only ever the first line.
- Candidate: `{"t": "correction", "src": "correction", "ts": "<UTC Z>", "session_id": "<raw>", "prompt_id": "<uuid or empty>", "ph": "<12 hex>", "phrases": ["thats-wrong"], "excerpt": "<=120 chars>", "repo": "", "branch": "", "commit": ""}`.
- The candidate ID is `(session_id, ph)`. The short ID is `session_id[:8] + ":" + ph`.

**Verdict line** in `<inbox>/ledger.jsonl`: `{"kind": "correction", "session_id": "<raw>", "ph": "<12 hex>", "status": "real"|"noise", "ts": "<UTC Z>"}`. It has no `slug`, so `read_ledger` already skips it.

**Lesson from review** in `<inbox>/manual.jsonl`: the `add` line plus `"correction": "<short ID>"`.

**Lock file** `<inbox>/.corrections.lock`. Every append and every rewrite of the candidate file holds `fcntl.flock(LOCK_EX)` on it. A rewrite writes `corrections.jsonl.tmp` (mode 0600) and calls `os.replace`.

**Trial terms.** The trial start is the local date of the `trial-start` `ts`. The trial day is `(today - start).days + 1`. A trial candidate has a local `ts` date with day 1 to 14. "Local" means `datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone()`. Tests set `TZ=UTC`.

**`warden_corrections.py`** (in `plugins/warden/scripts/`). The loader sets `mod.WL` to the lesson script module, as `_ledger()` does. Functions:
- `candidates_path() -> str` and `lock_path() -> str`: under `WL.inbox()`.
- `locked(timeout: float)`: a context manager that yields `True` with the lock held, or `False` when `timeout` seconds pass without it. It polls `LOCK_NB` every 20 ms.
- `hook_write(candidate: dict | None, now_ts: str, timeout: float = 1.0) -> bool`: returns `False` at once when `WL.blocked_reasons()` is not empty. When the candidate file is missing or empty, or `candidate` is not `None`, it takes the lock. Under the lock it writes `trial-start` when the file is missing or empty, then appends `candidate` unless a line with the same ID exists. It writes through `WL.write_line`. It never raises.
- `read_store() -> dict`: `{"start_ts": str | None, "has_lines": bool, "candidates": [dict], "skipped": int}`. Candidates are in file order, first line per ID wins. `skipped` counts lines that do not parse as a JSON object.
- `read_verdicts() -> dict[tuple, dict]`: the newest valid verdict line per ID from `ledger.jsonl`.
- `short_id(c: dict) -> str`.
- `resolve(text: str, candidates: list) -> list[dict]`: an exact full ID `<session_id>:<ph>`, or every candidate whose short ID starts with `text`.
- `write_verdict(c: dict, status: str, now_ts: str) -> bool`: appends the verdict line, then runs `apply_drops`.
- `apply_drops(now: datetime.datetime) -> int`: under the lock, empties `excerpt` for each candidate whose newest verdict is `noise`. When every trial candidate has a verdict, it also empties `excerpt` for each unmarked candidate whose `ts` is more than 90 days before `now`. It rewrites only when something changed and never removes a line. It returns the count of excerpts emptied.
- `trial(store: dict, today: datetime.date) -> dict`: `{"started": bool, "day": int | None, "start": date | None}`.
- `is_trial(c: dict, start: date) -> bool`.
- `counts(cands: list, verdicts: dict) -> dict`: `{"c", "real", "noise", "unmarked"}`.
- `status_lines(now: datetime.datetime) -> list[str]`: the REQ-6.3 line, plus `corrections: skipped <N> unreadable lines` when N > 0.
- `report_lines() -> list[str]`: `[]` when no candidate exists. Otherwise `Corrections:`, one row per phrase ID with trial candidates (`  <id>  c<N>  real <R>  noise <X>  unmarked <U>`, by `c` largest first, ties by ID), `  days 1-14  c…`, `  after day 14  c…`, and the skipped warning when N > 0.
- `weekly_lines(now: datetime.datetime, empty_sent: bool) -> tuple[list[str], dict]`: the lines for the notification and `{"trial_day", "trial_candidates", "trial_unmarked", "trial_empty_sent"}`.
- Task 4 adds `review_cmd(args) -> int` and `mark_cmd(args) -> int`.

**`warden-lesson` additions** (Task 3):
- `_corrections()`: loads `warden_corrections.py` by path once and sets `mod.WL`, as `_ledger()` does.
- `add_lesson(text: str, by: str = "user", correction: str | None = None) -> bool`: the body of `_add`, which now calls it.
- Parser: `correction` (the hook), `review` (calls `_corrections().review_cmd(a)`), and `mark --correction <id>`. With `--correction`, `args.correction` holds the ID and `args.slug` holds the status. `mark` calls `_corrections().mark_cmd(a)` when `args.correction` is set, else `_ledger().mark_cmd(a)`.

**Exact texts.**
- REQ-3.2: `mark: no correction candidate matches <id>`, exit 2.
- REQ-3.3: `mark: <id> matches <N> candidates`, then one short ID per line, exit 2.
- REQ-3.4: `mark: status must be real or noise`, exit 2.
- REQ-3.6: `excerpt was dropped when marked noise`.
- REQ-4.4: `lesson (enter to skip): `.
- REQ-4.7: `<N> marked, <M> skipped, <K> unmarked left`.
- REQ-4.8: `review: review needs a terminal`, exit 2.
- REQ-8.1: `Correction trial: 14 days, <C> candidates, <U> unmarked. Run warden-lesson review.`
- REQ-8.4: `Correction trial: 14 days, 0 candidates. Check the phrase list.`

---

## Task 1: The candidate store, the trial and the views

**Satisfies:** REQ-5, REQ-6, REQ-7, REQ-8, REQ-9 (the store and the text of each view)

**Files:**
- Create: `plugins/warden/scripts/warden_corrections.py`
- Test: `tests/warden_corrections_store.sh` (new)

**Depends on:** none

**Model:** standard tier (`sonnet`). It crosses the lesson script's write path and the ledger file.

**Interfaces:**
- Consumes: `WL.inbox()`, `WL.write_line(path, obj) -> bool`, `WL.blocked_reasons() -> list`, `WL._read_lines(path)` from `plugins/warden/scripts/warden-lesson`.
- Produces: every `warden_corrections.py` function in Shared interfaces except `review_cmd` and `mark_cmd`.

**Brief:** Build the module that owns `corrections.jsonl`. Read Shared interfaces for the file forms, the lock rule, the trial terms and every signature. The hook path calls only `hook_write`, so `hook_write` must import nothing heavy and must never raise. `read_store` skips and counts unreadable lines. It does not use `WL._read_lines` for that count, because `_read_lines` drops bad lines silently. `apply_drops` is the only rewrite. It holds the lock, writes the temp file with mode 0600, calls `os.replace`, and keeps every line, including `trial-start`. `status_lines` prints exactly one of the five REQ-6.3 forms:
- `corrections: trial not started`
- `corrections: trial start missing`
- `corrections: trial day <D> of 14, <C> candidates, <U> unmarked`
- `corrections: trial ended (day <D>), <C> candidates, <U> unmarked`
- `corrections: trial ended (day <D>), days 1-14: <R> real, <X> noise`, or `corrections: trial ended (day <D>), 0 candidates` when the window is empty

All counts in it are trial counts only. `weekly_lines` returns the REQ-8.1 line when the trial day is 15 or more and a trial candidate is unmarked. It returns the REQ-8.4 line when the trial day is 15 or more, the window has 0 candidates and `empty_sent` is false. It sets `trial_empty_sent` to true when it returns that line or when `empty_sent` was already true. Candidates after day 14 never produce a weekly line.

Tests load the module with a small Python loader that sets `mod.WL` from the lesson script, as `_ledger()` does. They use `WARDEN_LESSON_ROOT` (a temp dir outside git), `TZ=UTC` and fixture lines written straight into the files. Each test asserts:
- S1 (T36, T40): `hook_write(None, ts)` on a missing file writes exactly one `trial-start` line. A second call writes nothing.
- S2 (T11, T12): two `hook_write` calls with the same ID give one candidate. The same `ph` with another `session_id` gives two.
- S3: `hook_write` returns `False` and writes nothing when the inbox is inside a git work tree.
- S4 (T19): with the lock held by another process, `hook_write(c, ts, timeout=1.0)` returns `False` in under 1.5 s and writes nothing.
- S5 (T37): a candidate appended by another process while `apply_drops` holds the lock is in the file after the rewrite.
- S6 (T32, T33): after a `noise` verdict and `apply_drops`, that candidate's `excerpt` is `""`, its `phrases` and `ts` are unchanged, and the verdict line is in `ledger.jsonl`. A `real` candidate keeps its excerpt.
- S7 (T34): with one unmarked trial candidate, an unmarked 100-day-old candidate keeps its excerpt.
- S8 (T35, T36): once every trial candidate has a verdict, the 100-day-old unmarked excerpt is `""`. A 30-day-old one stays. The `trial-start` line is byte-identical.
- S9 (T41 to T45): `status_lines` gives each of the five forms. A day-20 candidate does not change the trial counts.
- S10 (T46, T47): a candidate with `["a", "b"]` counts in rows `a` and `b`. The `days 1-14` line counts it once. A day-20 candidate shows only in the `after day 14` line.
- S11 (T48): no `report_lines` line holds an excerpt text.
- S12 (T52 to T57): `weekly_lines` on day 14 gives `[]`. On day 15 with one unmarked trial candidate it gives the REQ-8.1 line. With every trial candidate marked and one unmarked day-16 candidate it gives `[]`. With 0 trial candidates it gives the REQ-8.4 line, then `[]` when `empty_sent` is true.
- S13 (T63): a bad line in the candidate file gives `skipped == 1` and the warning in `status_lines` and `report_lines`.
- S14 (T60): a verdict line holds exactly `kind`, `session_id`, `ph`, `status`, `ts`.
- S15: `resolve` returns one candidate for a unique prefix, two for a shared prefix, and one for an exact full ID.

Test command: `bash tests/warden_corrections_store.sh`

**Steps:**
- [ ] Write `tests/warden_corrections_store.sh` with S1 to S15, on `tests/lib/harness.sh`.
- [ ] Run it and see it fail because the module does not exist.
- [ ] Write `hook_write`, `locked`, `read_store` and `read_verdicts`. Run S1 to S5 and S13.
- [ ] Write `write_verdict`, `apply_drops` and `resolve`. Run S6 to S8, S14 and S15.
- [ ] Write `trial`, `counts`, `status_lines`, `report_lines` and `weekly_lines`. Run S9 to S12.
- [ ] Run the whole test file and see every check pass.

## Task 2: The README section

**Satisfies:** REQ-10

**Files:**
- Modify: `README.md` (the lessons section)
- Test: `tests/readme_sections.sh`

**Depends on:** none

**Model:** standard tier (`sonnet`). Documentation with a grep check.

**Brief:** Add a "Correction capture" part to the lessons section of `README.md`. It names:
- the `UserPromptSubmit` hook and that it injects nothing.
- `~/.claude/lessons/corrections.jsonl`.
- `warden-lesson review` with `r`, `n`, `s`, `q` and the lesson prompt.
- `warden-lesson mark --correction <id> real|noise`.
- the two-week trial, the Monday trial line and the `corrections:` status line.
- the noise drop and the 90-day drop.
- `WARDEN_LESSON_OFF=1`.
- the phrase file `plugins/warden/lessons/correction-phrases.txt`.
- two known limits: a misspelled phrase does not match, and a paste without `<pasted_content>` lines reads as typed text.

Write in the controlled style of the existing README: one idea per sentence, active voice, no semicolons. Add T64 to `tests/readme_sections.sh`. It greps for `UserPromptSubmit`, `corrections.jsonl`, `warden-lesson review`, `mark --correction`, `90 days`, `WARDEN_LESSON_OFF`, `correction-phrases.txt`, `misspelled` and `pasted_content`.

Test command: `bash tests/readme_sections.sh && python3 plugins/superpowers/skills/asd-ste100/scripts/ste-lint.py README.md`

**Steps:**
- [ ] Add T64 and see it fail.
- [ ] Write the README part.
- [ ] Run the test command and see T64 pass with 0 hard lint violations.

## Task 3: The hook mode, the phrase file and the CLI wiring

**Satisfies:** REQ-1, REQ-2, REQ-6 (REQ-6.1 and REQ-6.2 through `hook_write`), REQ-7 (REQ-7.6, REQ-7.7, REQ-7.9), REQ-9 (REQ-9.2, REQ-9.3, REQ-9.5 to REQ-9.8)

**Files:**
- Modify: `plugins/warden/scripts/warden-lesson`
- Create: `plugins/warden/lessons/correction-phrases.txt`
- Modify: `plugins/warden/hooks/hooks.json`
- Modify: `tests/warden_hooks.sh` (the event-count check at line 181, and a shape check for the new entry)
- Create: `tests/warden_corrections_hook.sh`
- Create: `tests/fixtures/correction-paste-prompt.txt`

**Depends on:** Task 1

**Model:** standard tier (`sonnet`). It crosses the lesson script, the hooks file and the store module.

**Interfaces:**
- Consumes: `hook_write`, `report_lines` from `warden_corrections.py`.
- Produces: `_corrections()`, `add_lesson(text, by="user", correction=None) -> bool`, and the parser entries in Shared interfaces.

**Brief:** Add the `correction` mode. The hook does the following, in this order, inside one `try/except BaseException` that returns 0:
1. Return when `WARDEN_LESSON_OFF` is `1`.
2. Read the payload. Take `prompt`, `session_id` and `prompt_id`. A non-dict payload or a non-string prompt ends the hook, but it still calls `hook_write(None, _now())` when the payload is a dict, so the trial starts.
3. Take `prompt[:500]` and mask it. Replace each masked character with a space. A newline stays a newline. Three things are masked:
   - The lines from a `<pasted_content id="…">` line to its `</pasted_content id="…">` line, inclusive.
   - Fenced blocks, from a line starting with three backticks to the next such line, inclusive.
   - Each line whose first non-blank character is `>`.

   An opening line with no closing line masks to the end of the window.
4. Load the phrase file once per run. Skip blank lines, `#` lines and lines without a tab. Compile each pattern as `r"\b(?:%s)\b"` with `re.IGNORECASE`. Skip a pattern that does not compile.
5. Find every phrase that matches the masked text. If none match, call `hook_write(None, _now())` and return.
6. Cut the excerpt: 120 characters of the masked text centred on the first match's start, clamped to the window. Collapse whitespace runs to one space, strip, then `scrub()`.
7. Build the candidate in the Shared interfaces form, with `repo`, `branch` and `commit` from `_git_info(cwd)`, and call `hook_write(candidate, _now())`.

Add `"excerpt": 120` to `CAPS` and `"ph"`, `"prompt_id"` to `RUN_RULE_EXEMPT_KEYS`. The hook must not call `_ledger()`, `retention()` or anything that loads `warden_ledger.py`.

The phrase file, `id<TAB>pattern`, in this order:

```
# Correction phrases. One <id><TAB><pattern> per line. The hook adds \b on both sides and ignores case.
du-skulle	du skulle
har-du-gjort	har du (?:laget|gjort|husket|kjørt|sjekket)
hvorfor-gjorde-du	hvorfor gjorde du
det-er-feil	det er (?:feil|galt)
ikke-det-jeg-ba	ikke det jeg ba om
du-glemte	du (?:glemte|har glemt)
you-were-meant	you were (?:meant|supposed) to
thats-wrong	that['’]?s (?:wrong|not right)
not-what-i-asked	that['’]?s not what i asked
why-did-you	why did you
did-you	did you (?:make|run|check|remember|forget)
i-told-you	i (?:told|asked) you to
```

Refactor `_add` into `add_lesson(text, by, correction)`. `add_lesson` writes `"correction": <short ID>` when it is given. `_all_records` carries `correction` into lesson records. `format_report` appends `from <short ID>` to a lesson line that has one. `format_report` appends `_corrections().report_lines()` after the `Nudges:` block and before the `hidden:` line, with a blank line before it. This puts the section in both report paths and in the weekly report file. `list` and the `records:` count stay as they are, because candidates live in their own file.

Register the hook in `hooks.json`:

```json
"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "python3 -I \"${CLAUDE_PLUGIN_ROOT}/scripts/warden-lesson\" correction", "shell": "bash", "async": true}]}]
```

The paste fixture holds exactly this text:

```
the run is done, see below

<pasted_content id="011f">
Evaluating a67494f read-order ...
that's wrong, the record is missing
did you run the suite?
</pasted_content id="011f">
```

Tests in `tests/warden_corrections_hook.sh` run the script as `python3 -I plugins/warden/scripts/warden-lesson correction` with a JSON payload on stdin, `WARDEN_LESSON_ROOT` set to a temp dir outside git. Each test asserts:
- H1 (T1): "that's wrong, use the other file" gives one candidate with `["thats-wrong"]`.
- H2 (T2): the fixture prompt gives no candidate, and `trial-start` exists.
- H3 (T3): the same two phrases inside a fenced block give no candidate.
- H4 (T4): the phrases on `> ` lines give no candidate.
- H5 (T5): 520 characters of filler followed by "that's wrong" give no candidate.
- H6 (T6): a `<pasted_content id="x">` line with no closing line, followed by "that's wrong", gives no candidate.
- H7 (T7): "Har du kjørt testene?" matches `har-du-gjort`. "Har du tilgang til repoet?" gives no candidate.
- H8 (T8): "why did you do that, that's wrong" gives one candidate with `["thats-wrong", "why-did-you"]`.
- H9 (T9): for a typed line, then a paste with `secretword`, then "that's wrong", the excerpt is at most 120 characters and does not contain `secretword`.
- H10 (T10): "that's wrong, token=abc123def" gives an excerpt with `<secret>` and without `abc123def`.
- H11 (T13): a phrase file copy with one bad pattern still matches "that's wrong". The test copies the plugin folder to a temp dir to swap the file.
- H12 (T14): stdout and stderr are both empty, and the exit code is 0, on every exit path of the hook: (a) a miss, (b) a match, (c) a failed write (read-only inbox), (d) an exception inside the hook (a payload with `"session_id": 5` and a matching prompt), (e) `WARDEN_LESSON_OFF=1` with a matching prompt, (f) `not json`, (g) `[]`. Each case runs as its own subprocess and captures stdout and stderr to separate files. Async hook output can reach the next turn, so this check covers every path, not a sample.
- H13 (T15): exit 0 for a bad payload, an inbox inside a git repo and a read-only inbox.
- H14 (T16): `WARDEN_LESSON_OFF=1` leaves the inbox empty.
- H15 (T18): the median of 20 runs on a 500-character prompt is under 100 ms.
- H16 (T39): the first run on an empty inbox with a non-matching prompt writes `trial-start`.
- H17 (T59): a candidate holds exactly the REQ-9.2 keys. `prompt_id` equals the payload value. No value equals the prompt. No key is `transcript_path`.
- H18 (T61): every phrase file pattern compiles, every ID is unique, and no pattern is bare `har du` or `did you`.
- H19 (T62): each REQ-9.8 phrase matches its ID.
- H20 (T49): `add_lesson("x", correction="abcd1234:0123456789ab")` makes the report show `from abcd1234:0123456789ab`.
- H21 (T50): the `Corrections:` section appears with and without `ledger.jsonl`.
- H22 (T51): `warden-lesson list` and the `records:` count are the same before and after one candidate.
- H23 (T38): with a noise verdict in `ledger.jsonl` and that candidate's excerpt still in the file, a hook run leaves the excerpt unchanged.

In `tests/warden_hooks.sh`, the event list becomes `["PostToolUse","PostToolUseFailure","PreToolUse","SessionStart","SubagentStart","UserPromptSubmit"]`. The new check (T17) asserts the `UserPromptSubmit` entry has `async: true`, no `matcher` and the `correction` command.

Test command: `bash tests/warden_corrections_hook.sh && bash tests/warden_hooks.sh && bash tests/warden_lessons.sh`

**Steps:**
- [ ] Write the fixture, H1 to H23 and the `warden_hooks.sh` changes.
- [ ] Run them and see them fail on the missing mode.
- [ ] Write the phrase file and the masking, matching and excerpt code. Run H1 to H11 and H16 to H19.
- [ ] Wire `correction`, `review` and `mark --correction` into the parser. Run H12 to H15.
- [ ] Add `add_lesson`, the `from` show and the report hook. Run H20 to H23.
- [ ] Register the hook in `hooks.json`. Run the whole test command and see it pass.

## Task 4: The review and mark commands

**Satisfies:** REQ-3, REQ-4

**Files:**
- Modify: `plugins/warden/scripts/warden_corrections.py` (add `review_cmd` and `mark_cmd` at the end)
- Create: `tests/warden_corrections_cli.sh`

**Depends on:** Task 1

**Model:** standard tier (`sonnet`). It builds an interactive command on the store module.

**Interfaces:**
- Consumes: `read_store`, `read_verdicts`, `resolve`, `short_id`, `write_verdict`, `apply_drops` from Task 1, `WL.add_lesson(text, by="user", correction=None) -> bool` and `WL._now()` from the lesson script, and `WL._ledger().now()` for the local clock.
- Produces: `review_cmd(args) -> int` and `mark_cmd(args) -> int`. `args.correction` holds the ID. `args.slug` holds the status. `args.status` must be `None`.

**Brief:** `mark_cmd` resolves `args.correction` and validates the status. It prints the exact REQ-3 texts from Shared interfaces to stderr and exits 2 on each refusal. A second positional is also refused with exit 2. On success it writes the verdict and exits 0. When the previous verdict was `noise` and the new one is `real`, it prints `excerpt was dropped when marked noise` to stdout.

`review_cmd` works as follows:
- It exits 2 with `review: review needs a terminal` when `sys.stdin.isatty()` is false.
- It runs `apply_drops` at the start and at the end.
- It shows the unmarked candidates oldest first. For each one it prints the local date, the repo or `-`, the phrase IDs joined by `,`, and the excerpt, or `(excerpt dropped after 90 days)` when the excerpt is empty.
- It reads one answer with `input("[r]eal [n]oise [s]kip [q]uit: ")` and asks again on any other answer.
- It writes `r` and `n` at once through `write_verdict`.
- After `r`, it asks `lesson (enter to skip): `. A non-empty stripped answer calls `WL.add_lesson(text, "user", short_id(c))`.
- `q`, EOF and Ctrl-C stop the walk.
- It always ends with the REQ-4.7 line.
- Both commands print the skipped warning to stderr once when `read_store()["skipped"]` is above 0.

Tests load the module with the Task 1 loader, set `mod.WL`, and call the functions with an `argparse.Namespace`. They do not go through the CLI, because Task 3 wires the CLI in the same wave. For a terminal, run `printf 'r\nfix it\nn\n' | script -q /dev/null python3 -I <loader> review`. Each test asserts:
- C1 (T20): `real` on a short ID writes one verdict line.
- C2 (T21): a unique 4-character prefix works.
- C3 (T22): an unknown ID exits 2 with the REQ-3.2 text.
- C4 (T23): a prefix shared by two candidates exits 2 and prints both short IDs.
- C5 (T24): `maybe` exits 2.
- C6 (T25): `noise` then `real` leaves `real` as the newest verdict and prints the REQ-3.6 text.
- C7 (T26): review prints three candidates oldest first, with the date, repo, phrases and excerpt.
- C8 (T27): answers `r`, then empty, then `n`, then `s` give one real, one noise, one unmarked candidate and `2 marked, 1 skipped, 1 unmarked left`.
- C9 (T28): `n` then `q` keeps the noise verdict.
- C10 (T29): `r` then `fix the tests first` writes a `manual.jsonl` lesson with `src: user` and `correction` equal to the short ID.
- C11 (T30): `r` then an empty line writes no lesson.
- C12 (T31): review with stdin from `/dev/null` exits 2 with the REQ-4.8 text.
- C13: review shows `(excerpt dropped after 90 days)` for an unmarked candidate with an empty excerpt.

Test command: `bash tests/warden_corrections_cli.sh`

**Steps:**
- [ ] Write C1 to C13 and see them fail on the missing functions.
- [ ] Write `mark_cmd`. Run C1 to C6.
- [ ] Write `review_cmd`. Run C7 to C13.
- [ ] Run the whole test file and see it pass.

## Task 5: Status and the weekly trial line

**Satisfies:** REQ-5 (REQ-5.5 in `weekly`), REQ-6 (REQ-6.3 in `status`), REQ-7 (REQ-7.8), REQ-8

**Files:**
- Modify: `plugins/warden/scripts/warden_ledger.py` (`status_lines`, `weekly_cmd`)
- Modify: `tests/warden_ledger.sh`

**Depends on:** Task 1

**Model:** standard tier (`sonnet`). It changes the weekly job, which has timed tests.

**Interfaces:**
- Consumes: `status_lines(now)`, `weekly_lines(now, empty_sent)` and `apply_drops(now)` from `warden_corrections.py`. Load the module with `_module("warden_corrections")` and set `.WL = WL` before use.
- Produces: `last-run` keys `trial_day`, `trial_candidates`, `trial_unmarked` and `trial_empty_sent`.

**Brief:** `status_lines()` appends the corrections lines after the suite line. In `weekly_cmd`, after the pins block:
1. Read `trial_empty_sent` from the previous `last-run`, defaulting to false.
2. Call `apply_drops(when)`, then `weekly_lines(when, empty_sent)`.
3. Add the returned lines to the notification message after the version lines.
4. Make a non-empty list trigger the notification on its own, the same way `version_lines` does.
5. Store the four keys in `last-run`.

An exception from the corrections module adds `corrections: <error>` to `errors`, and the weekly job goes on. The weekly report file gets the `Corrections:` section through `render_report`, which Task 3 extends, so this task writes no report text. A correction verdict line has no `slug`, so `read_ledger` already skips it. W8 below proves that.

The status test at `tests/warden_ledger.sh:351` reads line 5 by position. Keep that test passing. The corrections line goes after the existing lines.

Tests use `WARDEN_NOW`, `TZ=UTC`, the existing `osascript` stub log and fixture lines in `corrections.jsonl`. Each test asserts:
- W1 (T41, T42): `status` prints `corrections: trial not started` on an empty inbox, and `corrections: trial day 3 of 14, 0 candidates, 0 unmarked` three days after `trial-start`.
- W2 (T43, T44): on day 20, `status` prints the unmarked form, then the totals form once every trial candidate is marked.
- W3 (T52): `weekly` on day 14 with an unmarked candidate sends no notification when nothing else is due.
- W4 (T53): `weekly` on day 15 with one unmarked trial candidate sends one notification containing the REQ-8.1 line.
- W5 (T54, T55): on day 15 with every trial candidate marked and one unmarked day-16 candidate, `weekly` sends no notification.
- W6 (T56, T57): on day 15 with 0 trial candidates, `weekly` sends the REQ-8.4 line. A second run a week later does not send it.
- W7 (T58): `last-run` holds the four trial keys with the right values. After Task 3 lands, the weekly report file contains `Corrections:`.
- W8 (T51): a ledger with one `sig` entry and one correction verdict line gives the same `report` text outside the `Corrections:` section, and no `skipped` footer, as the ledger without the verdict.
- W9: `weekly` runs `apply_drops`. A noise-marked candidate with an excerpt has `""` after the run.

Test command: `caffeinate -i bash tests/warden_ledger.sh`

**Steps:**
- [ ] Write W1 to W9 and see them fail.
- [ ] Add the corrections lines to `status_lines`. Run W1 and W2.
- [ ] Add the drop, the lines, the trigger and the `last-run` keys to `weekly_cmd`. Run W3 to W9.
- [ ] Run the whole test file and see it pass.

## Waves

| Wave | Tasks | Why |
|---|---|---|
| 1 | 1, 2 | Task 1 owns the new module and its test. Task 2 owns the README and its test. |
| 2 | 3, 4, 5 | Each needs Task 1. Task 3 owns the lesson script, Task 4 the two new functions in the module, Task 5 the ledger module. |

Owned files per wave:
- Wave 1: Task 1 owns `warden_corrections.py` and `tests/warden_corrections_store.sh`. Task 2 owns `README.md` and `tests/readme_sections.sh`. No file is shared.
- Wave 2:
  - Task 3 owns `warden-lesson`, `correction-phrases.txt`, `hooks.json`, `tests/warden_hooks.sh`, `tests/warden_corrections_hook.sh` and the fixture.
  - Task 4 owns `warden_corrections.py`, appending only, and `tests/warden_corrections_cli.sh`.
  - Task 5 owns `warden_ledger.py` and `tests/warden_ledger.sh`.
  - No file is shared.

Wave 2 test command, run once after all three tasks report: `caffeinate -i bash tests/run.sh`. W7's report-file check and the CLI path of `review` and `mark --correction` work only after Task 3 lands. This full run is their first real proof.

After the last wave: the final review on `opus` (spec compliance, correctness, quality, risk R1 first), the fix wave and the scoped re-review, then `reconciling-specs`.

## Requirement coverage

| REQ | Task |
|---|---|
| REQ-1 | 3 |
| REQ-2 | 3 (REQ-2.7 lock in 1) |
| REQ-3 | 4 (resolve in 1) |
| REQ-4 | 4 (`add_lesson` in 3) |
| REQ-5 | 1 (run in 4 and 5) |
| REQ-6 | 1 (start in 3, `status` in 5) |
| REQ-7 | 1 (report hook, `from`, list in 3. REQ-7.8 proof in 5) |
| REQ-8 | 1 (lines), 5 (weekly) |
| REQ-9 | 1 (file forms), 3 (candidate keys, phrase file) |
| REQ-10 | 2 |

## Risks, worst first

- **R1: the hook leaks into the session.** Any stdout from a `UserPromptSubmit` hook becomes context. An exception printed by Python, or a warning, would inject text into every message. Task 3 carries this risk. H12 checks stdout and stderr for four payload kinds. The `try/except BaseException` and `python3 -I` guard it.
- **R2: paste text becomes an excerpt.** A masking bug at a window edge would store pasted job ads or logs. The masked text is the only source of the excerpt. H2, H3, H4, H6 and H9 attack the edges.
- **R3: a rewrite loses an append.** The async hook can append while `apply_drops` rewrites. S5 proves the lock. S4 proves the 1-second give-up.
- **R4: the trial line never stops, or never starts.** Off-by-one errors in the trial day decide both. S12, W3 and W4 pin day 14 against day 15.
- **R5: hook latency.** The module load and the phrase compile run on every message. The hook is async, and H15 holds the 100 ms median.
- **R6: the weekly job breaks.** An error in the corrections module would stop the Monday run. Task 5 catches it into `errors`. The existing weekly tests stay as the regression net.

Ruled out:
- A separate hook script. It would copy the scrub, the inbox guards and the write path.
- Reading the transcript at review time. The 30-day transcript cleanup would empty old candidates.
- A model classifier. The spec rules it out.
