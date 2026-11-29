#!/usr/bin/env bash
# REQ-5 to REQ-9. The correction candidate store, the trial and the views (warden_corrections.py).
. "$(dirname "$0")/lib/harness.sh"
harness_setup
export TZ=UTC
SDIR="$REPO_DIR/plugins/warden/scripts"

# cm NAME CODE: run CODE with `wl` (the lesson script) and `cm` (warden_corrections) loaded, on a fresh inbox.
# The prelude gives mk(), put(), raw() and ledger helpers. A passing CODE exits 0.
cm() {
  local name="$1" code="$2"
  ROOT="$(mktemp -d "$HARNESS_TMP/root.XXXXXX")/inbox"; export WARDEN_LESSON_ROOT="$ROOT"; unset WARDEN_LESSON_OFF
  local out
  if out=$(python3 -I -c '
import sys, os, json, datetime, importlib.machinery, importlib.util
sys.dont_write_bytecode = True
sdir = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("wl", sdir + "/warden-lesson")
spec = importlib.util.spec_from_loader("wl", loader)
wl = importlib.util.module_from_spec(spec); sys.modules["wl"] = wl; loader.exec_module(wl)
sp = importlib.util.spec_from_file_location("warden_corrections", sdir + "/warden_corrections.py")
cm = importlib.util.module_from_spec(sp); sys.modules["warden_corrections"] = cm; sp.loader.exec_module(cm)
cm.WL = wl
D = datetime.datetime
def utc(s): return D.fromisoformat(s.replace("Z", "+00:00"))
START = "2026-11-01T08:00:00Z"
def mk(ts, sid="sess-aaaa-1111", ph="aaaaaaaaaaaa", phrases=("thats-wrong",), excerpt="no that is wrong"):
    return {"t": "correction", "src": "correction", "ts": ts, "session_id": sid, "prompt_id": "", "ph": ph,
            "phrases": list(phrases), "excerpt": excerpt, "repo": "", "branch": "", "commit": ""}
def raw(name, lines):
    os.makedirs(wl.inbox(), exist_ok=True)
    with open(os.path.join(wl.inbox(), name), "a") as f:
        for l in lines: f.write((l if isinstance(l, str) else json.dumps(l)) + "\n")
def seed(*cands, start=START):
    raw("corrections.jsonl", ([{"t": "trial-start", "ts": start}] if start else []) + list(cands))
def verdict(c, status):
    raw("ledger.jsonl", [{"kind": "correction", "session_id": c["session_id"], "ph": c["ph"], "status": status, "ts": "2026-11-05T00:00:00Z"}])
def lines(name="corrections.jsonl"):
    p = os.path.join(wl.inbox(), name)
    return open(p).read().splitlines() if os.path.exists(p) else []
def objs(name="corrections.jsonl"): return [json.loads(l) for l in lines(name)]
exec(sys.argv[2])
' "$SDIR" "$code" 2>&1); then pass "$name"; else fail "$name: $out"; fi
}

# S1 (T36, T40)
cm "S1 hook_write(None) writes one trial-start, once" '
assert cm.hook_write(None, "2026-11-01T08:00:00Z") is True
assert objs() == [{"t": "trial-start", "ts": "2026-11-01T08:00:00Z"}], objs()
cm.hook_write(None, "2026-11-02T08:00:00Z")
assert len(lines()) == 1, lines()
'

# S2 (T11, T12)
cm "S2 same ID gives one candidate, other session gives two" '
c = mk("2026-11-01T09:00:00Z")
cm.hook_write(c, c["ts"]); cm.hook_write(c, c["ts"])
assert len([o for o in objs() if o["t"] == "correction"]) == 1, lines()
cm.hook_write(mk("2026-11-01T09:00:00Z", sid="sess-bbbb-2222"), c["ts"])
assert len([o for o in objs() if o["t"] == "correction"]) == 2, lines()
assert len(cm.read_store()["candidates"]) == 2
'

# S3
fresh_git() {
  GITROOT="$(mktemp -d "$HARNESS_TMP/git.XXXXXX")"; git init -q "$GITROOT"
}
fresh_git
ROOT="$GITROOT/inbox"; export WARDEN_LESSON_ROOT="$ROOT"
if out=$(python3 -I -c '
import sys, os, importlib.machinery, importlib.util
sys.dont_write_bytecode = True
sdir = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("wl", sdir + "/warden-lesson")
spec = importlib.util.spec_from_loader("wl", loader)
wl = importlib.util.module_from_spec(spec); sys.modules["wl"] = wl; loader.exec_module(wl)
sp = importlib.util.spec_from_file_location("warden_corrections", sdir + "/warden_corrections.py")
cm = importlib.util.module_from_spec(sp); sys.modules["warden_corrections"] = cm; sp.loader.exec_module(cm)
cm.WL = wl
c = {"t": "correction", "session_id": "s", "ph": "a" * 12, "ts": "2026-11-01T09:00:00Z", "phrases": ["x"], "excerpt": "e"}
assert cm.hook_write(c, c["ts"]) is False
assert not os.path.exists(wl.inbox()), os.listdir(wl.inbox())
' "$SDIR" 2>&1); then pass "S3 hook_write refuses inside a git work tree"; else fail "S3: $out"; fi

# S4 (T19)
cm "S4 lock held elsewhere: hook_write returns False in under 1.5 s" '
import subprocess, time
os.makedirs(wl.inbox(), exist_ok=True)
holder = subprocess.Popen([sys.executable, "-I", "-c",
    "import fcntl,os,sys,time\nfd=os.open(sys.argv[1],os.O_WRONLY|os.O_CREAT,0o600)\nfcntl.flock(fd,fcntl.LOCK_EX)\nprint(1,flush=True)\ntime.sleep(5)",
    cm.lock_path()], stdout=subprocess.PIPE, text=True)
holder.stdout.readline()
try:
    t = time.monotonic()
    r = cm.hook_write(mk("2026-11-01T09:00:00Z"), "2026-11-01T09:00:00Z", timeout=1.0)
    dt = time.monotonic() - t
finally:
    holder.kill(); holder.wait()
assert r is False and dt < 1.5, (r, dt)
assert lines() == [], lines()
'

# S5 (T37)
cm "S5 a candidate appended during apply_drops survives the rewrite" '
import subprocess, time
a = mk("2026-11-02T09:00:00Z"); b = mk("2026-11-03T09:00:00Z", sid="sess-bbbb-2222")
seed(a); verdict(a, "noise")
child = ("import sys,importlib.machinery,importlib.util\nsys.dont_write_bytecode=True\nd=sys.argv[1]\n"
  "l=importlib.machinery.SourceFileLoader(\"wl\",d+\"/warden-lesson\");s=importlib.util.spec_from_loader(\"wl\",l)\n"
  "w=importlib.util.module_from_spec(s);sys.modules[\"wl\"]=w;l.exec_module(w)\n"
  "p=importlib.util.spec_from_file_location(\"wc\",d+\"/warden_corrections.py\");c=importlib.util.module_from_spec(p);p.loader.exec_module(c);c.WL=w\n"
  "import json;print(c.hook_write(json.loads(sys.argv[2]),\"2026-11-03T09:00:00Z\",timeout=5.0))")
procs = []
orig = cm.read_verdicts
def slow():
    procs.append(subprocess.Popen([sys.executable, "-I", "-c", child, sdir_, json.dumps(b)], stdout=subprocess.PIPE, text=True,
                                   env=dict(os.environ)))
    time.sleep(0.6)
    return orig()
sdir_ = sys.argv[1]
cm.read_verdicts = slow
n = cm.apply_drops(utc("2026-11-05T00:00:00Z"))
cm.read_verdicts = orig
out = procs[0].communicate(timeout=10)[0].strip()
assert n == 1 and out == "True", (n, out)
cs = [o for o in objs() if o["t"] == "correction"]
assert [c["session_id"] for c in cs] == [a["session_id"], b["session_id"]], cs
assert cs[0]["excerpt"] == "" and cs[1]["excerpt"] == b["excerpt"], cs
'

# S6 (T32, T33) and S14 (T60)
cm "S6 noise verdict empties the excerpt only; real keeps it" '
a = mk("2026-11-02T09:00:00Z"); b = mk("2026-11-03T09:00:00Z", sid="sess-bbbb-2222")
seed(a, b)
assert cm.write_verdict(a, "noise", "2026-11-05T00:00:00Z")
assert cm.write_verdict(b, "real", "2026-11-05T00:00:01Z")
cs = [o for o in objs() if o["t"] == "correction"]
assert cs[0]["excerpt"] == "" and cs[0]["phrases"] == a["phrases"] and cs[0]["ts"] == a["ts"], cs[0]
assert cs[1]["excerpt"] == b["excerpt"], cs[1]
v = objs("ledger.jsonl")
assert [x["status"] for x in v] == ["noise", "real"], v
assert oct(os.stat(os.path.join(wl.inbox(), "corrections.jsonl")).st_mode & 0o777) == "0o600"
'
cm "S14 a verdict line holds exactly kind, session_id, ph, status, ts" '
a = mk("2026-11-02T09:00:00Z"); seed(a)
cm.write_verdict(a, "real", "2026-11-05T00:00:00Z")
v = objs("ledger.jsonl")[0]
assert sorted(v) == ["kind", "ph", "session_id", "status", "ts"] and v["kind"] == "correction", v
assert cm.read_verdicts()[(a["session_id"], a["ph"])]["status"] == "real"
'

# S7 (T34) and S8 (T35, T36)
cm "S7 an unmarked trial candidate keeps the 100-day-old excerpt" '
old = mk("2026-08-01T09:00:00Z", sid="sess-old-0001", ph="bbbbbbbbbbbb")
t = mk("2026-11-02T09:00:00Z")
seed(t, old, start="2026-11-01T08:00:00Z")
assert cm.apply_drops(utc("2026-11-09T00:00:00Z")) == 0
assert [o["excerpt"] for o in objs() if o["t"] == "correction"] == ["no that is wrong"] * 2
'
cm "S8 with every trial candidate marked the 100-day-old excerpt is dropped, 30-day stays" '
old = mk("2026-08-01T09:00:00Z", sid="sess-old-0001", ph="bbbbbbbbbbbb")
mid = mk("2026-10-10T09:00:00Z", sid="sess-mid-0001", ph="cccccccccccc")
t = mk("2026-11-02T09:00:00Z")
seed(t, old, mid, start="2026-11-01T08:00:00Z")
before = lines()[0]
verdict(t, "real")
assert cm.apply_drops(utc("2026-11-09T00:00:00Z")) == 1
cs = {o["session_id"]: o for o in objs() if o["t"] == "correction"}
assert cs["sess-old-0001"]["excerpt"] == "" and cs["sess-mid-0001"]["excerpt"] != "" and cs["sess-aaaa-1111"]["excerpt"] != ""
assert lines()[0] == before and len(lines()) == 4
'

# S9 (T41 to T45)
cm "S9 status_lines gives each of the five forms" '
N = utc
assert cm.status_lines(N("2026-11-01T00:00:00Z")) == ["corrections: trial not started"]
raw("corrections.jsonl", [mk("2026-11-01T09:00:00Z")])
assert cm.status_lines(N("2026-11-01T00:00:00Z")) == ["corrections: trial start missing"]
os.remove(os.path.join(wl.inbox(), "corrections.jsonl"))
a = mk("2026-11-02T09:00:00Z"); b = mk("2026-11-03T09:00:00Z", sid="sess-bbbb-2222"); late = mk("2026-11-20T09:00:00Z", sid="sess-late-0001", ph="dddddddddddd")
seed(a, b, late)
assert cm.status_lines(N("2026-11-05T00:00:00Z")) == ["corrections: trial day 5 of 14, 2 candidates, 2 unmarked"]
verdict(a, "real")
assert cm.status_lines(N("2026-11-20T10:00:00Z")) == ["corrections: trial ended (day 20), 2 candidates, 1 unmarked"]
verdict(b, "noise")
assert cm.status_lines(N("2026-11-20T10:00:00Z")) == ["corrections: trial ended (day 20), days 1-14: 1 real, 1 noise"]
os.remove(os.path.join(wl.inbox(), "corrections.jsonl")); seed(late)
assert cm.status_lines(N("2026-11-20T10:00:00Z")) == ["corrections: trial ended (day 20), 0 candidates"]
'

# S10 (T46, T47) and S11 (T48)
cm "S10 phrase rows, days 1-14 counts once, day-20 only after day 14" '
a = mk("2026-11-02T09:00:00Z", phrases=("a", "b")); late = mk("2026-11-20T09:00:00Z", sid="sess-late-0001", ph="dddddddddddd", phrases=("a",))
seed(a, late)
r = cm.report_lines()
assert r[0] == "Corrections:", r
assert "  a  c1  real 0  noise 0  unmarked 1" in r and "  b  c1  real 0  noise 0  unmarked 1" in r, r
assert "  days 1-14  c1  real 0  noise 0  unmarked 1" in r, r
assert "  after day 14  c1  real 0  noise 0  unmarked 1" in r, r
assert len(r) == 5, r
'
cm "S11 no report line holds an excerpt text" '
a = mk("2026-11-02T09:00:00Z", excerpt="UNIQUE-EXCERPT-TEXT"); seed(a)
assert cm.report_lines() and not any("UNIQUE-EXCERPT-TEXT" in l for l in cm.report_lines())
assert not any("UNIQUE-EXCERPT-TEXT" in l for l in cm.status_lines(utc("2026-11-05T00:00:00Z")))
'

# S12 (T52 to T57)
cm "S12 weekly_lines on day 14, 15, with day-16 candidate, and with 0 candidates" '
a = mk("2026-11-02T09:00:00Z"); seed(a)
assert cm.weekly_lines(utc("2026-11-14T12:00:00Z"), False)[0] == []
ls, st = cm.weekly_lines(utc("2026-11-15T12:00:00Z"), False)
assert ls == ["Correction trial: 14 days, 1 candidates, 1 unmarked. Run warden-lesson review."], ls
assert st["trial_day"] == 15 and st["trial_candidates"] == 1 and st["trial_unmarked"] == 1 and st["trial_empty_sent"] is False, st
verdict(a, "real")
raw("corrections.jsonl", [mk("2026-11-16T09:00:00Z", sid="sess-late-0001", ph="dddddddddddd")])
assert cm.weekly_lines(utc("2026-11-20T12:00:00Z"), False)[0] == []
os.remove(os.path.join(wl.inbox(), "corrections.jsonl")); seed()
ls, st = cm.weekly_lines(utc("2026-11-20T12:00:00Z"), False)
assert ls == ["Correction trial: 14 days, 0 candidates. Check the phrase list."] and st["trial_empty_sent"] is True, (ls, st)
ls, st = cm.weekly_lines(utc("2026-11-20T12:00:00Z"), True)
assert ls == [] and st["trial_empty_sent"] is True, (ls, st)
'

# S13 (T63)
cm "S13 a bad line is skipped, counted and warned about" '
a = mk("2026-11-02T09:00:00Z")
raw("corrections.jsonl", [{"t": "trial-start", "ts": START}, "{not json", a])
s = cm.read_store()
assert s["skipped"] == 1 and len(s["candidates"]) == 1, s
w = "corrections: skipped 1 unreadable lines"
assert w in cm.status_lines(utc("2026-11-05T00:00:00Z")) and w in cm.report_lines()
'

# S15
cm "S15 resolve: unique prefix, shared prefix, exact full ID" '
a = mk("2026-11-02T09:00:00Z", sid="sess-aaaa-1111", ph="aaaaaaaaaaaa")
b = mk("2026-11-02T09:00:00Z", sid="sess-aaaa-2222", ph="bbbbbbbbbbbb")
cs = [a, b]
assert cm.short_id(a) == "sess-aaa:aaaaaaaaaaaa"
assert cm.resolve("sess-aaa:aaa", cs) == [a]
assert cm.resolve("sess-aaa", cs) == cs
assert cm.resolve("sess-aaaa-1111:aaaaaaaaaaaa", cs) == [a]
assert cm.resolve("nope", cs) == []
'

harness_teardown
exit $((FAILURES > 0))
