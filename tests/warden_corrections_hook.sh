#!/usr/bin/env bash
# REQ-1, REQ-2, REQ-6 to REQ-9. The correction hook, the phrase file and the report section.
. "$(dirname "$0")/lib/harness.sh"
harness_setup
export TZ=UTC
LESSON="$REPO_DIR/plugins/warden/scripts/warden-lesson"
PHRASES="$REPO_DIR/plugins/warden/lessons/correction-phrases.txt"
FIX="$REPO_DIR/tests/fixtures/correction-paste-prompt.txt"

fresh() { ROOT="$(mktemp -d "$HARNESS_TMP/root.XXXXXX")/inbox"; export WARDEN_LESSON_ROOT="$ROOT"; unset WARDEN_LESSON_OFF; }
# payload PROMPT [SID] [PID]: a hook payload as JSON, built with jq so the prompt is escaped.
payload() { jq -cn --arg p "$1" --arg s "${2:-sess-1234-abcd}" --arg i "${3:-}" --arg c "$HARNESS_TMP" \
  '{hook_event_name:"UserPromptSubmit",prompt:$p,session_id:$s,prompt_id:$i,cwd:$c}'; }
# hook PAYLOAD [SCRIPT]: run the hook, keep stdout, stderr and the exit code.
hook() {
  printf '%s' "$1" | python3 -I "${2:-$LESSON}" correction >"$HARNESS_TMP/out" 2>"$HARNESS_TMP/err"
  RC=$?
}
cands() { [ -f "$ROOT/corrections.jsonl" ] && jq -c 'select(.t=="correction")' "$ROOT/corrections.jsonl" || true; }
ncands() { cands | grep -c . || true; }

# H1
fresh; hook "$(payload "that's wrong, use the other file")"
[ "$(ncands)" = 1 ] && [ "$(cands | jq -c .phrases)" = '["thats-wrong"]' ] && pass "H1: one candidate, thats-wrong" || fail "H1: $(cat "$ROOT/corrections.jsonl" 2>&1)"

# H2
fresh; hook "$(payload "$(cat "$FIX")")"
[ "$(ncands)" = 0 ] && [ "$(head -n1 "$ROOT/corrections.jsonl" | jq -r .t)" = trial-start ] && pass "H2: paste fixture gives no candidate, trial-start exists" || fail "H2"

# H3
fresh; hook "$(payload "$(printf 'see this\n```\nthat'"'"'s wrong\ndid you run it?\n```\nok')")"
[ "$(ncands)" = 0 ] && pass "H3: fenced block masked" || fail "H3: $(cands)"

# H4
fresh; hook "$(payload "$(printf '> that'"'"'s wrong\n  > did you run it?\nfine')")"
[ "$(ncands)" = 0 ] && pass "H4: quoted lines masked" || fail "H4: $(cands)"

# H5
fresh; hook "$(payload "$(printf 'x%.0s' $(seq 1 520)) that's wrong")"
[ "$(ncands)" = 0 ] && pass "H5: phrase after 500 characters not scanned" || fail "H5"

# H6
fresh; hook "$(payload "$(printf '<pasted_content id="x">\nlog\nthat'"'"'s wrong')")"
[ "$(ncands)" = 0 ] && pass "H6: unclosed paste masks to the end of the window" || fail "H6"

# H7
fresh; hook "$(payload "Har du kjørt testene?")"
[ "$(cands | jq -c .phrases)" = '["har-du-gjort"]' ] && pass "H7: Har du kjørt matches" || fail "H7a: $(cands)"
fresh; hook "$(payload "Har du tilgang til repoet?")"
[ "$(ncands)" = 0 ] && pass "H7: Har du tilgang does not match" || fail "H7b"

# H8
fresh; hook "$(payload "why did you do that, that's wrong")"
[ "$(ncands)" = 1 ] && [ "$(cands | jq -c .phrases)" = '["thats-wrong","why-did-you"]' ] && pass "H8: two phrases in phrase file order" || fail "H8: $(cands)"

