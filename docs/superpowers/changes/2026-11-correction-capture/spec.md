# Spec: correction-capture

Intent: `intent.md`. Date: 2026-11-29. Status: approved 2026-11-29 (rulings F1 and F2).

## Summary

This change adds a hook that records a candidate lesson when Nicolai sends a message that looks like a
correction. The hook injects nothing into the session. Nicolai marks each candidate real or noise with a
new review command, and the report counts the verdicts for each phrase. A two-week trial gives the
sample for the decision whether to prompt the agent to log corrections.

Size: 10 requirements from 33 intent items (9 outcome paragraphs, 15 constraints, 7 interview decisions,
2 open questions) and the four design sections approved on 2026-11-29. The tenth requirement is the
documentation. It stays separate because it has a different proof.

## Terms

- **The lesson script** is `plugins/warden/scripts/warden-lesson`.
- **The ledger module** is `plugins/warden/scripts/warden_ledger.py`.
- **The inbox** is `$WARDEN_LESSON_ROOT`, or `~/.claude/lessons/` when the variable is not set.
- **The correction hook** is the lesson script in its `correction` mode, run on `UserPromptSubmit`.
- **The candidate file** is `<inbox>/corrections.jsonl`.
- **The lock file** is `<inbox>/.corrections.lock`.
- **The phrase file** is `plugins/warden/lessons/correction-phrases.txt`.
- **A candidate** is one line of the candidate file with `"t": "correction"`.
- **The candidate ID** is the pair of the session ID and the prompt hash.
- **The short ID** is the first 8 characters of the session ID, a colon, and the prompt hash.
- **The prompt hash** is the first 12 hex characters of the SHA-256 of the full prompt, encoded as UTF-8.
- **The scan window** is the first 500 characters of the prompt.
- **The trial start** is the local date of the `trial-start` line.
- **The trial day** is today's local date minus the trial start, in days, plus one.
- **The trial window** is trial days 1 to 14. A trial candidate is a candidate whose `ts` falls in it.
- **A verdict** is `real` or `noise`. An unmarked candidate has no verdict.

## Requirements

### Behavior

**REQ-1** The correction hook MUST record one candidate for a message whose scan window matches at least
one phrase of the phrase file.
  - **REQ-1.1** The correction hook MUST scan only the scan window.
  - **REQ-1.2** The correction hook MUST ignore text between a `<pasted_content id="…">` line and the
    matching `</pasted_content id="…">` line. An opening line with no closing line in the scan window
    hides the rest of the scan window.
  - **REQ-1.3** The correction hook MUST ignore text inside a fenced code block. A fence that opens with
    no closing fence in the scan window hides the rest of the scan window.
  - **REQ-1.4** The correction hook MUST ignore every line whose first non-blank character is `>`.
  - **REQ-1.5** The correction hook MUST replace each ignored character with a space before it matches,
    so a match keeps its position.
  - **REQ-1.6** The correction hook MUST match each phrase without regard to case.
  - **REQ-1.7** The candidate MUST hold the IDs of all phrases that match, in phrase file order.
  - **REQ-1.8** The candidate MUST hold an excerpt of at most 120 characters, cut from the text after
    REQ-1.5 and centred on the first match. The correction hook MUST collapse each run of whitespace in
    the excerpt to one space.
  - **REQ-1.9** The correction hook MUST pass the excerpt through the existing secret scrub.
  - **REQ-1.10** The correction hook MUST NOT record a second candidate with the same candidate ID.
  - **REQ-1.11** The correction hook MUST record a separate candidate for the same text in a different
    session.
  - **REQ-1.12** The correction hook MUST skip a phrase file line whose pattern does not compile, and
    use the other lines.
  - **REQ-1.13** The correction hook MUST record nothing when no phrase matches.
  *Proof: T1 to T13 in `tests/warden_corrections.sh`.*
  *Source: outcome paragraphs 1 and 3, constraints 2 and 4 to 7, decisions Q1, Q3 and O3, open
  question O2 (answered by the hooks reference).*

