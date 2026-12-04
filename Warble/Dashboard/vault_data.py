#!/usr/bin/env python3
"""Read the second-brain vault into one JSON snapshot for the dashboard.

Usage: vault_data.py [out.json]   (prints to stdout without an argument)
Every action is keyed by its 🆔 (sb- = yours; tm- = other people's).
"""
import datetime as dt
import hashlib
import json
import os
import re
import sys
import time
import urllib.parse

import config

VAULT = config.VAULT
VAULT_NAME = os.path.basename(VAULT)
WATCH_DIRS = ("", "Meetings", "Daily", "People", "Programs", "Context", "Market")

TASK_RE = re.compile(r"^- \[( |x|X|-)\] (.*)$")   # "-" = dropped (Obsidian Tasks "cancelled")
ID_RE = re.compile(r"\s*🆔 ((?:sb|tm)-[0-9a-f]{6})")
DUE_RE = re.compile(r"\s*📅 (\d{4}-\d{2}-\d{2})")
DONE_RE = re.compile(r"\s*[✅❌] (\d{4}-\d{2}-\d{2})")   # ✅ done / ❌ dropped
SET_RE = re.compile(r"\s*\*\((set[^)]*)\)\*")
LINK_RE = re.compile(r"\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\\?\|([^\]]+))?\]\]")
OWNER_RE = re.compile(r"^\[\[([^\]|]+)\]\]:\s*")


def read(rel):
    p = os.path.join(VAULT, rel)
    return open(p).read() if rel and os.path.exists(p) else ""


def note_index():
    idx = {}
    for root, dirs, files in os.walk(VAULT):
        dirs[:] = [d for d in dirs if not d.startswith(".") and not (root == VAULT and d == config.calls_top())]
        for f in files:
            if f.endswith(".md"):
                idx.setdefault(f[:-3], os.path.relpath(os.path.join(root, f), VAULT))
    return idx


NOTES = note_index()


def transcript_index():
    """Warble transcripts by basename (they live under Call Transcripts/, which note_index skips)."""
    idx, base = {}, config.CALLS
    for root, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for f in files:
            if f.endswith(".md"):
                idx.setdefault(f[:-3], os.path.relpath(os.path.join(root, f), VAULT))
    return idx


TRANSCRIPTS = transcript_index()
_MEETING_TRANSCRIPT = {}


def obsidian_url(name):
    rel = NOTES.get(name)
    if not rel:
        return None
    return "obsidian://open?vault=" + urllib.parse.quote(VAULT_NAME) + "&file=" + urllib.parse.quote(rel[:-3])


def file_url(rel):
    return "obsidian://open?vault=" + urllib.parse.quote(VAULT_NAME) + "&file=" + urllib.parse.quote(rel[:-3])


def transcript_url(meeting_name):
    """Obsidian link to the Warble transcript behind a meeting note (from its `transcript:` frontmatter)."""
    if meeting_name not in _MEETING_TRANSCRIPT:
        url = None
        rel = NOTES.get(meeting_name)
        if rel and rel.startswith("Meetings/"):
            m = re.search(r'^transcript:\s*"?\[\[([^\]|#]+)', read(rel), re.M)
            t = TRANSCRIPTS.get(m.group(1).strip()) if m else None
            url = file_url(t) if t else None
        _MEETING_TRANSCRIPT[meeting_name] = url
    return _MEETING_TRANSCRIPT[meeting_name]


def unlink(text):
    return LINK_RE.sub(lambda m: (m.group(2) or m.group(1)).strip(), text)


def links_to_parts(text):
    """Split text into [{t}] / [{t, note, url}] parts so the UI can render links safely."""
    parts, pos = [], 0
    for m in LINK_RE.finditer(text):
        if m.start() > pos:
            parts.append({"t": text[pos:m.start()]})
        name = m.group(1).strip()
        parts.append({"t": (m.group(2) or name).strip(), "note": name, "url": obsidian_url(name)})
        pos = m.end()
    if pos < len(text):
        parts.append({"t": text[pos:]})
    return parts


