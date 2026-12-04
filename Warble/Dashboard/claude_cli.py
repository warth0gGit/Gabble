"""Run the Claude Code CLI headless, read-only, inside the vault.

Shared by the dashboard chat (streaming), the insights builder and the market sweep (structured JSON).
Tools are limited to Read / Grep / Glob, permission prompts are auto-denied (dontAsk), no MCP servers,
no slash commands, no session saved: the CLI can look at the vault but can't change anything or go online.
The market sweep alone adds WebSearch and WebFetch (tools=..., allow=...) so it can read the news; it still
can't write: market.py saves the briefing itself.
"""
import json
import os
import shutil
import subprocess

import config

VAULT = config.VAULT
CLAUDE = os.environ.get("SECOND_BRAIN_CLAUDE") or shutil.which("claude") or os.path.expanduser("~/.local/bin/claude")
MODEL = os.environ.get("SECOND_BRAIN_MODEL", "sonnet")


def env():
    e = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SHELL")}
    e["PATH"] = os.pathsep.join([os.path.dirname(CLAUDE), "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
    return e


READ_ONLY = "Read,Grep,Glob"


def command(system, stream=False, schema=None, effort=None, budget=None, tools=READ_ONLY, allow=None, model=None):
    # --restricted: file tools confined to the vault, no settings files (so no hooks), no code-running tools
    cmd = [CLAUDE, "-p", "--restricted", "--model", model or MODEL, "--tools", tools, "--permission-mode", "dontAsk",
           "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence", "--append-system-prompt", system]
    if allow:   # tools that would otherwise ask (and so be refused under dontAsk), e.g. WebSearch for the market sweep
        cmd += ["--allowedTools", allow]
    if effort:
        cmd += ["--effort", effort]
    if budget:
        cmd += ["--max-budget-usd", str(budget)]
    if stream:
        cmd += ["--output-format", "stream-json", "--verbose", "--include-partial-messages"]
    else:
        cmd += ["--output-format", "json"]
    if schema:
        cmd += ["--json-schema", json.dumps(schema)]
    return cmd


def start(prompt, system, timeout=None, **kw):
    """Start the CLI with the prompt on stdin; returns the Popen (stdout = JSON lines or one JSON object).
    stderr goes to a temp file (p.err_text() reads it); with timeout, the process is killed even if it goes silent."""
    import tempfile
    import threading
    err = tempfile.TemporaryFile(mode="w+")
    p = subprocess.Popen(command(system, **kw), cwd=VAULT, env=env(), stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=err, text=True, bufsize=1)
    p.err_text = lambda: (err.seek(0), err.read())[1]
    if timeout:
        t = threading.Timer(timeout, lambda: p.poll() is None and p.kill())
        t.daemon = True
        t.start()
    p.stdin.write(prompt)
    p.stdin.close()
    return p