**REQ-2** The correction hook MUST NOT change what the session sees or how fast a message goes out.
  - **REQ-2.1** The correction hook MUST print nothing on stdout and nothing on stderr.
  - **REQ-2.2** The correction hook MUST exit 0 in every case, including a bad payload, a blocked inbox
    and a failed write.
  - **REQ-2.3** The correction hook MUST do nothing when `WARDEN_LESSON_OFF` is `1`.
  - **REQ-2.4** The correction hook MUST NOT start a model call or a network call.
  - **REQ-2.5** `hooks.json` MUST register the correction hook on `UserPromptSubmit` with
    `"async": true` and no matcher.
  - **REQ-2.6** The median time of 20 correction hook runs on a 500-character prompt MUST be under the
    100 ms limit of the existing lesson hook test.
  - **REQ-2.7** The correction hook MUST wait at most 1 second for the lock file. When the wait ends
    without the lock, the correction hook MUST drop the candidate silently.
  *Proof: T14 to T19.*
  *Source: constraints 10 to 12.*

**REQ-3** `warden-lesson mark --correction <id> real|noise` MUST set the verdict of one candidate.
  - **REQ-3.1** The mark command MUST accept the short ID, the full candidate ID or any prefix of the
    short ID that matches exactly one candidate.
  - **REQ-3.2** The mark command MUST exit 2 with `no correction candidate matches <id>` when no
    candidate matches.
  - **REQ-3.3** The mark command MUST exit 2 with `<id> matches <N> candidates` and one short ID per line
    when more than one candidate matches.
  - **REQ-3.4** The mark command MUST exit 2 for a status other than `real` or `noise`.
  - **REQ-3.5** The newest verdict for a candidate MUST win. A re-mark is allowed.
  - **REQ-3.6** When a re-mark changes `noise` to `real`, the mark command MUST print
    `excerpt was dropped when marked noise`.
  *Proof: T20 to T25.*
  *Source: outcome paragraph 4, decision Q2.*

**REQ-4** `warden-lesson review` MUST walk through the unmarked candidates, oldest first.
  - **REQ-4.1** The review command MUST show the date, the repository, the phrase IDs and the excerpt of
    each candidate. An excerpt that the 90-day drop removed shows as `(excerpt dropped after 90 days)`.
  - **REQ-4.2** The review command MUST accept `r` (real), `n` (noise), `s` (skip) and `q` (quit).
  - **REQ-4.3** The review command MUST write each verdict before it shows the next candidate, so `q` or
    an interrupt loses no verdict already given.
  - **REQ-4.4** After `r`, the review command MUST ask `lesson (enter to skip):`.
  - **REQ-4.5** A non-empty answer MUST become a manual lesson with `src: user`, scrubbed and capped as
    `warden-lesson add` does, that carries the short ID of the candidate.
  - **REQ-4.6** An empty answer MUST write no lesson.
  - **REQ-4.7** The review command MUST end with `<N> marked, <M> skipped, <K> unmarked left`.
  - **REQ-4.8** The review command MUST exit 2 with `review needs a terminal` when stdin is not a
    terminal.
  *Proof: T26 to T31.*
  *Source: outcome paragraph 4, design section 2 addition.*

**REQ-5** The lesson script MUST limit how long it keeps excerpts.
  - **REQ-5.1** A `noise` verdict MUST remove the excerpt of its candidate from the candidate file. The
    candidate keeps its ID, `ts`, phrase IDs and pointer.
  - **REQ-5.2** A `real` verdict MUST keep the excerpt.
  - **REQ-5.3** The 90-day drop MUST remove the excerpt of each unmarked candidate whose `ts` is more
    than 90 days old.
  - **REQ-5.4** The 90-day drop MUST NOT act while a trial candidate is unmarked.
  - **REQ-5.5** The 90-day drop MUST run in `mark`, `review` and `weekly`. It MUST NOT run in the
    correction hook.
  - **REQ-5.6** A rewrite of the candidate file MUST NOT remove a line. The `trial-start` line and its `ts`
    stay.
  - **REQ-5.7** A rewrite MUST hold the lock file and replace the candidate file by rename. A candidate
    appended during the rewrite MUST survive it.
  *Proof: T32 to T38.*
  *Source: design section 2 and the Q5 ruling.*