def parse_task(line, section, sub):
    m = TASK_RE.match(line.strip())
    if not m:
        return None
    done, body = m.group(1) != " ", m.group(2)
    aid, due, closed, inferred = (rx.search(body) for rx in (ID_RE, DUE_RE, DONE_RE, SET_RE))
    for rx in (ID_RE, DUE_RE, DONE_RE, SET_RE):
        body = rx.sub("", body)
    body = body.replace("⚠️", "").strip()
    # The source is the last " · " segment (action text itself may contain " · ").
    text, source = body.rsplit(" · ", 1) if " · " in body else (body, "")
    owner = None
    om = OWNER_RE.match(text)
    if om:
        owner, text = om.group(1), text[om.end():]
    text = text.strip()
    if text and text[0].islower():
        text = text[0].upper() + text[1:]
    src = LINK_RE.search(source)
    return {
        "key": aid.group(1) if aid else "h-" + hashlib.sha1(line.strip().encode()).hexdigest()[:10],
        "synced": bool(aid and aid.group(1).startswith("sb-")),
        "done": done,
        "dropped": m.group(1) == "-",
        "closed": closed.group(1) if closed else None,
        "due": due.group(1) if due else None,
        "inferred": bool(inferred),
        "owner": owner,
        "parts": links_to_parts(text),
        "links": [p["note"] for p in links_to_parts(text) if "note" in p],
        "source": (src.group(2) or src.group(1)) if src else (source.strip() or None),
        "sourceNote": src.group(1).strip() if src else None,
        "sourceUrl": obsidian_url(src.group(1)) if src else None,
        "transcriptUrl": transcript_url(src.group(1).strip()) if src else None,
        "section": section,
        # where the action lives when open (ticked items sit under "## Done", so derive it)
        "origin": "Mine" if (aid and aid.group(1).startswith("sb-")) or section == "Mine"
                  else "Waiting on" if owner else "Team / unowned",
        "fromPhone": "from reminders" in source.lower(),   # by provenance, not by which subsection it sits in
    }


def actions():
    out, section, sub = [], None, None
    for line in read("Actions.md").splitlines():
        if line.startswith("## "):
            section, sub = line[3:].strip(), None
        elif line.startswith("### "):
            sub = line[4:].strip()
        elif section:
            t = parse_task(line, section, sub)
            if t:
                out.append(t)
    return out


def person_info(name):
    text = read(NOTES.get(name, ""))
    info = {}
    for key in ("Role", "Org", "Based"):
        m = re.search(r"^- \*\*" + key + r":\*\* (.+)$", text, re.M)
        if m:
            info[key.lower()] = unlink(m.group(1)).strip()
    owns = re.search(r"^## Owns\n((?:- .*\n?)+)", text, re.M)
    info["owns"] = [unlink(l[2:]).replace("**", "").strip() for l in owns.group(1).splitlines()] if owns else []
    return info


def section_lines(text, heading_rx):
    m = re.search(r"^## " + heading_rx + r".*\n((?:(?!## ).*\n?)*)", text, re.M)
    return m.group(1).splitlines() if m else []


def meeting_notes():
    out = []
    for name, rel in NOTES.items():
        if rel.startswith("Meetings/") and re.match(r"\d{4}-\d{2}-\d{2} ", name):
            text = read(rel)
            if re.search(r"^type: (test|personal)", text, re.M):
                continue
            att = re.search(r"^attendees: \[(.*)\]$", text, re.M)
            people = set(m.group(1) for m in LINK_RE.finditer(att.group(1))) if att else set()
            summ = re.search(r"^## Summary\n+((?:(?!## ).+\n?)+)", text, re.M)
            summary = " ".join(summ.group(1).split()) if summ else ""
            decs = [l[2:].strip() for l in section_lines(text, r"Decisions") if l.startswith("- ")]
            out.append({"name": name, "date": name[:10], "title": name[11:], "url": obsidian_url(name),
                        "transcriptUrl": transcript_url(name), "people": sorted(people),
                        "summary": links_to_parts(summary), "decisions": [links_to_parts(d) for d in decs[:5]]})
    return sorted(out, key=lambda m: m["date"], reverse=True)


MEETINGS = meeting_notes()


def owner_names():
    """The owner as the notes name them: SECOND_BRAIN_OWNER, plus whoever is on most meetings (it's their notes)."""
    names = {config.OWNER} if config.OWNER else set()
    counts = {}
    for m in MEETINGS:
        for p in m["people"]:
            counts[p] = counts.get(p, 0) + 1
    if counts and len(MEETINGS) >= 3:
        top, n = max(counts.items(), key=lambda x: x[1])
        if n >= 0.6 * len(MEETINGS):
            names.add(top)
    return names


OWNER_NAMES = owner_names()


def person(name, extra=None):
    info = person_info(name)
    p = {"name": name, "first": name.split()[0], "role": info.get("role", ""), "base": info.get("based", ""),
         "owns": info.get("owns", []), "url": obsidian_url(name),
         "meetings": [m for m in MEETINGS if name in m["people"] or name.split()[0] in m["title"]][:3]}
    p.update(extra or {})
    return p


def vault_team():
    """Names in the '<Name>'s team' (or 'My team' / 'Direct reports') table of Context/Org and reporting line.md."""
    text = read("Context/Org and reporting line.md")
    block = re.search(r"^## (?:[^\n]*'s team|My team|Direct reports)[^\n]*\n\|.*?\n\|.*?\n((?:\|.*\n?)+)", text, re.M | re.I)
    rows = []
    for row in (block.group(1).splitlines() if block else []):
        cells = [c.strip() for c in row.strip("|").split("|")] + ["", "", ""]
        m = LINK_RE.search(cells[0])
        if m:
            rows.append((m.group(1).strip(), cells[2], cells[3]))
    return rows