# H9
fresh; hook "$(payload "$(printf 'do the thing\n<pasted_content id="p">\nsecretword secretword\n</pasted_content id="p">\nthat'"'"'s wrong')")"
ex="$(cands | jq -r .excerpt)"
[ "$(ncands)" = 1 ] && [ "${#ex}" -le 120 ] && ! grep -q secretword <<<"$ex" && pass "H9: excerpt capped, no pasted content" || fail "H9: $ex"

# H10
fresh; hook "$(payload "that's wrong, token=abc123def")"
ex="$(cands | jq -r .excerpt)"
case "$ex" in *'<secret>'*) ! grep -q abc123def <<<"$ex" && pass "H10: excerpt scrubbed" || fail "H10: $ex" ;; *) fail "H10: $ex" ;; esac

# H10b: a token straddling either edge of the excerpt
TOK="ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123"
B30="$(printf 'b%.0s' $(seq 1 30))"
fresh; hook "$(payload "$TOK $B30 x that's wrong and more words after it so the window goes on $B30 and on and on and on")"
ex="$(cands | jq -r .excerpt)"
case "$ex" in *EFGHIJKLM*|*XYZ0123*) fail "H10b: leading edge leaks: $ex" ;; *) pass "H10b: token at the start edge" ;; esac
fresh; hook "$(payload "start of text $B30 that's wrong then $(printf 'c%.0s' $(seq 1 25)) $TOK tail")"
ex="$(cands | jq -r .excerpt)"
case "$ex" in *ghp_ABC*|*XYZ0123*|*ABCDEFGH*) fail "H10b: trailing edge leaks: $ex" ;; *) pass "H10b: token at the end edge" ;; esac

# H10c: a JWT that starts before character 500 and runs past it
JWT="eyJhbGciOiJIUzI1NiJ9.$(printf 'A1b2%.0s' $(seq 1 35)).$(printf 'Z9y8%.0s' $(seq 1 35))"
fresh; hook "$(payload "$(printf 'w%.0s ' $(seq 1 215)) that's wrong $JWT tail")"
ex="$(cands | jq -r .excerpt)"
python3 -I - "$JWT" "$ex" <<'PY' && pass "H10c: JWT crossing the window edge is fully hidden" || fail "H10c: $ex"
import sys
jwt, ex = sys.argv[1], sys.argv[2]
assert "<secret>" in ex, ex
assert "eyJ" not in ex, ex
assert not any(jwt[i:i+4] in ex for i in range(len(jwt) - 3)), ex
PY
fresh; hook "$(payload "$(printf 'w%.0s ' $(seq 1 240)) that's wrong ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123 tail")"
ex="$(cands | jq -r .excerpt)"
case "$ex" in *ghp_*|*ABCDEF*) fail "H10c: token crossing 500 leaks: $ex" ;; *) pass "H10c: token crossing character 500 hidden" ;; esac

# H11
CP="$(mktemp -d "$HARNESS_TMP/plugin.XXXXXX")"; cp -R "$REPO_DIR/plugins/warden/." "$CP/"
printf 'bad\t(unclosed\n' >> "$CP/lessons/correction-phrases.txt"
fresh; hook "$(payload "that's wrong")" "$CP/scripts/warden-lesson"
[ "$(ncands)" = 1 ] && pass "H11: a bad pattern is skipped" || fail "H11: $(cat "$HARNESS_TMP/err")"