**REQ-6** The correction hook MUST start the trial on its first run.
  - **REQ-6.1** When the candidate file is missing or empty, the correction hook MUST write one
    `trial-start` line under the lock, whether or not the message matches.
  - **REQ-6.2** The correction hook MUST NOT write a `trial-start` line to a candidate file that holds
    any line.
  - **REQ-6.3** `status` MUST print exactly one `corrections:` line, one of these:
    - `corrections: trial not started` when the candidate file has no `trial-start` line and no other
      line.
    - `corrections: trial start missing` when the candidate file has lines but no `trial-start` line.
    - `corrections: trial day <D> of 14, <C> candidates, <U> unmarked` on trial days 1 to 14.
    - `corrections: trial ended (day <D>), <C> candidates, <U> unmarked` after day 14 while a trial
      candidate is unmarked.
    - `corrections: trial ended (day <D>), days 1-14: <R> real, <X> noise` after day 14 when every trial
      candidate is marked. With 0 trial candidates the line ends `0 candidates`.
  - **REQ-6.4** The counts in REQ-6.3 MUST count only trial candidates.
  *Proof: T39 to T45.*
  *Source: outcome paragraph 6 and 7, decision O1, the design section 3 change.*

**REQ-7** The report MUST show a `Corrections:` section when the candidate file holds a candidate.
  - **REQ-7.1** The section MUST give one row for each phrase ID with trial candidates, as
    `<phrase-id>  c<N>  real <R>  noise <X>  unmarked <U>`, sorted by `c<N>`, largest first.
  - **REQ-7.2** A verdict MUST count toward each phrase ID that its candidate holds.
  - **REQ-7.3** The section MUST give one totals line for the trial window that counts each candidate
    once.
  - **REQ-7.4** The section MUST give one line for the candidates after the trial window, with the same
    four counts.
  - **REQ-7.5** The section MUST NOT show an excerpt.
  - **REQ-7.6** A lesson that carries a short ID MUST show `from <short ID>` in the `Lessons:` list.
  - **REQ-7.7** The section MUST appear both with and without a ledger.
  - **REQ-7.8** A correction verdict MUST NOT change the ledger report outside the `Corrections:`
    section, and MUST NOT count as an invalid ledger entry.
  - **REQ-7.9** Candidates MUST NOT count in the `records:` line of `status` or appear in
    `warden-lesson list`.
  *Proof: T46 to T51.*
  *Source: outcome paragraph 5, decision O3.*

**REQ-8** The weekly job MUST remind Nicolai of the trial after day 14.
  - **REQ-8.1** When the trial day is 15 or more and a trial candidate is unmarked, the Monday
    notification MUST carry `Correction trial: 14 days, <C> candidates, <U> unmarked. Run warden-lesson
    review.`
  - **REQ-8.2** The line in REQ-8.1 MUST trigger the notification on its own, as the version lines do.
  - **REQ-8.3** An unmarked candidate after the trial window MUST NOT trigger the line in REQ-8.1.
  - **REQ-8.4** When the trial day is 15 or more and the trial window has 0 candidates, the notification
    MUST carry `Correction trial: 14 days, 0 candidates. Check the phrase list.` once.
  - **REQ-8.5** `last-run` MUST record that the line in REQ-8.4 was sent, and later runs MUST NOT send
    it again.
  - **REQ-8.6** `last-run` MUST store the trial day, the trial candidate count and the unmarked count.
  - **REQ-8.7** The weekly report file MUST hold the `Corrections:` section.
  *Proof: T52 to T58.*
  *Source: outcome paragraph 6, decision Q4, the design section 3 change.*