def team_names():
    """My team: the names chosen in Settings, else the team table in the notes."""
    chosen = config.settings().get("team")
    if isinstance(chosen, list):
        return [n for n in (" ".join(str(x).split()) for x in chosen) if n]
    return [r[0] for r in vault_team()]


def team():
    extra = {r[0]: {"product": r[1], "focus": r[2]} for r in vault_team()}
    return [person(n, {"group": "team", **extra.get(n, {"product": "", "focus": ""})}) for n in team_names()]


def org_groups():
    """Manager (the first person after "→" in the reporting chain) and named peers from the Org note."""
    text = read("Context/Org and reporting line.md")
    chain = re.search(r"→ \[\[([^\]|]+)", text)
    peers = [m.group(1) for l in section_lines(text, r"Peers") for m in LINK_RE.finditer(l.split(":")[0])]
    return (chain.group(1) if chain else None), set(peers)


def top3():
    out = []
    for l in section_lines(read("Home.md"), r".*[Tt]op 3"):
        if re.match(r"^\d+\.", l):
            aid = ID_RE.search(l)
            body = ID_RE.sub("", re.sub(r"^\d+\.\s*", "", l)).replace("**", "").replace("⚠️", "").strip()
            out.append({"key": aid.group(1) if aid else None, "parts": links_to_parts(body)})
    return out


def table_rows(lines):
    rows = [[c.strip() for c in l.strip().strip("|").split("|")] for l in lines if l.strip().startswith("|")]
    return [r for r in rows[2:]] if len(rows) > 2 else []


def programs():
    rag_of = {"🟢": "green", "🟡": "amber", "🔴": "red", "✅": "done", "⚪": "idea"}
    rows = []
    for c in table_rows(section_lines(read("Home.md"), r"📊 Programs")):
        if len(c) < 3:
            continue
        lm = LINK_RE.search(c[0])
        rows.append({"name": unlink(c[0]).replace("Play - ", ""), "url": obsidian_url(lm.group(1)) if lm else None,
                     "rag": rag_of.get(c[1][:1], "idea"),
                     "status": unlink(c[1].lstrip("🟢🟡🔴✅⚪ ")).replace("**", ""), "next": unlink(c[2])})
    return rows


def up_next():
    rows = []
    for c in table_rows(section_lines(read("Home.md"), r"📅 This week")):
        if len(c) >= 2:
            rows.append({"when": c[0].replace("**", ""), "what": unlink(c[1]).replace("**", "")})
    return rows


def questions():
    """Open questions listed on Home ('Decisions and questions to chase')."""
    return [unlink(l[2:]).strip() for l in section_lines(read("Home.md"), r"❓") if l.startswith("- ")]


DQ_RE = re.compile(r"\s*🆔 (dq-[0-9a-f]{6})")


DQ_ANS_RE = re.compile(r"\*\*A:\*\*\s*(.*?)\s*(?:\(answered on the dashboard\))?\s*🆔 (dq-[0-9a-f]{6})")


def answered_questions():
    """Answers given in Housekeeping that the next update hasn't applied yet: question id -> answer.
    They're added to Daily/Decisions inbox.md; the question leaves the queue once a run applies it."""
    out = {}
    for line in read("Daily/Decisions inbox.md").splitlines():
        m = DQ_ANS_RE.search(line)
        if m and line.lstrip().startswith("- ["):
            out[m.group(2)] = m.group(1).strip()
    return out


def decisions():
    """Open questions in Daily/Decisions queue.md (written by decisions.py), oldest first. A question
    you've already answered carries the answer ("answer"), so it no longer counts as needing you."""
    out, answers = [], answered_questions()
    for line in read("Daily/Decisions queue.md").splitlines():
        m = DQ_RE.search(line)
        if not line.startswith("- [ ] Q: ") or not m:
            continue
        segs = DQ_RE.sub("", line[9:]).split(" · ")
        d = {"id": m.group(1), "q": segs[0].strip(), "why": "", "suggest": None, "source": None, "sourceUrl": None, "added": None, "text": False,
             "answer": answers.get(m.group(1))}
        for sg in segs[1:]:
            k, _, v = sg.partition(": ")
            v = v.strip()
            if k == "why":
                d["why"] = v
            elif k == "suggest" and v in ("yes", "no"):
                d["suggest"] = v
            elif k == "source":
                lm = LINK_RE.search(v)
                if lm:
                    d["source"] = lm.group(1)
                    d["sourceUrl"] = obsidian_url(lm.group(1))
            elif k == "added":
                d["added"] = v
            elif k == "answer" and v == "text":
                d["text"] = True
        out.append(d)
    return out


