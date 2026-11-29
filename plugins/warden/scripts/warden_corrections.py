"""The correction candidate store, the 14-day trial and the views over them.

warden-lesson loads this file by path. It sets WL to the lesson script module before any function here runs.
The hook path calls only hook_write, which never raises.
"""
import datetime
import fcntl
import json
import os
import sys
import time

WL = None  # Set by warden-lesson's _corrections() before any function here runs.

TRIAL_DAYS = 14
DROP_AFTER_DAYS = 90
REQ_8_1 = "Correction trial: 14 days, {c} candidates, {u} unmarked. Run warden-lesson review."
REQ_8_4 = "Correction trial: 14 days, 0 candidates. Check the phrase list."


def candidates_path():
    return os.path.join(WL.inbox(), "corrections.jsonl")


def lock_path():
    return os.path.join(WL.inbox(), ".corrections.lock")


class locked:
    """Hold flock(LOCK_EX) on the lock file. Yields True with the lock held, False after `timeout` seconds."""

    def __init__(self, timeout):
        self.timeout = timeout
        self.fd = None

    def __enter__(self):
        deadline = time.monotonic() + self.timeout
        try:
            path = lock_path()
            WL._make_dirs(WL.inbox(), path)
            fd = os.open(path, os.O_WRONLY | os.O_CREAT, 0o600)
        except OSError:
            return False
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                self.fd = fd
                return True
            except OSError:
                if time.monotonic() >= deadline:
                    os.close(fd)
                    return False
                time.sleep(0.02)

    def __exit__(self, *exc):
        if self.fd is not None:
            try:
                fcntl.flock(self.fd, fcntl.LOCK_UN)
            finally:
                os.close(self.fd)
                self.fd = None
        return False


def _id(c):
    return (c.get("session_id"), c.get("ph"))


def hook_write(candidate, now_ts, timeout=1.0):
    try:
        if WL.blocked_reasons():
            return False
        path = candidates_path()
        empty = not os.path.exists(path) or os.path.getsize(path) == 0
        if not empty and candidate is None:
            return True
        with locked(timeout) as got:
            if not got:
                return False
            store = read_store()
            if not store["has_lines"]:
                if not WL.write_line(path, {"t": "trial-start", "ts": now_ts}):
                    return False
            if candidate is not None:
                if any(_id(c) == _id(candidate) for c in store["candidates"]):
                    return True
                return bool(WL.write_line(path, candidate))
            return True
    except Exception:
        return False


def _parse_lines(path):
    """Return (objects, skipped). Blank lines are ignored. Lines that are not a JSON object count as skipped."""
    objs, skipped = [], 0
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for ln in f:
                if not ln.strip():
                    continue
                try:
                    d = json.loads(ln)
                except ValueError:
                    skipped += 1
                    continue
                if isinstance(d, dict):
                    objs.append(d)
                else:
                    skipped += 1
    except OSError:
        pass
    return objs, skipped


def _is_candidate(d):
    return d.get("t") == "correction" and isinstance(d.get("session_id"), str) and isinstance(d.get("ph"), str)


def read_store():
    objs, skipped = _parse_lines(candidates_path())
    start_ts, cands, seen = None, [], set()
    for d in objs:
        if d.get("t") == "trial-start" and start_ts is None and isinstance(d.get("ts"), str):
            start_ts = d["ts"]
        elif _is_candidate(d) and _id(d) not in seen:
            seen.add(_id(d))
            cands.append(d)
    return {"start_ts": start_ts, "has_lines": bool(objs) or skipped > 0, "candidates": cands, "skipped": skipped}


def read_verdicts():
    out = {}
    for d in WL._read_lines(os.path.join(WL.inbox(), "ledger.jsonl")):
        if (d.get("kind") == "correction" and d.get("status") in ("real", "noise")
                and isinstance(d.get("session_id"), str) and isinstance(d.get("ph"), str)):
            out[_id(d)] = d
    return out


def short_id(c):
    return c["session_id"][:8] + ":" + c["ph"]


def resolve(text, candidates):
    exact = [c for c in candidates if c["session_id"] + ":" + c["ph"] == text]
    if exact:
        return exact[:1]
    return [c for c in candidates if short_id(c).startswith(text)]


def _local(ts):
    return datetime.datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone()


def _local_date(ts):
    try:
        return _local(ts).date()
    except (ValueError, TypeError, AttributeError):
        return None