### Data

**REQ-9** The candidate file, the ledger and the phrase file MUST hold these line forms.
  - **REQ-9.1** A `trial-start` line MUST hold `t` and `ts`, and nothing else.
  - **REQ-9.2** A candidate MUST hold `t`, `src` (`correction`), `ts`, `session_id`, `prompt_id`, `ph`,
    `phrases`, `excerpt`, `repo`, `branch` and `commit`. `prompt_id` is empty when the payload has none.
    The candidate ID stays the session ID plus the prompt hash (ruling F1).
  - **REQ-9.3** A candidate MUST NOT hold the prompt or the transcript path.
  - **REQ-9.4** A verdict line in `ledger.jsonl` MUST hold `kind` (`correction`), `session_id`, `ph`,
    `status` and `ts`.
  - **REQ-9.5** The phrase file MUST hold one `<id><TAB><pattern>` line per phrase. A line that starts
    with `#` is a comment.
  - **REQ-9.6** Every pattern in the phrase file MUST compile, and every ID MUST be unique.
  - **REQ-9.7** The phrase file MUST NOT hold a bare `har du` or a bare `did you` pattern. The question
    patterns are `har du (laget|gjort|husket|kjørt|sjekket)` and
    `did you (make|run|check|remember|forget)`.
  - **REQ-9.8** The phrase file MUST cover Nicolai's phrases "du skulle", "you were meant to", "that's
    wrong" and "why did you", and the variants "you were supposed to", "that's not what I asked",
    "hvorfor gjorde du" and "det er feil".
  - **REQ-9.9** Each unreadable line in the candidate file MUST be skipped. `status`, `report`, `review`
    and `mark` MUST print `skipped <N> unreadable lines` once when N is above 0.
  *Proof: T59 to T63.*
  *Source: constraints 1, 3, 8 and 9, decision O4, design sections 1 and 3.*

### Operations

**REQ-10** `README.md` MUST describe the correction capture.
  - **REQ-10.1** The README MUST name the hook, the candidate file, `review`, `mark --correction`, the
    trial, the 90-day drop and `WARDEN_LESSON_OFF`.
  - **REQ-10.2** The README MUST state two known limits: a misspelled phrase does not match, and a
    paste without `<pasted_content>` lines reads as typed text (ruling F2).
  *Proof: T64 greps the README for each name.*
  *Source: out-of-scope item 2, design section 4.*

## Test list

`tests/warden_corrections.sh` (temp inbox in `WARDEN_LESSON_ROOT`, fixed clock):
- T1: "that's wrong, use the other file" records one candidate with `thats-wrong`.
- T2: the phrase only inside `<pasted_content>` lines records nothing. The payload is a line taken from
  a real transcript.
- T3: the phrase only inside a fenced block records nothing.
- T4: the phrase only on a `>` line records nothing.
- T5: the phrase after character 500 records nothing.
- T6: an unclosed paste opening hides the rest of the scan window.
- T7: "Har du kjørt testene?" matches. "Har du tilgang til repoet?" does not.
- T8: one message with two phrases gives one candidate with both IDs, in file order.
- T9: the excerpt is at most 120 characters, centred on the match, with no paste text next to a paste.
- T10: a secret inside the excerpt becomes `<secret>`.
- T11: the same prompt twice in one session gives one candidate.
- T12: the same prompt in two sessions gives two candidates.
- T13: a phrase file with one bad pattern still matches the other phrases.
- T14: the hook prints nothing on stdout and stderr, for a match, a miss and a bad payload.
- T15: the hook exits 0 with a bad payload, a blocked inbox and an unwritable candidate file.
- T16: `WARDEN_LESSON_OFF=1` writes nothing, not even `trial-start`.
- T17: `hooks.json` registers `UserPromptSubmit` with `async: true` and no matcher. The existing event
  count test in `tests/warden_hooks.sh` expects six events.