RN_RE = re.compile(r"\s*🆔 (rn-[0-9a-f]{6})")


def run_notes():
    """Your notes for the next update run: open ones, plus ones done in the last 7 days (with what the run did)."""
    out, cutoff = [], (dt.date.today() - dt.timedelta(days=7)).isoformat()
    for line in read("Daily/Notes for the next run.md").splitlines():
        m = RN_RE.search(line)
        t = TASK_RE.match(line.strip())
        if not (m and t):
            continue
        body = RN_RE.sub("", t.group(2))
        done = DONE_RE.search(body)
        body = DONE_RE.sub("", body).strip()
        stamp, _, rest = body.partition(" · ")
        text, _, result = rest.partition(" → ")
        if done and done.group(1) < cutoff:
            continue
        out.append({"id": m.group(1), "at": stamp, "text": text.strip(), "result": result.strip(),
                    "done": t.group(1) != " ", "closed": done.group(1) if done else None})
    return out


def inbox():
    out = []
    for line in read("Daily/Decisions inbox.md").splitlines():
        t = TASK_RE.match(line.strip())
        if t:
            body = DONE_RE.sub("", t.group(2))
            dq = DQ_RE.search(body)
            body = DQ_RE.sub("", body)
            q = re.search(r"\*\*Q:\*\* (.*?) · \*\*A:\*\*", body)
            a = re.search(r"\*\*A:\*\* (.*?)(?: \(answered on the dashboard\))?$", body)
            out.append({"applied": t.group(1) != " ", "id": dq.group(1) if dq else None,
                        "q": q.group(1) if q else body, "a": a.group(1).strip() if a else ""})
    return out


def vault_updated():
    latest = 0
    for d in WATCH_DIRS:
        base = os.path.join(VAULT, d)
        if not os.path.isdir(base):
            continue
        for f in os.listdir(base):
            if f.endswith(".md"):
                latest = max(latest, os.path.getmtime(os.path.join(base, f)))
        if d in ("Meetings", "Daily"):
            for root, _, files in os.walk(base):
                for f in files:
                    if f.endswith(".md"):
                        latest = max(latest, os.path.getmtime(os.path.join(root, f)))
    return dt.datetime.fromtimestamp(latest).astimezone().isoformat(timespec="seconds")


def done_recent(acts):
    """Latest 10 closed actions, plus any closed action that a Home top-3 line still points at
    (otherwise the Today card can't find it, and shows it un-ticked with no checkbox)."""
    done = sorted([a for a in acts if a["done"]], key=lambda a: a["closed"] or "", reverse=True)
    top_keys = {t["key"] for t in top3() if t["key"]}
    return done[:10] + [a for a in done[10:] if a["key"] in top_keys]


LOG_RE = re.compile(r"^- (\d{4}-\d{2}-\d{2})[^:]{0,12}: (.+)$")
GROUPS_FILE = next((p for p in (os.path.join(config.HOME, "groups.json"), os.path.join(config.HOME, "dashboard", "groups.json"))
                    if os.path.exists(p)), os.path.join(config.HOME, "groups.json"))


def bullets(text, heading_rx):
    return [links_to_parts(l[2:].strip()) for l in section_lines(text, heading_rx) if l.startswith("- ")]


def small_meeting_with(a, name, by_name):
    """True when the action came out of a small meeting (you + at most 2 others) that this person was in."""
    m = by_name.get(a.get("sourceNote") or "")
    return bool(m and name in m["people"] and len([p for p in m["people"] if p not in OWNER_NAMES]) <= 2)


def newest_first(keys, acts):
    by = {a["key"]: a for a in acts}
    return sorted(keys, key=lambda k: (by[k].get("sourceNote") or "")[:10], reverse=True)


