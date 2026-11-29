#!/usr/bin/env bash
# REQ-3 and REQ-4. The review and mark --correction commands (warden_corrections.py review_cmd, mark_cmd).
. "$(dirname "$0")/lib/harness.sh"
harness_setup
export TZ=UTC
SDIR="$REPO_DIR/plugins/warden/scripts"

# The runner loads the lesson script and warden_corrections (with mod.WL set), then runs CODE.
RUNNER="$HARNESS_TMP/runner.py"
cat > "$RUNNER" <<'PY'
import sys, os, json, io, argparse, importlib.machinery, importlib.util
sys.dont_write_bytecode = True
sdir = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("wl", sdir + "/warden-lesson")
spec = importlib.util.spec_from_loader("wl", loader)
wl = importlib.util.module_from_spec(spec); sys.modules["wl"] = wl; loader.exec_module(wl)
sp = importlib.util.spec_from_file_location("warden_corrections", sdir + "/warden_corrections.py")
cm = importlib.util.module_from_spec(sp); sys.modules["warden_corrections"] = cm; sp.loader.exec_module(cm)
cm.WL = wl
START = "2026-11-01T08:00:00Z"
def mk(ts, sid="sess-aaaa-1111", ph="aaaaaaaaaaaa", phrases=("thats-wrong",), excerpt="no that is wrong", repo=""):
    return {"t": "correction", "src": "correction", "ts": ts, "session_id": sid, "prompt_id": "", "ph": ph,
            "phrases": list(phrases), "excerpt": excerpt, "repo": repo, "branch": "", "commit": ""}
def raw(name, lines):
    os.makedirs(wl.inbox(), exist_ok=True)
    with open(os.path.join(wl.inbox(), name), "a") as f:
        for l in lines: f.write((l if isinstance(l, str) else json.dumps(l)) + "\n")
def seed(*cands): raw("corrections.jsonl", [{"t": "trial-start", "ts": START}] + list(cands))
def objs(name):
    p = os.path.join(wl.inbox(), name)
    return [json.loads(l) for l in open(p).read().splitlines()] if os.path.exists(p) else []
def verdicts(): return [o for o in objs("ledger.jsonl") if o.get("kind") == "correction"]
def run(fn, correction=None, status=None, slug=None):
    """Call fn(args), capture stdout and stderr, return (rc, out, err)."""
    a = argparse.Namespace(correction=correction, slug=slug, status=status)
    so, se, o, e = sys.stdout, sys.stderr, io.StringIO(), io.StringIO()
    sys.stdout, sys.stderr = o, e
    try: rc = fn(a)
    finally: sys.stdout, sys.stderr = so, se
    return rc, o.getvalue(), e.getvalue()
def mark(cid, status, extra=None):
    return run(cm.mark_cmd, correction=cid, slug=status, status=extra)
exec(sys.argv[2])
PY

fresh() { ROOT="$(mktemp -d "$HARNESS_TMP/root.XXXXXX")/inbox"; export WARDEN_LESSON_ROOT="$ROOT"; unset WARDEN_LESSON_OFF; }
py() { python3 -I "$RUNNER" "$SDIR" "$1" 2>&1; }

# cl NAME CODE: fresh inbox, run CODE; a passing CODE exits 0.
cl() {
  local name="$1" code="$2" out
  fresh
  if out=$(py "$code"); then pass "$name"; else fail "$name: $out"; fi
}

# tl NAME SEED ANSWERS CHECK: fresh inbox, run SEED, run review on a terminal with ANSWERS piped in, run CHECK.
# The terminal run prints the review output, then RC=<exit code>, into $OUT for CHECK to read through the OUT variable.
tl() {
  local name="$1" seedcode="$2" answers="$3" check="$4" out
  fresh
  py "$seedcode" >/dev/null
  # The answers wait until the child has started; script forwards an early EOF as ^D and loses them.
  OUT=$({ sleep 1; printf "$answers"; sleep 1; } | script -q /dev/null python3 -I "$RUNNER" "$SDIR" \
    'import sys; rc = cm.review_cmd(argparse.Namespace(correction=None, slug=None, status=None)); print("RC=%d" % rc)' 2>&1 | tr -d '\r')
  export OUT
  if out=$(py "$check"); then pass "$name"; else fail "$name: $out
--- review output ---
$OUT"; fi
}

THREE='
seed(mk("2026-11-03T09:00:00Z", sid="sess-cccc-3333", ph="cccccccccccc", phrases=("stop-that",), excerpt="third one", repo="repo-c"),
     mk("2026-11-01T09:00:00Z", sid="sess-aaaa-1111", ph="aaaaaaaaaaaa", excerpt="first one", repo="repo-a"),
     mk("2026-11-02T09:00:00Z", sid="sess-bbbb-2222", ph="bbbbbbbbbbbb", phrases=("thats-wrong", "stop-that"), excerpt="second one", repo=""))
'
ONE='seed(mk("2026-11-01T09:00:00Z"))'

# C1 (T20)
cl "C1 real on a short ID writes one verdict line" "$ONE"'
rc, out, err = mark("sess-aaa:aaaaaaaaaaaa", "real")
assert rc == 0, (rc, out, err)
v = verdicts()
assert len(v) == 1 and v[0]["status"] == "real" and v[0]["session_id"] == "sess-aaaa-1111" and v[0]["ph"] == "aaaaaaaaaaaa", v
'