- T18: the median of 20 runs on a 500-character prompt is under 100 ms.
- T19: a held lock makes the hook give up within about 1 second and write nothing.
- T20: `mark --correction <short ID> real` writes a verdict.
- T21: a unique prefix works.
- T22: an unknown ID exits 2 with the REQ-3.2 message.
- T23: a prefix that matches two candidates exits 2 and lists both.
- T24: a status other than `real` or `noise` exits 2.
- T25: a re-mark from `noise` to `real` wins and prints the REQ-3.6 message.
- T26: review shows the candidates oldest first, with the REQ-4.1 fields.
- T27: `r`, `n` and `s` give one real verdict, one noise verdict and one unmarked candidate.
- T28: `q` after one verdict keeps that verdict.
- T29: `r` with a lesson text writes a manual lesson with `src: user` and the short ID.
- T30: `r` with an empty answer writes no lesson.
- T31: review without a terminal exits 2.
- T32: a noise verdict removes the excerpt and keeps the phrases and the verdict.
- T33: a real verdict keeps the excerpt.
- T34: the 90-day drop does not act while a trial candidate is unmarked.
- T35: the 90-day drop removes old unmarked excerpts once every trial candidate is marked.
- T36: after both drops, the `trial-start` line and its `ts` are unchanged.
- T37: a candidate appended while a rewrite holds the lock survives the rewrite.
- T38: the hook never runs the 90-day drop.
- T39: the first hook run on a missing candidate file writes `trial-start`, with no match.
- T40: an existing candidate file gets no second `trial-start`.
- T41: `status` before any hook run prints `trial not started`.
- T42: `status` with 0 candidates on day 3 prints `trial day 3 of 14, 0 candidates, 0 unmarked`.
- T43: `status` on day 20 with unmarked trial candidates prints the `trial ended` form with counts.
- T44: `status` on day 20 with all trial candidates marked prints the real and noise totals.
- T45: a candidate after day 14 does not change the `status` counts.
- T46: the report rows count a two-phrase candidate in both rows, and the totals count it once.
- T47: the after-window line counts a day-20 candidate.
- T48: the report shows no excerpt.
- T49: a lesson from review shows `from <short ID>`.
- T50: the section appears with and without `ledger.jsonl`.
- T51: a correction verdict leaves the ledger report and the skipped-entry count unchanged outside
  the section. `status` `records:` and `list` ignore candidates.
- T52: day 14 sends no trial line.
- T53: day 15 with one unmarked trial candidate sends the REQ-8.1 line, with nothing else due.
- T54: day 15 with every trial candidate marked sends no trial line.
- T55: a day-16 unmarked candidate with every trial candidate marked sends no trial line.
- T56: day 15 with 0 trial candidates sends the REQ-8.4 line.
- T57: the next weekly run does not send the REQ-8.4 line again.
- T58: `last-run` holds the trial counts, and the weekly report file holds the section.
- T59: a candidate holds exactly the REQ-9.2 keys and no prompt, and `prompt_id` comes from the payload.
- T60: a verdict line holds exactly the REQ-9.4 keys.
- T61: every phrase file pattern compiles, every ID is unique, and no bare `har du` or `did you`
  pattern exists.
- T62: the phrase file matches each REQ-9.8 phrase.
- T63: an unreadable candidate line is skipped, and `status` prints the warning once.
- T64: the README names every REQ-10.1 item and the known limit.

## Non-goals

- Prompting the agent to log corrections. The trial informs that decision.
- Fuzzy or misspelled matches. A misspelled phrase does not match. This is a known limit.
- Corrections in subagent prompts or in the agent's own text. Subagent prompts do not reach
  `UserPromptSubmit`.
- A model that classifies candidates. The hook makes no model call.
- A threshold for the decision (open question O5). Nicolai sets it after the review.