def people_tab(acts):
    """One prep card per People note: recent log (incl. second-hand), meetings, what you owe, what they owe."""
    by_name = {m["name"]: m for m in MEETINGS}
    mine = [a for a in acts if a["section"] == "Mine" and not a["done"]]
    waiting = [a for a in acts if a["section"] in ("Waiting on", "Team / unowned") and not a["done"]]
    out = []
    for name, rel in NOTES.items():
        if not rel.startswith("People/"):
            continue
        text = read(rel)
        if not re.search(r"^type: person", text, re.M):
            continue
        info = person_info(name)
        log = []
        for l in section_lines(text, r"Log"):
            m = LOG_RE.match(l.strip())
            if m and "note created" not in m.group(2):
                log.append({"date": m.group(1), "parts": links_to_parts(m.group(2))})
        log.sort(key=lambda e: e["date"], reverse=True)
        mtgs = [m for m in MEETINGS if name in m["people"] or (m["title"].split(" ")[0] == name.split()[0] and "1-1" in m["title"])]
        dates = [e["date"] for e in log[:1]] + [m["date"] for m in mtgs[:1]]
        out.append({
            "name": name, "first": name.split()[0], "role": info.get("role", "").replace("**", ""), "org": info.get("org", ""),
            "base": info.get("based", ""), "owns": info.get("owns", []), "url": obsidian_url(name),
            "last": max(dates) if dates else None,
            "log": log[:10],
            "toRaise": bullets(text, r"(?:Chase at next|Open items)"),
            "tension": bullets(text, r"Points of tension"),
            "relationship": bullets(text, r"Working relationship"),
            "meetings": [{k: m[k] for k in ("name", "date", "title", "url", "transcriptUrl", "summary")} for m in mtgs[:5]],
            "forMe": [a["key"] for a in mine if name in a["links"] or small_meeting_with(a, name, by_name)],
            "theyOwe": newest_first([a["key"] for a in waiting if a["owner"] == name or (not a["owner"] and name in a["links"])
                        or (a["owner"] and name in a["links"][:1])], acts),
        })
    out.sort(key=lambda p: p["last"] or "", reverse=True)
    return out


def groups_tab(acts):
    try:
        cfg = json.load(open(GROUPS_FILE))
    except (OSError, ValueError):
        cfg = []
    mine = [a for a in acts if a["section"] == "Mine" and not a["done"]]
    waiting = [a for a in acts if a["section"] in ("Waiting on", "Team / unowned") and not a["done"]]
    out = []
    for g in cfg:
        rx = re.compile(g["match"], re.I)
        # match the series name (before " - "); "anywhere": true also matches the topic list after it
        mtgs = [m for m in MEETINGS if rx.search(m["title"] if g.get("anywhere") else m["title"].split(" - ")[0])]
        names = {m["name"] for m in mtgs}
        people = {}
        for m in mtgs[:5]:
            for p in m["people"]:
                if p not in OWNER_NAMES:
                    people[p] = people.get(p, 0) + 1
        out.append({
            "name": g["name"], "about": g.get("about", ""), "last": mtgs[0]["date"] if mtgs else None,
            "count": len(mtgs),
            "regulars": [p for p, n in sorted(people.items(), key=lambda x: -x[1]) if n >= 2][:12],
            "meetings": [{k: m[k] for k in ("name", "date", "title", "url", "transcriptUrl", "summary", "decisions")} for m in mtgs[:5]],
            "forMe": [a["key"] for a in mine if a.get("sourceNote") in names],
            "theyOwe": newest_first([a["key"] for a in waiting if a.get("sourceNote") in names], acts),
        })
    return out


# ---------------------------------------------------------------- Meetings tab, Inbox, your order
FM_RE = re.compile(r"^---\n(.*?)\n---\n", re.S)


def frontmatter(text):
    m = FM_RE.match(text)
    out = {}
    for line in (m.group(1).splitlines() if m else []):
        k, sep, v = line.partition(":")
        if sep and not line.startswith((" ", "-")):
            out[k.strip()] = v.strip().strip('"')
    return out


def transcript_header(rel):
    """Title, time, length, people and Warble's own summary bullets from a transcript (cached by mtime)."""
    p = os.path.join(VAULT, rel)
    try:
        mtime = os.path.getmtime(p)
    except OSError:
        return None
    hit = config.CACHE.get(("th", p))
    if hit and hit[0] == mtime:
        return hit[1]
    try:
        with open(p) as f:
            text = f.read(16000)
    except OSError:
        return None
    fm = frontmatter(text)
    base = os.path.basename(rel)[:-3]
    tm = re.match(r"(\d{4}-\d{2}-\d{2}) (\d{2})(\d{2})\b", base)
    people = [unlink(x.strip().strip('"')) for x in re.findall(r'"?\[\[[^\]]+\]\]"?', fm.get("people", ""))]
    if not people:
        people = [x.strip().strip('"') for x in fm.get("speakers", "").strip("[]").split(",") if x.strip()]
    summary, on = [], False
    for line in text.splitlines():
        if line.startswith("> [!summary]"):
            on = True
            continue
        if on:
            if line.startswith("> - "):
                summary.append(line[4:].strip())
            elif not line.startswith(">"):
                break
    folder = os.path.relpath(os.path.dirname(p), config.CALLS)
    info = {
        "title": fm.get("title") or (base[16:] if tm else base),
        "date": tm.group(1) if tm else (fm.get("date", "")[:10] or None),
        "time": f"{tm.group(2)}:{tm.group(3)}" if tm else None,
        "minutes": int(fm["duration_minutes"]) if fm.get("duration_minutes", "").isdigit() else None,
        "people": [x for x in people if x and x not in ("Me", "Others") and not x.startswith("Speaker ")],
        "summary": [links_to_parts(b) for b in summary[:8]],
        "folder": "" if folder == "." else folder,
    }
    config.CACHE[("th", p)] = (mtime, info)
    return info