# H12: silent and exit 0 on every path
silent() {
  local name="$1"; shift
  if [ "$RC" = 0 ] && [ ! -s "$HARNESS_TMP/out" ] && [ ! -s "$HARNESS_TMP/err" ]; then pass "H12$name"; else fail "H12$name: rc=$RC out=$(cat "$HARNESS_TMP/out") err=$(cat "$HARNESS_TMP/err")"; fi
}
MATCH="$(payload "that's wrong")"
fresh; hook "$(payload "all fine")"; silent "a: miss"
fresh; hook "$MATCH"; silent "b: match"
fresh; hook "$(payload "all fine")"; chmod 400 "$ROOT/corrections.jsonl"; b="$(cat "$ROOT/corrections.jsonl")"; hook "$MATCH"; silent "c: failed write"
chmod 600 "$ROOT/corrections.jsonl"; [ "$(cat "$ROOT/corrections.jsonl")" = "$b" ] && pass "H12c: file unchanged" || fail "H12c: file changed"
fresh; mkdir -p "$ROOT"; chmod 500 "$ROOT"; hook "$MATCH"; silent "c2: blocked inbox"; chmod 700 "$ROOT"
XP="$(mktemp -d "$HARNESS_TMP/plugin.XXXXXX")"; cp -R "$REPO_DIR/plugins/warden/." "$XP/"
rm "$XP/lessons/correction-phrases.txt"; mkdir "$XP/lessons/correction-phrases.txt"
fresh; hook "$MATCH" "$XP/scripts/warden-lesson"; silent "d: exception inside the hook"
fresh; WARDEN_LESSON_OFF=1 hook "$MATCH"; silent "e: WARDEN_LESSON_OFF"
[ ! -e "$ROOT/corrections.jsonl" ] && pass "H14: WARDEN_LESSON_OFF leaves the inbox empty" || fail "H14"
fresh; hook "not json"; silent "f: not json"
fresh; hook "[]"; silent "g: array payload"

# H13
fresh; hook "not json"; r1=$RC
GR="$(mktemp -d "$HARNESS_TMP/git.XXXXXX")"; git init -q "$GR"; ROOT="$GR/inbox"; export WARDEN_LESSON_ROOT="$ROOT"; hook "$MATCH"; r2=$RC
fresh; mkdir -p "$ROOT"; chmod 500 "$ROOT"; hook "$MATCH"; r3=$RC; chmod 700 "$ROOT"
fresh; hook "$(payload "all fine")"; chmod 400 "$ROOT/corrections.jsonl"; hook "$MATCH"; r4=$RC; chmod 600 "$ROOT/corrections.jsonl"
[ "$r1$r2$r3$r4" = 0000 ] && [ ! -e "$GR/inbox/corrections.jsonl" ] && pass "H13: exit 0 for a bad payload, an inbox in git, a blocked inbox and a failed write" || fail "H13: $r1 $r2 $r3 $r4"

# H15
fresh; P500="$(payload "$(printf 'y%.0s' $(seq 1 500))")"
python3 -I - "$LESSON" "$P500" <<'PY' && pass "H15: median of 20 runs under 100 ms" || fail "H15: too slow"
import subprocess, sys, time, statistics
ts = []
for _ in range(20):
    t = time.perf_counter()
    subprocess.run(["python3", "-I", sys.argv[1], "correction"], input=sys.argv[2].encode(), capture_output=True)
    ts.append(time.perf_counter() - t)
m = statistics.median(ts)
print("median %.1f ms" % (m * 1000))
sys.exit(0 if m < 0.1 else 1)
PY

# H16
fresh; hook "$(payload "hello there")"
[ "$(wc -l < "$ROOT/corrections.jsonl" | tr -d ' ')" = 1 ] && [ "$(jq -r .t "$ROOT/corrections.jsonl")" = trial-start ] && pass "H16: trial-start on a miss" || fail "H16"

# H17
LONGP="that's wrong, use the other file $(printf 'z%.0s' $(seq 1 30)) and then $(printf 'q%.0s' $(seq 1 30)) the end of it all"
fresh; hook "$(payload "$LONGP" sess-1234-abcd 0b1c2d3e-aaaa)"
keys="$(cands | jq -c 'keys')"
want='["branch","commit","excerpt","ph","phrases","prompt_id","repo","session_id","src","t","ts"]'
[ "$keys" = "$want" ] && [ "$(cands | jq -r .prompt_id)" = 0b1c2d3e-aaaa ] \
  && [ "$(cands | jq --arg p "$LONGP" '[.[] | select(. == $p)] | length')" = 0 ] && ! grep -q transcript_path "$ROOT/corrections.jsonl" \
  && [ "$(cands | jq -r '.ph | length')" = 12 ] && pass "H17: candidate holds exactly the REQ-9.2 keys" || fail "H17: $keys"

