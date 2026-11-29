# Intent: correction capture

Author: Nicolai. Date: 2026-11-29. Status: approved.

## Problem
Nicolai often corrects the agent with messages such as "du skulle…", "that's wrong" or "why did you…".
A correction usually holds a lesson. Today the only way to capture it is `warden-lesson add`.
Nobody runs that in the moment. The hook records failed commands, but it misses mistakes in behaviour.
Nobody knows how many corrections are real lessons. So nobody can decide yet whether the agent should be
prompted to log them.

## Proposed outcome
- When Nicolai sends a message that looks like a correction, a hook records a candidate lesson with
  `src: correction`. The session sees nothing.
- A candidate holds a scrubbed excerpt of about 120 characters, taken around the match. It also holds
  the IDs of all the phrases that matched, and the pointer.
- A message makes one candidate, even when several phrases match.
- `warden-lesson review` walks through the unmarked candidates. It shows each excerpt and takes `r`
  (real), `n` (noise) or `s` (skip). `warden-lesson mark` sets the verdict of one candidate.
- The report shows the real and noise counts for each phrase. A verdict counts toward each phrase that
  matched in its message. The counts show which phrases to keep.
- The trial lasts two weeks from the first capture. After day 14, every Monday notification carries one
  trial line while a candidate from days 1 to 14 is unmarked. Then the line stops.
- `status` shows the trial day count. When every candidate from days 1 to 14 is marked, `status` also
  shows the real and noise totals for those days.
- Capture runs the whole time. Candidates after day 14 show in the report. They do not keep the trial
  line alive.
- After the review, Nicolai decides in conversation whether the agent gets prompted to log corrections.

## Affected users and systems
- Nicolai, in every Claude Code session.
- The `warden` plugin: `hooks.json`, `warden-lesson`, `warden_ledger.py`, the weekly job and its
  notification.
- The lesson inbox in `~/.claude/lessons/`.

## Constraints
- Named exception: a record with `src: correction` holds message text. The 2026-10-lesson-capture rule
  "never transcript text" still holds for every other source.
- The excerpt is about 120 characters, taken around the match, and it passes the secret scrub.
- The pointer is the session ID, the message timestamp and a short hash of the prompt. The record never
  stores the full prompt.
- The hook scans only the first ~500 characters of a message.
- The hook ignores matches inside fenced code blocks and on `>`-quoted lines. Pasted material (job ads,
  logs, output from other sessions) must never become an excerpt or a false correction.
- The phrases live in a committed file in the plugin, one pattern per line, each with a short ID.
  Matching ignores case and needs word boundaries.
- The question phrases are specific: `har du (laget|gjort|husket|kjørt|sjekket)` and
  `did you (make|run|check|remember|forget)`. Bare "har du" and "did you" do not match.
- The hook is registered async, because it injects nothing and must not delay a message.
- The hook prints nothing, never blocks a message and never makes a model call.
- `WARDEN_LESSON_OFF=1` switches the hook off. A failed write is silent.
- The inbox stays outside every repository, with the 30-day session retention.
- Nothing changes the agent's behaviour or prompts during the trial.

## Out of scope
- Prompting the agent to log corrections. The trial informs that decision.
- Fuzzy or misspelled matches. Known limit: a misspelled phrase does not match.
- Corrections in subagent prompts or in the agent's own text.
- A model that classifies candidates.

## How we will know it worked
On or after the first Monday after day 14, the report shows a real and noise count for each phrase, and
every candidate from days 1 to 14 is marked. A test proves that a message whose correction phrase
appears only inside a paste records nothing. The per-phrase counts decide whether to prompt the agent.

## Decisions from the interview (2026-11-29)
- Q1: the excerpt is taken around the match, as a named exception for `src: correction` only.
- Q2: verdicts are `real` and `noise`, set by `warden-lesson mark` or `warden-lesson review`.
- Q3: the phrase file starts with Nicolai's phrases and close variants such as "you were supposed to",
  "that's not what I asked", "hvorfor gjorde du" and "det er feil".
- Q4: the trial line repeats every Monday after day 14 while a trial candidate is unmarked.
- O1: the trial line and the `status` totals count only days 1 to 14.
- O3: one candidate per message, with all matched phrase IDs.
- O4: the pointer is the session ID, the message timestamp and a short prompt hash.

## Open questions
- O2: what does the `UserPromptSubmit` payload hold for pasted text? It can be the expanded text, a
  `[Pasted text #N]` placeholder or text in tags. The paste guard depends on the answer. The spec checks
  a real payload.
- O5: what real/noise ratio for each phrase makes "prompt the agent" a yes? Nicolai decides after the
  review.
