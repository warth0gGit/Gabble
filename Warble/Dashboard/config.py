"""Where the dashboard finds things.

IBM Warble sets these when it starts the server; the defaults suit running it by hand.
  SECOND_BRAIN_VAULT     the notes folder (an Obsidian vault)
  SECOND_BRAIN_CALLS     the folder Warble saves call transcripts in (inside the vault)
  SECOND_BRAIN_HOME      where the dashboard keeps its own files: insights, locks, your action order
  SECOND_BRAIN_PORT      the local port (the server only listens on 127.0.0.1)
  SECOND_BRAIN_OWNER     the full name of the person whose notes these are
  SECOND_BRAIN_CALLNAME  what to call them on the Today page
  SECOND_BRAIN_FONTS     a folder of IBM Plex .ttf files for the page
Settings chosen in IBM Warble's own Settings window are read from warble-settings.json in HOME,
fresh each time, so a change shows without restarting the server.
"""
import json
import os


def _path(name, default):
    return os.path.abspath(os.path.expanduser(os.environ.get(name) or default))


VAULT = _path("SECOND_BRAIN_VAULT", "~/Documents/Obsidian Vault/Second Brain")
CALLS = _path("SECOND_BRAIN_CALLS", os.path.join(VAULT, "Call Transcripts", "Calls"))
INBOX = os.path.join(VAULT, "Sources", "Inbox")
_LEGACY = os.path.expanduser("~/.claude/second-brain")   # the older stand-alone dashboard kept its files here
HOME = _path("SECOND_BRAIN_HOME", _LEGACY if os.path.isdir(_LEGACY) else "~/Library/Application Support/Warble/second-brain")
PORT = int(os.environ.get("SECOND_BRAIN_PORT") or 8800)
OWNER = " ".join((os.environ.get("SECOND_BRAIN_OWNER") or "").split())
CALLNAME = " ".join((os.environ.get("SECOND_BRAIN_CALLNAME") or (OWNER.split(" ")[0] if OWNER else "")).split())
FONTS = os.environ.get("SECOND_BRAIN_FONTS") or ""
SETTINGS_FILE = os.path.join(HOME, "warble-settings.json")
os.makedirs(HOME, exist_ok=True)

# Survives vault_data being reloaded for every snapshot (e.g. transcript headers by file and mtime).
CACHE = {}


def settings():
    try:
        with open(SETTINGS_FILE) as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def calls_top():
    """The vault folder that holds the transcripts ("Call Transcripts"), or None when it's outside the vault."""
    rel = os.path.relpath(CALLS, VAULT)
    return None if rel.startswith("..") else rel.split(os.sep)[0]


def about(limit=1500):
    """Who the notes belong to, in their own words: the start of an 'About me' note or the vault's AGENTS.md."""
    for rel in ("Context/About me.md", "AGENTS.md", "CLAUDE.md"):
        try:
            with open(os.path.join(VAULT, rel)) as f:
                text = f.read(limit * 2)
        except OSError:
            continue
        text = text.split("\n---\n", 1)[-1] if text.startswith("---\n") else text
        return text.strip()[:limit]
    return ""


def who():
    return OWNER or "the owner of these notes"
