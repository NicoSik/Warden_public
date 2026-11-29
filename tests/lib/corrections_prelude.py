"""Shared prelude for the correction tests. Run as: python3 -I corrections_prelude.py SDIR CODE [ARG...]

It loads the lesson script and warden_corrections.py (through the production loader wl._corrections(), which
sets cm.WL), defines the helpers below, then runs CODE with them in scope. WARDEN_LESSON_ROOT picks the inbox.
"""
import sys, os, json, io, argparse, datetime, importlib.machinery, importlib.util
sys.dont_write_bytecode = True
sdir = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("wl", sdir + "/warden-lesson")
spec = importlib.util.spec_from_loader("wl", loader)
wl = importlib.util.module_from_spec(spec); sys.modules["wl"] = wl; loader.exec_module(wl)
cm = wl._corrections()
D = datetime.datetime
START = "2026-11-01T08:00:00Z"


def utc(s): return D.fromisoformat(s.replace("Z", "+00:00"))


def mk(ts, sid="sess-aaaa-1111", ph="aaaaaaaaaaaa", phrases=("thats-wrong",), excerpt="no that is wrong", repo=""):
    return {"t": "correction", "src": "correction", "ts": ts, "session_id": sid, "prompt_id": "", "ph": ph,
            "phrases": list(phrases), "excerpt": excerpt, "repo": repo, "branch": "", "commit": ""}


def raw(name, lines):
    os.makedirs(wl.inbox(), exist_ok=True)
    with open(os.path.join(wl.inbox(), name), "a") as f:
        for l in lines: f.write((l if isinstance(l, str) else json.dumps(l)) + "\n")


def seed(*cands, start=START):
    raw("corrections.jsonl", ([{"t": "trial-start", "ts": start}] if start else []) + list(cands))


def verdict(c, status):
    raw("ledger.jsonl", [{"kind": "correction", "session_id": c["session_id"], "ph": c["ph"], "status": status,
                          "ts": "2026-11-05T00:00:00Z"}])


def lines(name="corrections.jsonl"):
    p = os.path.join(wl.inbox(), name)
    return open(p).read().splitlines() if os.path.exists(p) else []


def objs(name="corrections.jsonl"): return [json.loads(l) for l in lines(name)]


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
