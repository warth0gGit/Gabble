#!/usr/bin/env python3
"""One lock for everything that edits the vault's Actions.md (scripts, the dashboard server, Claude runs).

The lock is a directory that appears atomically with its owner info already inside (built under a
temp name, then renamed into place). An expired or abandoned lock is taken over by renaming it away,
which only one contender can do. Holders are identified by a random token, not by name.

CLI (for Claude runs that edit across several tool calls):
  actionslock.py acquire OWNER [TTL_SECONDS]   waits up to 60 s; prints the token; exit 75 if busy
  actionslock.py renew OWNER [TTL_SECONDS]     extend it before each edit in a long run (exit 75 if lost)
  actionslock.py release OWNER                 releases the lock this OWNER acquired via the CLI
  actionslock.py status
Python:
  with actionslock.held("reminders-sync", ttl=600): ...
"""
import contextlib
import fcntl
import json
import os
import shutil
import sys
import time
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import config  # noqa: E402

BASE = config.HOME   # shared with the update run and the older stand-alone dashboard, so they never edit at once
LOCKDIR = os.path.join(BASE, "actions.lockdir")
INFO = os.path.join(LOCKDIR, "owner.json")
TOKENS = os.path.join(BASE, "actionslock.tokens.json")   # CLI owner -> token, so `release` works later
GRACE = 5   # seconds an info-less lock dir is trusted before it counts as abandoned
GUARD = os.path.join(BASE, "actionslock.guard")


@contextlib.contextmanager
def _guard():
    """Serialise every lock decision (check + rename) across processes, so none can interleave.
    Held for milliseconds only; the OS releases it if a process dies."""
    with open(GUARD, "a") as g:
        fcntl.flock(g, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(g, fcntl.LOCK_UN)


def _read():
    try:
        with open(INFO) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def _discard(path):
    shutil.rmtree(path, ignore_errors=True)


def _take_over(token, expected):
    """Rename the lock we judged stale out of the way, then delete it.

    `expected` is the token we saw (None = an info-less lock). If what we actually moved is a
    different, fresh lock (someone took over first), put it straight back and delete nothing.
    """
    graveyard = f"{LOCKDIR}.stale.{token}"
    try:
        os.rename(LOCKDIR, graveyard)
    except OSError:
        return
    try:
        with open(os.path.join(graveyard, "owner.json")) as f:
            moved = json.load(f).get("token")
    except (OSError, ValueError):
        moved = None
    if moved != expected:
        try:
            os.rename(graveyard, LOCKDIR)   # restore the live lock we displaced
        except OSError:
            pass   # a third process already locked; the displaced holder's release/mtime check will notice
        return
    _discard(graveyard)


def acquire(owner, ttl=300, wait=60):
    """Return a token when acquired, or None if still busy after `wait` seconds."""
    token = uuid.uuid4().hex
    deadline = time.time() + wait
    while True:
        with _guard():
            if _try_once(owner, token, ttl):
                return token
        if time.time() > deadline:
            return None
        time.sleep(0.5)


def _try_once(owner, token, ttl):
    """One acquisition attempt. Caller holds the guard, so the check and the rename are one step."""
    for _ in range(2):   # second pass only after clearing a stale lock
        tmp = f"{LOCKDIR}.tmp.{token}"
        os.mkdir(tmp)
        with open(os.path.join(tmp, "owner.json"), "w") as f:
            json.dump({"owner": owner, "token": token, "pid": os.getpid(), "since": time.time(),
                       "expires": time.time() + ttl}, f)
        try:
            os.rename(tmp, LOCKDIR)   # fails if a (non-empty) lock dir already exists
            return True
        except OSError:
            _discard(tmp)
        info = _read()
        if info is not None and info.get("expires", 0) < time.time():
            _take_over(token, info.get("token"))
            continue
        if info is None:
            try:
                age = time.time() - os.path.getmtime(LOCKDIR)
            except OSError:
                continue   # vanished between checks
            if age > GRACE:
                _take_over(token, None)
                continue
        return False
    return False


def release(token):
    with _guard():
        info = _read()
        if info is None or info.get("token") != token:
            return False
        graveyard = f"{LOCKDIR}.released.{token}"
        try:
            os.rename(LOCKDIR, graveyard)
        except OSError:
            return False
    _discard(graveyard)
    return True


def renew(token, ttl=300):
    """Extend a lock we hold. Returns False if it is no longer ours."""
    with _guard():
        info = _read()
        if info is None or info.get("token") != token:
            return False
        info["expires"] = time.time() + ttl
        tmp = os.path.join(LOCKDIR, f"owner.json.{token}")
        with open(tmp, "w") as f:
            json.dump(info, f)
        os.replace(tmp, INFO)
        return True


def holder():
    info = _read()
    if not info:
        return None
    return {"owner": info.get("owner"), "since": info.get("since"), "expires": info.get("expires")}


@contextlib.contextmanager
def held(owner, ttl=600, wait=60):
    """For scripts and the CLI only: exits the process (75) if busy. Servers must call
    acquire(owner, ttl, wait=0) and answer 423 with holder() instead."""
    token = acquire(owner, ttl, wait)
    if token is None:
        h = holder() or {}
        sys.stderr.write(f"Actions.md is locked by {h.get('owner')}; try again shortly.\n")
        sys.exit(75)
    try:
        yield token
    finally:
        release(token)


def _save_token(owner, token):
    """Record (token) or forget (None) the CLI owner's token, inside the guard and atomically."""
    with _guard():
        t = _tokens()
        if token is None:
            t.pop(owner, None)
        else:
            t[owner] = token
        tmp = TOKENS + f".{os.getpid()}"
        with open(tmp, "w") as f:
            json.dump(t, f)
        os.replace(tmp, TOKENS)


def _tokens():
    try:
        with open(TOKENS) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
    if cmd == "acquire":
        owner = sys.argv[2]
        tok = acquire(owner, int(sys.argv[3]) if len(sys.argv) > 3 else 300)
        if tok is None:
            print(f"busy: held by {(holder() or {}).get('owner')}")
            sys.exit(75)
        _save_token(owner, tok)
        print(f"acquired {tok}")
    elif cmd == "renew":
        ok = renew(_tokens().get(sys.argv[2], ""), int(sys.argv[3]) if len(sys.argv) > 3 else 300)
        print("renewed" if ok else "not held by this owner (re-acquire before editing)")
        sys.exit(0 if ok else 75)
    elif cmd == "release":
        owner = sys.argv[2]
        ok = release(_tokens().get(owner, ""))
        if ok:
            _save_token(owner, None)
        print("released" if ok else "not held by this owner")
    else:
        h = holder()
        print("free" if not h else f"held by {h['owner']} for {int(h['expires'] - time.time())}s more")