def meetings_tab(acts):
    """Every call, newest first: meeting notes (with their transcript) and calls not written up yet."""
    linked, out = {}, []
    for m in MEETINGS:
        rel = NOTES.get(m["name"])
        t = re.search(r'^transcript:\s*"?\[\[([^\]|#]+)', read(rel), re.M) if rel else None
        trel = TRANSCRIPTS.get(t.group(1).strip()) if t else None
        if trel:
            linked[trel] = m["name"]
        text = read(rel) if rel else ""
        th = transcript_header(trel) if trel else None
        out.append({
            "id": "m:" + m["name"], "kind": "note", "title": m["title"], "date": m["date"],
            "time": th["time"] if th else None, "minutes": th["minutes"] if th else None,
            "people": [p for p in m["people"] if p not in OWNER_NAMES],
            "summary": [m["summary"]] if m["summary"] else [],
            "points": bullets(text, r"Key points"),
            "decisions": m["decisions"],
            "actions": [a["key"] for a in acts if a.get("sourceNote") == m["name"]],
            "url": m["url"], "transcriptUrl": m["transcriptUrl"],
            "transcript": os.path.join(VAULT, trel) if trel else None,
            "folder": os.path.dirname(rel) if rel else "",
        })
    for name, rel in TRANSCRIPTS.items():
        if rel in linked:
            continue
        th = transcript_header(rel)
        if not th or not th["date"]:
            continue
        out.append({
            "id": "t:" + name, "kind": "call", "title": th["title"], "date": th["date"], "time": th["time"],
            "minutes": th["minutes"], "people": [p for p in th["people"] if p not in OWNER_NAMES],
            "summary": th["summary"], "points": [], "decisions": [], "actions": [],
            "url": None, "transcriptUrl": file_url(rel), "transcript": os.path.join(VAULT, rel),
            "folder": th["folder"],
        })
    out.sort(key=lambda x: (x["date"] or "", x["time"] or ""), reverse=True)
    return out[:150]


def inbox_files():
    """What's waiting in Sources/Inbox (the next update reads it), plus links still to read in Links.md."""
    files = []
    try:
        names = os.listdir(config.INBOX)
    except OSError:
        names = []
    for f in names:
        p = os.path.join(config.INBOX, f)
        if f.startswith(".") or f == "Links.md" or f.endswith(".download"):
            continue
        try:
            st = os.stat(p)
        except OSError:
            continue
        files.append({"name": f, "added": dt.datetime.fromtimestamp(st.st_mtime).astimezone().isoformat(timespec="seconds"),
                      "folder": os.path.isdir(p)})
    files.sort(key=lambda x: x["added"], reverse=True)
    links = 0
    on = False
    for line in read(os.path.join("Sources", "Inbox", "Links.md")).splitlines():
        if line.startswith("## "):
            on = "to read" in line.lower()
        elif on and re.search(r"https?://", line) and "⚠️" not in line and not line.lstrip().startswith("- [x]"):
            links += 1
    return {"files": files[:30], "count": len(files), "links": links, "path": config.INBOX,
            "exists": os.path.isdir(config.INBOX)}


# ---------------------------------------------------------------- Market (briefings in the vault's Market/ folder)
# Daily briefings (Warble's own morning sweep, or a copy of a bulletin), conference briefings and position papers.
# Each note: frontmatter type: market, kind (daily, conference, position), title, date, source, optional link (https),
# original ([[file.pdf]]) and alert (one line about something to know or act on: the Today banner and the Market badge).
MARKET_DIR = "Market"
MK_SKIP = {"AGENTS.md", "README.md", "CLAUDE.md"}
MK_ITEM_RE = re.compile(r"^###\s+(\d+)[.)]\s+(.+)$")
MK_LINK_RE = re.compile(r"\[([^\]]+)\]\((https://[^)\s]+)\)")
MK_MEANS_RE = re.compile(r"^\*\*What (?:it|this) means(?: for you)?:?\*\*:?\s*(.*)$", re.I)
MK_ALERT_DAYS = 14          # an older alert no longer raises the banner or the badge
MK_NOTES_MAX = 40           # the newest notes the page gets
MK_BODY_MAX = 40000
MK_DIR = os.path.join(config.HOME, "market")
MK_SEEN = os.path.join(MK_DIR, "seen.json")
MK_STATE = os.path.join(MK_DIR, "state.json")


