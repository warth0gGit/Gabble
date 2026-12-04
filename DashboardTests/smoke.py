"""Smoke test for IBM Warble's pages, run by the GitHub build on the finished app.

Starts the app's own Python and pages server (as IBM Warble does when it
opens) on a copy of the made-up notes in sample-vault, then checks that the
pages, the data behind them, the fonts and adding an action all work, that
the Market page gets its briefings and alerts (and a Run now with no Claude
says why it failed), and that nothing was written inside the signed app.

Usage: python3 DashboardTests/smoke.py build/Build/Products/Release/Warble.app
"""
import datetime
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))


def fail(message, output=None):
    print(f"::error::Pages smoke test: {message}")
    if output:
        print("Server output:\n" + "".join(output)[-4000:])
    sys.exit(1)


def files_in(folder):
    found = set()
    for root, dirs, names in os.walk(folder):
        for name in dirs + names:
            found.add(os.path.relpath(os.path.join(root, name), folder))
    return found


def main():
    app = os.path.abspath(sys.argv[1])
    resources = os.path.join(app, "Contents", "Resources")
    python = os.path.join(resources, "python", "bin", "python3")
    server = os.path.join(resources, "Dashboard", "server.py")
    for path in (python, server):
        if not os.path.exists(path):
            fail(f"missing from the app: {os.path.relpath(path, app)}")

    version = subprocess.run([python, "-B", "-I", "-c",
                              "import sys, ssl, sqlite3, json, http.server, fcntl; print(sys.version.split()[0])"],
                             capture_output=True, text=True, timeout=60)
    if version.returncode != 0:
        fail("the bundled Python doesn't run", [version.stdout, version.stderr])
    print(f"Bundled Python {version.stdout.strip()} runs")

    before = files_in(app)
    work = tempfile.mkdtemp(prefix="warble-smoke-")
    vault = os.path.join(work, "Second Brain")
    shutil.copytree(os.path.join(HERE, "sample-vault"), vault)
    # The sample morning briefing becomes today's, so its alert counts as new and the timer doesn't sweep.
    briefing = os.path.join(vault, "Market", "Daily sweep", "2026-12-04 Market sweep.md")
    with open(briefing, encoding="utf-8") as f:
        text = f.read().replace("date: 2026-12-04", f"date: {datetime.date.today().isoformat()}", 1)
    with open(briefing, "w", encoding="utf-8") as f:
        f.write(text)
    home = os.path.join(work, "home")
    os.makedirs(home)
    env = dict(os.environ,
               SECOND_BRAIN_VAULT=vault,
               SECOND_BRAIN_CALLS=os.path.join(vault, "Call Transcripts", "Calls"),
               SECOND_BRAIN_HOME=home,
               SECOND_BRAIN_PORT="8800",
               SECOND_BRAIN_OWNER="Sam Ortiz",
               SECOND_BRAIN_CALLNAME="Sam",
               SECOND_BRAIN_FONTS=resources,
               SECOND_BRAIN_CLAUDE=os.path.join(work, "no-claude"))   # never a real Claude (or the web) in CI
    env.pop("SECOND_BRAIN_PARENT_WATCH", None)

    proc = subprocess.Popen([python, "-B", "-I", server], cwd=home, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    output = []
    reader = threading.Thread(target=lambda: [output.append(line) for line in proc.stdout], daemon=True)
    reader.start()
    try:
        port = None
        deadline = time.time() + 45
        while time.time() < deadline and port is None:
            for line in list(output):
                if line.startswith("WARBLE-DASHBOARD-PORT "):
                    port = int(line.split()[1])
            if proc.poll() is not None and port is None:
                fail(f"the server stopped (code {proc.returncode})", output)
            time.sleep(0.2)
        if port is None:
            fail("the server didn't say which port it's on within 45 seconds", output)
        base = f"http://127.0.0.1:{port}"
        print(f"Server is up on {base}")

        def get(path):
            with urllib.request.urlopen(base + path, timeout=30) as response:
                return response.status, response.read()

        def post(path, body):
            request = urllib.request.Request(base + path, data=json.dumps(body).encode(),
                                             headers={"Content-Type": "application/json"}, method="POST")
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.status, json.loads(response.read())

        status, page = get("/?app=1")
        if status != 200 or b"<html" not in page.lower():
            fail(f"the page didn't load (HTTP {status})", output)
        print(f"Page: {len(page)} bytes")

        status, raw = get("/snapshot")
        snapshot = json.loads(raw)
        if status != 200 or not isinstance(snapshot, dict):
            fail("/snapshot didn't return the notes", output)
        print("Snapshot keys: " + ", ".join(sorted(snapshot)[:20]))
        mine = json.dumps(snapshot)
        if "Northwind" not in mine:
            fail("the snapshot doesn't have the sample actions in it", output)

        status, raw = get("/info")
        info = json.loads(raw)
        if status != 200 or info.get("vault") != vault:
            fail(f"/info names the wrong notes folder: {info.get('vault')}", output)

        status, font = get("/fonts/IBMPlexSans-Regular.ttf")
        if status != 200 or len(font) < 10000:
            fail("the IBM Plex font didn't load", output)

        status, result = post("/api/add", {"text": "Smoke test: send Sam the deck", "due": "2026-12-11"})
        if status != 200 or not result.get("ok"):
            fail(f"adding an action failed: {result}", output)
        with open(os.path.join(vault, "Actions.md"), encoding="utf-8") as f:
            if "Smoke test: send Sam the deck 📅 2026-12-11" not in f.read():
                fail("the new action isn't in Actions.md", output)
        print("Added an action to Actions.md")

        # An answered Housekeeping question stops counting as needing you straight away,
        # although it stays in the queue until the next update applies it.
        status, result = post("/api/answer", {"id": "dq-b2b2b2", "q": "Archive meeting notes older than 6 months?", "a": "No"})
        if status != 200 or not result.get("ok"):
            fail(f"answering a Housekeeping question failed: {result}", output)
        status, raw = get("/snapshot")
        answers = {d["id"]: d.get("answer") for d in json.loads(raw).get("decisions", [])}
        if answers.get("dq-b2b2b2") != "No" or answers.get("dq-a1a1a1") is not None:
            fail(f"the answer didn't come back with its question: {answers}", output)
        print("Answered a Housekeeping question")

        # Market: the sample briefing and conference note, the alert behind the Today banner and the badge.
        status, raw = get("/snapshot")
        notes = json.loads(raw).get("market", {}).get("notes", [])
        kinds = [n.get("kind") for n in notes]
        if kinds != ["daily", "conference"]:
            fail(f"the Market page didn't get the sample notes: {kinds}", output)
        daily = notes[0]
        if len(daily.get("items", [])) != 3 or len(daily.get("takeaways", [])) != 3 or not daily.get("alertNew"):
            fail(f"the sample briefing didn't come through whole: {len(daily.get('items', []))} stories, "
                 f"{len(daily.get('takeaways', []))} takeaways, new alert {daily.get('alertNew')}", output)
        if [i.get("kind") for i in daily["items"]] != ["competitor", "competitor", "market"] or not daily["items"][0].get("means"):
            fail(f"the stories lost their kinds or what they mean: {daily['items'][0]}", output)
        status, result = post("/api/market_seen", {"ids": [daily["alertId"]]})
        if status != 200 or not result.get("ok"):
            fail(f"marking the alert as seen failed: {result}", output)
        status, raw = get("/snapshot")
        if json.loads(raw)["market"]["notes"][0].get("alertNew"):
            fail("the alert still counts as new after Got it", output)
        print(f"Market: {len(notes)} notes, {len(daily['items'])} stories, alert marked as seen")

        # The timer's check: today's briefing is in (or it's not time yet), so it doesn't sweep.
        sweep = subprocess.run([python, "-B", "-I", os.path.join(resources, "Dashboard", "market.py"), "sweep", "--if-due"],
                               cwd=home, env=env, capture_output=True, text=True, timeout=60)
        if sweep.returncode != 0 or not sweep.stdout.startswith("market: ") or "saved" in sweep.stdout:
            fail(f"the market timer's check went wrong (code {sweep.returncode})", [sweep.stdout, sweep.stderr])
        print("Market timer: " + sweep.stdout.strip())

        # Run now with no Claude on the machine fails quickly and says why.
        status, result = post("/api/market_run", {})
        if status != 200 or not result.get("ok"):
            fail(f"Run now failed to start: {result}", output)
        market = {}
        deadline = time.time() + 30
        while time.time() < deadline:
            status, raw = get("/info")
            market = json.loads(raw).get("market", {})
            if market.get("error") and not market.get("busy") and not market.get("running"):
                break
            time.sleep(0.5)
        if "can't find Claude Code" not in (market.get("error") or ""):
            fail(f"Run now with no Claude didn't say why it failed: {market}", output)
        print("Market Run now without Claude: " + market["error"])
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()

    added = sorted(files_in(app) - before)
    if added:
        fail("the pages wrote inside the signed app: " + ", ".join(added[:10]))
    shutil.rmtree(work, ignore_errors=True)
    print("Pages smoke test passed")


if __name__ == "__main__":
    main()