# C2 (T21)
cl "C2 a unique 4-character prefix works" "$ONE"'
rc, out, err = mark("sess", "noise")
assert rc == 0 and len(verdicts()) == 1 and verdicts()[0]["status"] == "noise", (rc, out, err, verdicts())
'

# C3 (T22)
cl "C3 an unknown ID exits 2 with the REQ-3.2 text" "$ONE"'
rc, out, err = mark("zzzz", "real")
assert rc == 2 and "mark: no correction candidate matches zzzz" in err and not verdicts(), (rc, out, err)
'

# C4 (T23)
cl "C4 a shared prefix exits 2 and prints both short IDs" "$THREE"'
rc, out, err = mark("sess", "real")
assert rc == 2 and "mark: sess matches 3 candidates" in err, (rc, err)
for s in ("sess-aaa:aaaaaaaaaaaa", "sess-bbb:bbbbbbbbbbbb", "sess-ccc:cccccccccccc"):
    assert s in err.splitlines(), (s, err)
assert not verdicts()
'

# C5 (T24)
cl "C5 maybe exits 2 with the REQ-3.4 text, and a second positional exits 2" "$ONE"'
rc, out, err = mark("sess-aaa", "maybe")
assert rc == 2 and "mark: status must be real or noise" in err and not verdicts(), (rc, err)
rc, out, err = mark("sess-aaa", "real", extra="noise")
assert rc == 2 and not verdicts(), (rc, err)
'

# C6 (T25)
cl "C6 noise then real leaves real newest and prints the REQ-3.6 text" "$ONE"'
rc, out, err = mark("sess-aaa", "noise")
assert rc == 0 and "excerpt was dropped" not in out, (rc, out)
rc, out, err = mark("sess-aaa", "real")
assert rc == 0 and "excerpt was dropped when marked noise" in out, (rc, out, err)
assert cm.read_verdicts()[("sess-aaaa-1111", "aaaaaaaaaaaa")]["status"] == "real"
assert [v["status"] for v in verdicts()] == ["noise", "real"]
'

# C7 (T26)
tl "C7 review shows three candidates oldest first with date, repo, phrases, excerpt" "$THREE" 's\ns\ns\n' '
import os
out = os.environ["OUT"]
i1, i2, i3 = out.find("first one"), out.find("second one"), out.find("third one")
assert 0 < i1 < i2 < i3, out
assert "2026-11-01" in out and "repo-a" in out and "thats-wrong,stop-that" in out, out
second = [l for l in out.splitlines() if "second one" in l][0]
assert " - " in second or "\t-" in second, second
assert "0 marked, 3 skipped, 3 unmarked left" in out, out
'

# C8 (T27)
tl "C8 r, empty, n, s give one real, one noise, one unmarked" "$THREE" 'r\n\nn\ns\n' '
import os
out = os.environ["OUT"]
v = cm.read_verdicts()
assert v[("sess-aaaa-1111", "aaaaaaaaaaaa")]["status"] == "real", v
assert v[("sess-bbbb-2222", "bbbbbbbbbbbb")]["status"] == "noise", v
assert ("sess-cccc-3333", "cccccccccccc") not in v, v
assert "2 marked, 1 skipped, 1 unmarked left" in out, out
assert "lesson (enter to skip): " in out and "[r]eal [n]oise [s]kip [q]uit: " in out, out
assert "RC=0" in out, out
'

# C9 (T28)
tl "C9 n then q keeps the noise verdict" "$THREE" 'n\nq\n' '
import os
v = cm.read_verdicts()
assert v[("sess-aaaa-1111", "aaaaaaaaaaaa")]["status"] == "noise" and len(v) == 1, v
assert "1 marked, 0 skipped, 2 unmarked left" in os.environ["OUT"], os.environ["OUT"]
'

# C10 (T29)
tl "C10 r then a lesson text writes a manual.jsonl lesson with src user and the short ID" "$ONE" 'r\nfix the tests first\n' '
m = objs("manual.jsonl")
assert len(m) == 1 and m[0]["src"] == "user" and m[0]["correction"] == "sess-aaa:aaaaaaaaaaaa" and "fix the tests first" in json.dumps(m[0]), m
'

# C11 (T30)
tl "C11 r then an empty line writes no lesson" "$ONE" 'r\n\n' '
assert not objs("manual.jsonl"), objs("manual.jsonl")
assert cm.read_verdicts()[("sess-aaaa-1111", "aaaaaaaaaaaa")]["status"] == "real"
'

# C12 (T31)
fresh
py "$ONE" >/dev/null
OUT12=$(python3 -I "$RUNNER" "$SDIR" 'rc, out, err = run(cm.review_cmd); print(rc); print(err, end="")' </dev/null 2>&1)
if [ "$OUT12" = "$(printf '2\nreview: review needs a terminal')" ]; then pass "C12 review without a terminal exits 2"; else fail "C12: $OUT12"; fi

# C13
tl "C13 review shows the dropped-excerpt text for an empty excerpt" 'seed(mk("2026-11-01T09:00:00Z", excerpt=""))' 's\n' '
assert "(excerpt dropped after 90 days)" in __import__("os").environ["OUT"], __import__("os").environ["OUT"]
'

harness_teardown
exit $((FAILURES > 0))