def market_kind(who):
    """competitor, market or ibm, from who a story is about ("Salesforce", "Governance research", "IBM")."""
    w = (who or "").lower()
    if re.search(r"\bibm\b|watsonx", w):
        return "ibm"
    if re.search(r"research|survey|analyst|regulat|market|report|study|policy|\blaw\b|standard", w):
        return "market"
    return "competitor"


def market_items(body):
    """The numbered stories of a daily briefing: ### 1. Title, a "3 Dec · Salesforce" line, the story,
    **What it means for you:** and a line of source links."""
    items, cur = [], None
    for line in body.splitlines():
        m = MK_ITEM_RE.match(line)
        if m:
            cur = {"title": m.group(2).strip(), "meta": "", "text": [], "means": [], "links": []}
            items.append(cur)
            continue
        if line.startswith(("# ", "## ", "### ")):   # any other heading ends the story
            cur = None
        if cur is None:
            continue
        t = line.strip()
        if not t:
            continue
        mm = MK_MEANS_RE.match(t)
        if mm:
            cur["means"].append(mm.group(1).strip())
            continue
        links = MK_LINK_RE.findall(t)
        if links and not MK_LINK_RE.sub("", t).strip(" ·|-–—,"):
            cur["links"] += [{"label": a, "url": u} for a, u in links]
            continue
        if not cur["meta"] and not cur["text"] and not cur["means"] and len(t) <= 80 and " · " in t:
            cur["meta"] = t
            continue
        (cur["means"] if cur["means"] else cur["text"]).append(t)
    out = []
    for it in items:
        when, _, who = it["meta"].partition(" · ")
        out.append({"title": it["title"], "when": when.strip(), "who": who.strip(), "kind": market_kind(who),
                    "text": " ".join(it["text"]), "means": " ".join(it["means"]), "links": it["links"][:4]})
    return out


def market_bullets(body, heading_rx):
    """The bullets under the first '## ' heading that matches."""
    out, on = [], False
    for line in body.splitlines():
        if line.startswith("## "):
            if out:
                break
            on = bool(re.search(heading_rx, line[3:], re.I))
            continue
        m = re.match(r"^\s*[-*]\s+(.+)$", line) if on else None
        if m:
            out.append(m.group(1).strip())
    return out


def market_file(name):
    """A file in the Market folder by name (e.g. an original PDF), as a path inside the vault."""
    base = os.path.join(VAULT, MARKET_DIR)
    for root, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        if name in files:
            return os.path.relpath(os.path.join(root, name), VAULT)
    return None


def market_note(rel, text, mtime):
    fm = frontmatter(text)
    if fm.get("type") and fm["type"].lower() != "market":
        return None
    body = FM_RE.sub("", text, count=1).replace("\r", "")
    name = os.path.splitext(os.path.basename(rel))[0]
    h1 = re.search(r"^# (.+)$", body, re.M)
    if h1:
        body = body[:h1.start()] + body[h1.end():]
    date = fm.get("date", "")
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
        m = re.match(r"\d{4}-\d{2}-\d{2}", name)
        date = m.group(0) if m else dt.date.fromtimestamp(mtime).isoformat()
    kind = (fm.get("kind") or "").lower()
    if kind not in ("daily", "conference", "position"):
        kind = "daily" if re.search(r"daily|sweep", rel, re.I) else "other"
    link = fm.get("link", "")
    original = None
    m = re.search(r"\[\[([^\]|#]+)", fm.get("original", ""))
    if m:
        orel = market_file(m.group(1).strip())
        if orel:
            original = {"name": m.group(1).strip(), "url": "file://" + urllib.parse.quote(os.path.join(VAULT, orel))}
    alert = " ".join(fm.get("alert", "").split())
    body = re.sub(r"(?m)^\\\*", "*", body).strip()
    note = {
        "id": rel, "title": " ".join((fm.get("title") or (h1.group(1) if h1 else name)).split()), "date": date, "kind": kind,
        "source": fm.get("source", ""), "link": link if link.startswith("https://") else "",
        "original": original, "url": file_url(rel), "mtime": int(mtime),
        "alert": alert, "alertId": (rel + "#" + hashlib.sha1(alert.encode()).hexdigest()[:8]) if alert else None,
        "takeaways": market_bullets(body, r"takeaway"),
        "items": market_items(body) if kind == "daily" else [],
        "summary": "",
        "body": body[:MK_BODY_MAX],
    }
    if kind != "daily":   # first plain paragraph, for the card
        for para in re.split(r"\n\s*\n", body):
            para = para.strip()
            if para and not para.startswith(("#", "-", "*", "|", ">")) and len(para) > 60 and " · " not in para.split("\n")[0]:
                note["summary"] = " ".join(para.split())[:400]
                break
    return note