def _now_local(now):
    return now.astimezone()


def trial(store, today):
    start = _local_date(store["start_ts"]) if store.get("start_ts") else None
    if start is None:
        return {"started": False, "day": None, "start": None}
    return {"started": True, "day": (today - start).days + 1, "start": start}


def is_trial(c, start):
    d = _local_date(c.get("ts", ""))
    return d is not None and 1 <= (d - start).days + 1 <= TRIAL_DAYS


def counts(cands, verdicts):
    real = sum(1 for c in cands if verdicts.get(_id(c), {}).get("status") == "real")
    noise = sum(1 for c in cands if verdicts.get(_id(c), {}).get("status") == "noise")
    return {"c": len(cands), "real": real, "noise": noise, "unmarked": len(cands) - real - noise}


def write_verdict(c, status, now_ts):
    line = {"kind": "correction", "session_id": c["session_id"], "ph": c["ph"], "status": status, "ts": now_ts}
    if not WL.write_line(os.path.join(WL.inbox(), "ledger.jsonl"), line):
        return False
    apply_drops(datetime.datetime.fromisoformat(now_ts.replace("Z", "+00:00")))
    return True


def apply_drops(now):
    if WL.blocked_reasons():
        return 0
    now = _now_local(now)
    with locked(5.0) as got:
        if not got:
            return 0
        store = read_store()
        verdicts = read_verdicts()
        cands = store["candidates"]
        drop = {_id(c) for c in cands if verdicts.get(_id(c), {}).get("status") == "noise"}
        tr = trial(store, now.date())
        if tr["started"]:
            tcs = [c for c in cands if is_trial(c, tr["start"])]
            if all(_id(c) in verdicts for c in tcs):
                cutoff = now - datetime.timedelta(days=DROP_AFTER_DAYS)
                for c in cands:
                    if _id(c) in verdicts:
                        continue
                    try:
                        if _local(c.get("ts", "")) < cutoff:
                            drop.add(_id(c))
                    except (ValueError, TypeError, AttributeError):
                        pass
        path = candidates_path()
        try:
            with open(path, encoding="utf-8", errors="replace", newline="") as f:
                raw = f.readlines()
        except OSError:
            return 0
        out, emptied = [], 0
        for ln in raw:
            try:
                d = json.loads(ln)
            except ValueError:
                d = None
            if isinstance(d, dict) and _is_candidate(d) and _id(d) in drop and d.get("excerpt"):
                d["excerpt"] = ""
                ln = json.dumps(d, ensure_ascii=False, separators=(",", ":")) + "\n"
                emptied += 1
            out.append(ln)
        if not emptied:
            return 0
        tmp = path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, "".join(out).encode("utf-8"))
        finally:
            os.close(fd)
        os.replace(tmp, path)
        return emptied


def _trial_view(now):
    store = read_store()
    verdicts = read_verdicts()
    tr = trial(store, now.astimezone().date())
    tcs = [c for c in store["candidates"] if tr["started"] and is_trial(c, tr["start"])]
    return store, verdicts, tr, tcs


def _skipped_line(store):
    return "corrections: skipped %d unreadable lines" % store["skipped"]


def status_lines(now):
    store, verdicts, tr, tcs = _trial_view(now)
    n = counts(tcs, verdicts)
    if not tr["started"]:
        line = "corrections: trial start missing" if store["has_lines"] else "corrections: trial not started"
    elif tr["day"] <= TRIAL_DAYS:
        line = "corrections: trial day %d of %d, %d candidates, %d unmarked" % (
            tr["day"], TRIAL_DAYS, n["c"], n["unmarked"])
    elif n["c"] == 0:
        line = "corrections: trial ended (day %d), 0 candidates" % tr["day"]
    elif n["unmarked"] > 0:
        line = "corrections: trial ended (day %d), %d candidates, %d unmarked" % (tr["day"], n["c"], n["unmarked"])
    else:
        line = "corrections: trial ended (day %d), days 1-14: %d real, %d noise" % (tr["day"], n["real"], n["noise"])
    lines = [line]
    if store["skipped"]:
        lines.append(_skipped_line(store))
    return lines


def _row(label, n):
    return "  %s  c%d  real %d  noise %d  unmarked %d" % (label, n["c"], n["real"], n["noise"], n["unmarked"])