# H18, H19
python3 -I - "$PHRASES" <<'PY' && pass "H18: phrase file compiles, IDs unique, no bare broad pattern" || fail "H18"
import re, sys
ids, bad = set(), []
for ln in open(sys.argv[1], encoding="utf-8"):
    ln = ln.rstrip("\n")
    if not ln.strip() or ln.startswith("#") or "\t" not in ln: continue
    i, p = ln.split("\t", 1)
    re.compile(r"\b(?:%s)\b" % p, re.I)
    assert i not in ids, i
    ids.add(i)
    assert p.strip().lower() not in ("har du", "did you"), p
PY
declare -a REQ98=("du skulle|du-skulle" "you were meant to|you-were-meant" "that's wrong|thats-wrong" "why did you|why-did-you" "you were supposed to|you-were-meant" "that's not what I asked|not-what-i-asked" "hvorfor gjorde du|hvorfor-gjorde-du" "det er feil|det-er-feil")
ok=1
for pair in "${REQ98[@]}"; do
  fresh; hook "$(payload "${pair%|*}")"
  cands | jq -e --arg id "${pair#*|}" '.phrases | index($id) != null' >/dev/null || { ok=0; fail "H19: ${pair%|*}"; }
done
[ $ok = 1 ] && pass "H19: every REQ-9.8 phrase matches its ID"

# H20
fresh; python3 -I -c '
import sys, importlib.machinery, importlib.util
sys.dont_write_bytecode = True
l = importlib.machinery.SourceFileLoader("wl", sys.argv[1]); s = importlib.util.spec_from_loader("wl", l)
wl = importlib.util.module_from_spec(s); sys.modules["wl"] = wl; l.exec_module(wl)
assert wl.add_lesson("x", correction="abcd1234:0123456789ab") is True
' "$LESSON" || fail "H20: add_lesson"
out="$(python3 -I "$LESSON" report)"
grep -q "from abcd1234:0123456789ab" <<<"$out" && pass "H20: report shows from <short ID>" || fail "H20: $out"

# H21
fresh; hook "$MATCH"
out="$(python3 -I "$LESSON" report)"
grep -q '^Corrections:' <<<"$out" && ! [ -e "$ROOT/ledger.jsonl" ] && pass "H21a: Corrections section without ledger.jsonl" || fail "H21a: $out"
mkdir -p "$ROOT"; printf '%s\n' '{"kind":"mark","slug":"zz","status":"real","ts":"2026-11-01T00:00:00Z"}' > "$ROOT/ledger.jsonl"
out="$(python3 -I "$LESSON" report)"
grep -q '^Corrections:' <<<"$out" && pass "H21b: Corrections section with ledger.jsonl" || fail "H21b: $out"

# H22
fresh; hook "$(payload "all fine")"
b1="$(python3 -I "$LESSON" list)"; b2="$(python3 -I "$LESSON" status | grep '^records:')"
hook "$MATCH"
a1="$(python3 -I "$LESSON" list)"; a2="$(python3 -I "$LESSON" status | grep '^records:')"
[ "$b1" = "$a1" ] && [ "$b2" = "$a2" ] && pass "H22: list and records: unchanged by a candidate" || fail "H22"

# H23
fresh; hook "$MATCH"
sid=sess-1234-abcd; ph="$(cands | jq -r .ph)"
mkdir -p "$ROOT"; jq -cn --arg s "$sid" --arg p "$ph" '{kind:"correction",session_id:$s,ph:$p,status:"noise",ts:"2026-11-01T00:00:00Z"}' > "$ROOT/ledger.jsonl"
before="$(cat "$ROOT/corrections.jsonl")"
hook "$(payload "that's wrong again" other-sess)"
[ "$(cands | head -n1)" = "$(printf '%s\n' "$before" | jq -c 'select(.t=="correction")')" ] && pass "H23: a hook run leaves a noise-marked excerpt unchanged" || fail "H23"

harness_teardown
exit $((FAILURES > 0))