def market_seen():
    try:
        with open(MK_SEEN) as f:
            data = json.load(f)
        return set(x for x in data.get("seen", []) if isinstance(x, str))
    except (OSError, ValueError, AttributeError):
        return set()


def market_state():
    """The morning sweep: running now, last finished, last error (from market.py's state file)."""
    try:
        with open(MK_STATE) as f:
            st = json.load(f)
    except (OSError, ValueError):
        st = {}
    st = st if isinstance(st, dict) else {}
    running = bool(st.get("running")) and time.time() - float(st.get("started") or 0) < 1500   # older: it crashed (the server stops one after ~21 min)
    return {"running": running, "started": st.get("started"), "how": st.get("how"), "finished": st.get("finished"),
            "error": st.get("error") if not running else None, "note": st.get("note") if not running else None,
            "last": st.get("last")}


def market():
    base = os.path.join(VAULT, MARKET_DIR)
    notes = []
    for root, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d != "Originals"]
        for f in files:
            if not f.endswith(".md") or f in MK_SKIP:
                continue
            p = os.path.join(root, f)
            try:
                with open(p, encoding="utf-8", errors="replace") as fh:
                    text = fh.read(200000)
                mtime = os.path.getmtime(p)
            except OSError:
                continue
            n = market_note(os.path.relpath(p, VAULT), text, mtime)
            if n:
                notes.append(n)
    notes.sort(key=lambda n: (n["date"], n["mtime"]), reverse=True)
    notes = notes[:MK_NOTES_MAX]
    seen, cutoff = market_seen(), (dt.date.today() - dt.timedelta(days=MK_ALERT_DAYS)).isoformat()
    for n in notes:
        n["alertNew"] = bool(n["alertId"]) and n["alertId"] not in seen and n["date"] >= cutoff
    return {"notes": notes, "state": market_state(), "exists": os.path.isdir(base)}


def saved_order():
    try:
        with open(os.path.join(config.HOME, "order.json")) as f:
            keys = json.load(f).get("mine", [])
        return [k for k in keys if isinstance(k, str)][:500]
    except (OSError, ValueError, AttributeError):
        return []


def snapshot():
    acts = actions()
    tm = team()
    names = {p["name"] for p in tm}
    mine = [a for a in acts if a["section"] == "Mine" and not a["done"]]
    waiting = [a for a in acts if a["section"] == "Waiting on" and not a["done"]]
    for p in tm:
        p["actions"] = [a for a in waiting if a["owner"] == p["name"]]
        p["owed"] = [a["key"] for a in mine if p["name"] in a["links"]]
    manager, peer_names = org_groups()
    peers = []
    owners = list(dict.fromkeys(a["owner"] for a in waiting if a["owner"] and a["owner"] not in names))
    for owner in ([manager] if manager and manager not in owners else []) + owners:
        group = "manager" if owner == manager else "peers" if owner in peer_names else "others"
        p = person(owner, {"group": group})
        p["actions"] = [a for a in waiting if a["owner"] == owner]
        p["owed"] = [a["key"] for a in mine if owner in a["links"]]
        peers.append(p)
    order = {"manager": 0, "peers": 1, "others": 2}
    peers.sort(key=lambda p: order[p["group"]])
    return {
        "generated": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        "vaultUpdated": vault_updated(),
        "top3": top3(),
        "mine": mine,
        "people": tm + peers,
        # owner-less Waiting-on lines (e.g. an alias instead of [[Name]]:) must not vanish
        "unowned": [a for a in acts if not a["done"] and (a["section"] == "Team / unowned" or (a["section"] == "Waiting on" and not a["owner"]))],
        "doneRecent": done_recent(acts),
        "questions": questions(),
        "decisions": decisions(),
        "inbox": [i for i in inbox() if not i["applied"]],
        "runNotes": run_notes(),
        "meetings": [{k: m[k] for k in ("date", "title", "url", "transcriptUrl", "people")} for m in MEETINGS[:6]],
        "peopleTab": people_tab(acts),
        "groupsTab": groups_tab(acts),
        "links": {"home": obsidian_url("Home"), "actions": obsidian_url("Actions")},
        "meetingsTab": meetings_tab(acts),
        "inboxFiles": inbox_files(),
        "market": market(),
        "order": saved_order(),
        "team": [p["name"] for p in tm],
        "settings": config.settings(),
        "owner": {"name": config.OWNER, "call": str(config.settings().get("callName") or "").strip() or config.CALLNAME,
                  "names": sorted(OWNER_NAMES)},
        "vault": {"path": VAULT, "name": VAULT_NAME, "exists": os.path.isdir(VAULT)},
    }


if __name__ == "__main__":
    data = json.dumps(snapshot(), ensure_ascii=False, indent=1)
    if len(sys.argv) > 1:
        open(sys.argv[1], "w").write(data)
    else:
        print(data)