## Constraints applied

Rules and area guides:
- `CLAUDE.md`: test first, reuse the existing helpers, one check with a pass or fail result. REQ-1.9
  reuses the secret scrub. REQ-3 extends the existing `mark` command. REQ-8 extends the weekly job.
- 2026-10-lesson-capture intent: "never transcript text". REQ-9.3 keeps the full prompt out. The excerpt
  is the named exception from the intent, for `src: correction` only.
- 2026-10-lesson-capture spec: the hook never blocks, a failed write is silent, and
  `WARDEN_LESSON_OFF` switches it off. REQ-2 applies all three to the correction hook.
- The hooks reference at `code.claude.com/docs/en/hooks`, read on 2026-11-29: plain stdout from a
  `UserPromptSubmit` hook becomes context. `async: true` is allowed there. `UserPromptSubmit` takes no
  matcher. Pastes arrive expanded between `<pasted_content>` lines. REQ-1.2, REQ-2.1 and REQ-2.5 follow
  from these.
- `plugins/superpowers/AGENTS.md` applies to `plugins/superpowers`. This change edits nothing there.

Policy skills: this is a tooling repository with no product domain, and it has no policy skill. One item
touches personal data: the correction hook stores excerpts of Nicolai's own messages. REQ-1.9, REQ-5 and
REQ-9.3 limit what it keeps.

## Flagged concerns

- **F1: the payload has a `prompt_id`.** The hooks reference lists `prompt_id`, a UUID for the prompt in
  progress. Decision O4 named three pointer fields: the session ID, the timestamp and the prompt hash. It
  did not know about `prompt_id`. Options:
  - (a) Keep the three fields. The candidate ID stays the session ID plus the prompt hash.
  - (b) Store `prompt_id` as a fourth pointer field, and keep the candidate ID as it is. The field is an
    identifier, not prompt text, and it locates the message in the transcript exactly.

  Recommendation: (b). Owner: Nicolai. **Ruling 2026-11-29: (b).** REQ-9.2 adds `prompt_id`.
- **F2: unmarked pastes.** The hooks reference says Claude Code wraps a paste in `<pasted_content>`
  lines "in sessions where Claude Code marks pasted text". In other sessions a paste arrives as bare
  text. The hook cannot tell it apart from typed text, so only the scan window and the fence and quote
  rules guard it. Options:
  - (a) Accept this as a known limit. The README states it.
  - (b) Also skip a message longer than a set size, for example 2,000 characters. This loses real
    corrections in long messages.

  Recommendation: (a). Owner: Nicolai. **Ruling 2026-11-29: (a).** REQ-10.2 states the limit. The
  hand-over check records whether a paste in Nicolai's normal setup arrives with the markers, and a
  follow-up README edit states that result.

## Open questions carried from intent

- O2, the paste form: answered by the hooks reference and by a transcript line from this session.
  REQ-1.2 states the guard. F2 states the remaining gap.
- O5, the decision threshold: still open. Nicolai answers it after the review.
- The intent resolved all other questions. Their answers are in REQ-1, REQ-3, REQ-6 and REQ-9.

## Design notes

- The correction hook is a new mode of the lesson script. It reuses the inbox guards, the secret scrub
  and the write path. The verdict, review, drop, status and weekly code lives in the ledger module.
- The candidate file sits outside the 30-day session retention, as `manual.jsonl` does. The 90-day drop
  and the noise drop limit the stored text instead.
- The candidate file is the only inbox file that the lesson script rewrites. The lock file and the
  rename keep the appends of the hook safe.
- Hand-over after the merge: Nicolai starts one session with `WARDEN_LESSON_ROOT` set to a temporary
  folder and sends a message with a paste and a plain correction. The check records whether the
  paste arrived with `<pasted_content>` lines, and a follow-up README edit states the result. Then a normal session with one real
  message makes `status` show `corrections: trial day 1 of 14`.