def report_lines():
    store = read_store()
    if not store["candidates"]:
        return []
    verdicts = read_verdicts()
    now = datetime.datetime.now().astimezone()
    tr = trial(store, now.date())
    inside = [c for c in store["candidates"] if tr["started"] and is_trial(c, tr["start"])]
    after = [c for c in store["candidates"] if c not in inside]
    by_phrase = {}
    for c in inside:
        for p in c.get("phrases") or []:
            by_phrase.setdefault(p, []).append(c)
    rows = sorted(((p, counts(cs, verdicts)) for p, cs in by_phrase.items()), key=lambda r: (-r[1]["c"], r[0]))
    lines = ["Corrections:"]
    lines += [_row(p, n) for p, n in rows]
    lines.append(_row("days 1-14", counts(inside, verdicts)))
    lines.append(_row("after day 14", counts(after, verdicts)))
    if store["skipped"]:
        lines.append(_skipped_line(store))
    return lines


def weekly_lines(now, empty_sent):
    store, verdicts, tr, tcs = _trial_view(now)
    n = counts(tcs, verdicts)
    lines, sent = [], bool(empty_sent)
    if tr["started"] and tr["day"] > TRIAL_DAYS:
        if n["unmarked"] > 0:
            lines.append(REQ_8_1.format(c=n["c"], u=n["unmarked"]))
        elif n["c"] == 0 and not sent:
            lines.append(REQ_8_4)
            sent = True
    return lines, {"trial_day": tr["day"], "trial_candidates": n["c"],
                   "trial_unmarked": n["unmarked"], "trial_empty_sent": sent}


def _warn_skipped(store):
    if store["skipped"] > 0:
        print("corrections: skipped %d unreadable lines" % store["skipped"], file=sys.stderr)


def mark_cmd(args):
    """warden-lesson mark --correction <id> real|noise. args.slug holds the status."""
    store = read_store()
    _warn_skipped(store)
    text, status = args.correction, args.slug
    if args.status is not None:
        print("mark: --correction takes one status", file=sys.stderr)
        return 2
    found = resolve(text, store["candidates"])
    if not found:
        print("mark: no correction candidate matches %s" % text, file=sys.stderr)
        return 2
    if len(found) > 1:
        print("mark: %s matches %d candidates" % (text, len(found)), file=sys.stderr)
        for c in found:
            print(short_id(c), file=sys.stderr)
        return 2
    if status not in ("real", "noise"):
        print("mark: status must be real or noise", file=sys.stderr)
        return 2
    c = found[0]
    previous = read_verdicts().get(_id(c), {}).get("status")
    if not write_verdict(c, status, WL._now()):
        print("mark: could not write the verdict", file=sys.stderr)
        return 1
    if previous == "noise" and status == "real":
        print("excerpt was dropped when marked noise")
    return 0


def review_cmd(args):
    """warden-lesson review: walk the unmarked candidates, oldest first."""
    if not sys.stdin.isatty():
        print("review: review needs a terminal", file=sys.stderr)
        return 2
    now = WL._ledger().now()
    apply_drops(now)
    store = read_store()
    _warn_skipped(store)
    verdicts = read_verdicts()
    todo = sorted((c for c in store["candidates"] if _id(c) not in verdicts), key=lambda c: c.get("ts", ""))
    marked = skipped = 0
    try:
        for c in todo:
            day = _local_date(c.get("ts", ""))
            print("%s  %s  %s  %s" % (day.isoformat() if day else "-", c.get("repo") or "-",
                                      ",".join(c.get("phrases") or []),
                                      c.get("excerpt") or "(excerpt dropped after 90 days)"))
            while True:
                answer = input("[r]eal [n]oise [s]kip [q]uit: ").strip().lower()
                if answer in ("r", "n", "s", "q"):
                    break
            if answer == "q":
                break
            if answer == "s":
                skipped += 1
                continue
            if not write_verdict(c, "real" if answer == "r" else "noise", WL._now()):
                print("review: could not write the verdict", file=sys.stderr)
                break
            marked += 1
            if answer == "r":
                lesson = input("lesson (enter to skip): ").strip()
                if lesson:
                    WL.add_lesson(lesson, "user", short_id(c))
    except (EOFError, KeyboardInterrupt):
        print()
    apply_drops(now)
    print("%d marked, %d skipped, %d unmarked left" % (marked, skipped, len(todo) - marked))
    return 0
