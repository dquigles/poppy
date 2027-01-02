#!/usr/bin/env python3
"""Scripted tests for sessions and the sidebar (M24), run against Poppy Dev.
Acts on the most recent pill; scripts/test-pills.py covers several pills (M25).

Drives Poppy Dev through its debug hook (DESIGN §12.2): writes debug-cmd-<id>.json into
~/.config/poppy-dev/run/ and reads back debug-state-<id>.json. Agent reports are faked by
writing a status word into a session's status file, exactly as the agents' hooks do.
Fake agents are `cat` in throwaway folders, so no real agent is started.

Usage: ./scripts/dev.sh && ./scripts/test-sessions.py
Poppy Dev briefly takes the keyboard while a test needs its panel focused.
"""
import json, os, signal, subprocess, sys, tempfile, time, uuid

RUN = os.path.expanduser("~/.config/poppy-dev/run")
CONFIG = os.path.expanduser("~/.config/poppy-dev/config.json")
LOG = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "poppy-dev.log")
TMP = tempfile.mkdtemp(prefix="poppy-tests-")
A = os.path.join(TMP, "proj-a")
B = os.path.join(TMP, "proj-b")
for d in (A, B):
    os.makedirs(d)
# Poppy normalizes paths without resolving symlinks (/private/var stays /var, DESIGN §9.8).
A, B = os.path.normpath(A), os.path.normpath(B)

passed, failed = [], []


def cmd(op, **kw):
    """Runs one op in Poppy Dev and returns its state afterwards."""
    cid = uuid.uuid4().hex
    tmp = os.path.join(RUN, f".tmp-{cid}")
    with open(tmp, "w") as f:
        json.dump({"id": cid, "op": op, **kw}, f)
    os.rename(tmp, os.path.join(RUN, f"debug-cmd-{cid}.json"))
    answer = os.path.join(RUN, f"debug-state-{cid}.json")
    deadline = time.time() + 5
    while not os.path.exists(answer):
        if time.time() > deadline:
            sys.exit(f"Poppy Dev didn't answer '{op}' (is it running? ./scripts/dev.sh)")
        time.sleep(0.05)
    with open(answer) as f:
        state = json.load(f)
    os.remove(answer)
    if "error" in state:
        raise AssertionError(f"{op}: {state['error']}")
    return state


def state():
    return cmd("state")


def settle(extra=0.35):
    """Waits for animations (and the fades after them) to end."""
    deadline = time.time() + 5
    while state()["animating"]:
        if time.time() > deadline:
            raise AssertionError("still animating after 5 s")
        time.sleep(0.05)
    time.sleep(extra)
    return state()


def wait_for(predicate, what, timeout=3):
    deadline = time.time() + timeout
    while True:
        s = state()
        if predicate(s):
            return s
        if time.time() > deadline:
            raise AssertionError(f"timed out waiting for {what}; state: {summary(s)}")
        time.sleep(0.05)


def summary(s):
    rows = ", ".join(f"{i}:{x['name']}={x['status']}" + ("*" if i == s["selected"] else "")
                     for i, x in enumerate(s["sessions"]))
    return (f"{s['state']} key={s['key']} pill={s['pill']['status']} badge={s['pill']['badge']} "
            f"sidebar={s['sidebarWidth']} [{rows}]")


def report(session, word):
    """What an agent's hook does: one word into its status file (only if it exists)."""
    path = session["statusFile"]
    assert path and os.path.exists(path), f"{session['name']} has no status file"
    with open(path, "w") as f:
        f.write(word)


def by_id(s, sid):
    return next((x for x in s["sessions"] if x["id"] == sid), None)


def index_of(s, sid):
    return next(i for i, x in enumerate(s["sessions"]) if x["id"] == sid)


def statuses(s):
    return [x["status"] for x in s["sessions"]]


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def log_size():
    return os.path.getsize(LOG) if os.path.exists(LOG) else 0


def log_since(offset):
    with open(LOG, errors="replace") as f:
        f.seek(offset)
        return f.read()


def check(name, condition, detail=""):
    if not condition:
        raise AssertionError(f"{name} {detail}".strip())


def test(fn):
    name = fn.__doc__ or fn.__name__
    try:
        fn()
        passed.append(name)
        print(f"  ok    {name}")
    except AssertionError as e:
        failed.append((name, str(e)))
        print(f"  FAIL  {name}\n        {e}")
    return fn


def reset_statuses():
    for x in state()["sessions"]:
        if x["statusFile"] and os.path.exists(x["statusFile"]):
            report(x, "idle")
    wait_for(lambda s: all(st == "idle" for st in statuses(s)), "every session idle")


def close_extra_sessions():
    """Back to the first session only, answering any confirmation."""
    reset_statuses()
    while len(state()["sessions"]) > 1:
        s = state()
        if s["confirm"]:
            cmd("confirm", value=True)
        cmd("close", index=len(s["sessions"]) - 1)
        time.sleep(0.05)


# --- setup -------------------------------------------------------------------------------

with open(CONFIG) as f:
    original = json.load(f)
s = settle()
if s["state"] == "expanded":
    cmd("collapse")
    s = settle()
close_extra_sessions()
first_id = state()["sessions"][0]["id"]
# An empty transcripts folder, so the user's own chats don't show (DESIGN §7.22).
CHATS = os.path.join(TMP, "projects")
os.makedirs(CHATS)
cmd("chats", directory=CHATS)
wait_for(lambda s: s["sidebarWidth"] == 0, "no chats listed")
for key in ("autoOpenOnInput", "autoOpenOnDone", "autoOpenFocus"):
    cmd("autoOpen", key=key, value=False)
print(f"Poppy Dev: {summary(state())}\nfolders: {TMP}\n")

ids = {}


# --- tests -------------------------------------------------------------------------------

@test
def single_session_unchanged():
    """one session: no sidebar, no badge, label and header as before"""
    s = state()
    check("sidebar hidden", s["sidebarWidth"] == 0, summary(s))
    check("no badge", s["pill"]["badge"] == 0)
    check("label has no session name", " — " not in s["pill"]["label"], s["pill"]["label"])
    check("header is the folder name", s["header"] == s["sessions"][0]["name"], s["header"])


@test
def new_sessions_and_names():
    """three new sessions: two in one folder are 'proj-a' and 'proj-a 2'"""
    cmd("new", command="cat", directory=A)
    cmd("new", command="cat", directory=A)
    s = cmd("new", command="cat", directory=B)
    names = [x["name"] for x in s["sessions"][1:]]
    check("names", names == ["proj-a", "proj-a 2", "proj-b"], str(names))
    ids.update(a1=s["sessions"][1]["id"], a2=s["sessions"][2]["id"], b=s["sessions"][3]["id"])
    check("newest selected", s["selected"] == 3, summary(s))
    check("sidebar shown", s["sidebarWidth"] == 168, summary(s))
    check("header is the selected name", s["header"] == "proj-b", s["header"])
    shown = [x["shown"] for x in s["sessions"]]
    check("only the selected terminal is in the panel", shown == [False, False, False, True], str(shown))
    settle()
    if state()["state"] == "expanded":
        cmd("collapse")
        settle()


@test
def status_files_unique():
    """every session has its own status file (the M24 collision fix)"""
    s = state()
    files = [x["statusFile"] for x in s["sessions"]]
    check("all set", all(files), str(files))
    check("all different", len(set(files)) == len(files), str(files))
    pids = [x["pid"] for x in s["sessions"]]
    check("agents running", all(p > 0 and alive(p) for p in pids), str(pids))


@test
def status_never_crosses():
    """a report changes only its own session; the pill takes the most urgent"""
    s = state()
    report(by_id(s, ids["a1"]), "working")
    s = wait_for(lambda s: by_id(s, ids["a1"])["status"] == "working", "a1 working")
    check("only a1 working", sorted(statuses(s)) == ["idle", "idle", "idle", "working"], summary(s))
    check("pill working", s["pill"]["status"] == "working")
    check("no badge for working", s["pill"]["badge"] == 0)
    report(by_id(s, ids["a2"]), "waiting")
    s = wait_for(lambda s: by_id(s, ids["a2"])["status"] == "waiting", "a2 waiting")
    check("a1 still working", by_id(s, ids["a1"])["status"] == "working", summary(s))
    check("pill orange (waiting beats working)", s["pill"]["status"] == "waiting", summary(s))
    check("badge 1", s["pill"]["badge"] == 1, summary(s))
    check("label counts it", "1 session needs you" in s["pill"]["label"], s["pill"]["label"])
    report(by_id(s, ids["b"]), "done")
    s = wait_for(lambda s: by_id(s, ids["b"])["status"] == "done", "b done")
    check("badge 2 (waiting + unseen done)", s["pill"]["badge"] == 2, summary(s))
    reset_statuses()
    s = state()
    check("pill idle again", s["pill"]["status"] == "idle" and s["pill"]["badge"] == 0, summary(s))


@test
def busy_no_switch():
    """auto-open while typing in another session: no switch, only color and badge"""
    cmd("autoOpen", key="autoOpenOnInput", value=True)
    cmd("autoOpen", key="autoOpenFocus", value=True)
    cmd("expand")
    settle()
    if not state()["key"]:
        cmd("focus")
    s = cmd("click", index=index_of(state(), ids["b"]))
    s = wait_for(lambda s: s["state"] == "expanded" and s["key"], "panel expanded and key")
    before = s["selected"]
    offset = log_size()
    report(by_id(s, ids["a1"]), "waiting")
    s = wait_for(lambda s: by_id(s, ids["a1"])["status"] == "waiting", "a1 waiting")
    time.sleep(0.3)
    s = state()
    check("selection unchanged", s["selected"] == before, summary(s))
    check("still expanded and key", s["state"] == "expanded" and s["key"], summary(s))
    check("pill orange, badge 1", s["pill"]["status"] == "waiting" and s["pill"]["badge"] == 1, summary(s))
    check("logged as busy", "auto-open: skipped (busy in another session)" in log_since(offset))
    reset_statuses()


@test
def expanded_not_key_selects():
    """auto-open with the panel open but not key: selects that session"""
    cmd("autoOpen", key="autoOpenFocus", value=False)  # stays unfocused
    cmd("blur")
    s = wait_for(lambda s: not s["key"], "panel not key")
    report(by_id(s, ids["a2"]), "waiting")
    s = wait_for(lambda s: s["selected"] == index_of(s, ids["a2"]), "a2 selected")
    check("still not key (focus off)", not s["key"], summary(s))
    check("header follows", s["header"] == "proj-a 2", s["header"])
    reset_statuses()


@test
def collapsed_auto_open_selects_then_collapses():
    """collapsed: a background session's prompt expands the pill on it; answering collapses"""
    cmd("focus")
    cmd("collapse")
    settle()
    s = state()
    target = ids["a1"]
    check("a1 not selected", s["selected"] != index_of(s, target), summary(s))
    report(by_id(s, target), "waiting")
    s = wait_for(lambda s: s["state"] == "expanded", "expanded")
    s = settle()
    check("a1 selected", s["selected"] == index_of(s, target), summary(s))
    check("auto-opened for waiting", s["autoOpenedFor"] == "waiting", summary(s))
    report(by_id(s, target), "working")
    s = wait_for(lambda s: s["state"] == "collapsed", "collapsed after the answer")
    settle()
    reset_statuses()


@test
def answer_in_other_session_does_not_collapse():
    """the auto-collapse only follows the session that opened it, while it's shown"""
    s = state()
    report(by_id(s, ids["a2"]), "waiting")
    s = wait_for(lambda s: s["state"] == "expanded", "expanded")
    settle()
    report(by_id(state(), ids["b"]), "working")  # another session starts working
    time.sleep(0.6)
    s = state()
    check("still expanded", s["state"] == "expanded", summary(s))
    cmd("focus")
    cmd("collapse")
    settle()
    reset_statuses()


@test
def done_seen_only_when_looked_at():
    """done stays green in the background; selecting it while key clears it"""
    s = state()
    report(by_id(s, ids["b"]), "done")
    s = wait_for(lambda s: by_id(s, ids["b"])["status"] == "done", "b done")
    time.sleep(0.3)
    check("still done while collapsed", by_id(state(), ids["b"])["status"] == "done")
    cmd("expand")
    settle()
    cmd("focus")
    s = wait_for(lambda s: s["key"], "key")
    if s["selected"] == index_of(s, ids["b"]):
        cmd("cmdN", index=0)
    check("b still done (not selected)", by_id(state(), ids["b"])["status"] == "done", summary(state()))
    cmd("cmdN", index=index_of(state(), ids["b"]))  # ⌘n
    s = wait_for(lambda s: by_id(s, ids["b"])["status"] == "idle", "b seen")
    check("selected b", s["selected"] == index_of(s, ids["b"]), summary(s))
    report(by_id(s, ids["b"]), "done")  # done while selected and key: seen at once
    wait_for(lambda s: by_id(s, ids["b"])["status"] == "idle", "b seen at once")


@test
def rename():
    """rename, empty name back to the folder name, numbering kept unique"""
    i = index_of(state(), ids["a2"])
    s = cmd("rename", index=i, name="  api  ")
    check("custom name trimmed", s["sessions"][i]["name"] == "api" and s["sessions"][i]["custom"], summary(s))
    s = cmd("rename", index=i, name="")
    check("default again", s["sessions"][i]["name"] == "proj-a 2" and not s["sessions"][i]["custom"], summary(s))
    a1 = index_of(s, ids["a1"])
    s = cmd("rename", index=a1, name="x")
    s = cmd("rename", index=i, name="")
    check("lowest free number", s["sessions"][i]["name"] == "proj-a", summary(s))
    s = cmd("rename", index=a1, name="")
    check("then the other gets 2", s["sessions"][a1]["name"] == "proj-a 2", summary(s))
    s = cmd("rename", index=a1, name=None)
    check("cancel keeps it", s["sessions"][a1]["name"] == "proj-a 2", summary(s))


@test
def rail():
    """the rail narrows the sidebar; the terminal widens by the same amount"""
    s = state()
    wide = s["terminalWidth"]
    s = cmd("rail")
    check("rail 44", s["sidebarWidth"] == 44 and s["rail"], summary(s))
    check("terminal wider", abs(s["terminalWidth"] - (wide + 168 - 44)) < 0.5, f"{wide} -> {s['terminalWidth']}")
    s = cmd("rail")
    check("names again", s["sidebarWidth"] == 168 and abs(s["terminalWidth"] - wide) < 0.5, summary(s))


@test
def sidebar_drag():
    """dragging the edge: resizes within 120–360, snaps to the rail below 96, opens again"""
    s = state()
    wide = s["terminalWidth"] + s["sidebarWidth"]
    s = cmd("dragSidebar", width=240)
    check("240 wide", s["sidebarWidth"] == 240 and not s["rail"], summary(s))
    check("terminal gives way", abs(s["terminalWidth"] + 240 - wide) < 0.5, f"{s['terminalWidth']}")
    s = cmd("dragSidebar", width=100)
    check("not below 120", s["sidebarWidth"] == 120 and not s["rail"], summary(s))
    s = cmd("dragSidebar", width=60)
    check("snaps to the rail", s["sidebarWidth"] == 44 and s["rail"], summary(s))
    s = cmd("dragSidebar", width=200)
    check("opens again", s["sidebarWidth"] == 200 and not s["rail"], summary(s))
    s = cmd("dragSidebar", width=5000)
    check("at most 360", s["sidebarWidth"] == min(360, wide + 8 - 240), summary(s))
    cmd("dragSidebar", width=168)


@test
def sidebar_scrolls_only_when_needed():
    """no scrolling with a few rows; scrolling once they don't fit"""
    s = state()
    check("4 rows: no scrolling", not s["sidebarScrolls"], summary(s))
    n = len(s["sessions"])
    for _ in range(20):
        cmd("new", command="cat", directory=B)
    s = state()
    check("24 rows: scrolls", s["sidebarScrolls"], summary(s))
    while len(state()["sessions"]) > n:
        cmd("close", index=len(state()["sessions"]) - 1)
    s = state()
    check("back to 4: no scrolling", not s["sidebarScrolls"], summary(s))


@test
def keys_blocked_under_settings():
    """⌘T and ⌘W do nothing while the settings page shows"""
    n = len(state()["sessions"])
    cmd("settings", value=True)
    settle()
    cmd("cmdT")
    s = cmd("cmdW")
    check("count unchanged", len(s["sessions"]) == n, summary(s))
    cmd("settings", value=False)
    s = settle()
    check("settings closed", not s["settings"])


@test
def cmd_t_copies_selected():
    """⌘T: same agent and folder as the selected session, selected"""
    cmd("cmdN", index=index_of(state(), ids["b"]))
    s = cmd("cmdT")
    new = s["sessions"][-1]
    check("same folder", new["directory"] == B, new["directory"])
    check("same agent", new["command"] == "cat", new["command"])
    check("numbered", new["name"] == "proj-b 2", new["name"])
    check("selected", s["selected"] == len(s["sessions"]) - 1, summary(s))
    ids["b2"] = new["id"]


@test
def close_idle_background():
    """closing a background idle session: no question, agent ends, selection kept"""
    s = state()
    selected_id = s["sessions"][s["selected"]]["id"]
    victim = by_id(s, ids["a2"])
    s = cmd("close", index=index_of(s, ids["a2"]))
    check("removed", by_id(s, ids["a2"]) is None, summary(s))
    check("selection kept", s["sessions"][s["selected"]]["id"] == selected_id, summary(s))
    check("status file removed", not os.path.exists(victim["statusFile"]))
    time.sleep(1.2)
    check("agent ended", not alive(victim["pid"]), f"pid {victim['pid']}")


@test
def close_working_asks():
    """closing a working session asks; Cancel keeps it, Close ends it"""
    s = state()
    victim = by_id(s, ids["a1"])
    report(victim, "working")
    wait_for(lambda s: by_id(s, ids["a1"])["status"] == "working", "a1 working")
    s = cmd("close", index=index_of(state(), ids["a1"]))
    check("confirmation shown", s["confirm"], summary(s))
    check("still there", by_id(s, ids["a1"]) is not None)
    check("its terminal greyed (live one out)", not by_id(s, ids["a1"])["shown"], summary(s))
    check("question centered on the terminal", s["confirmAligned"], summary(s))
    check("header and sidebar untouched", s["sidebarWidth"] == 168, summary(s))
    s = cmd("cmdW")
    check("⌘W ignored while asking", s["confirm"] and by_id(s, ids["a1"]) is not None, summary(s))
    s = cmd("confirm", value=False)
    check("cancel keeps it", by_id(s, ids["a1"]) is not None and not s["confirm"], summary(s))
    check("its terminal back", by_id(s, ids["a1"])["shown"], summary(s))
    n = len(s["sessions"])
    cmd("close", index=index_of(state(), ids["a1"]))
    s = cmd("cmdT")
    check("⌘T cancels and adds", not s["confirm"] and len(s["sessions"]) == n + 1
          and by_id(s, ids["a1"]) is not None, summary(s))
    cmd("close", index=len(s["sessions"]) - 1)
    cmd("close", index=index_of(state(), ids["a1"]))
    s = cmd("confirm", value=True)
    check("closed", by_id(s, ids["a1"]) is None, summary(s))
    time.sleep(1.2)
    check("agent ended", not alive(victim["pid"]), f"pid {victim['pid']}")


@test
def close_selected_selects_neighbour():
    """⌘W on the selected session: the next one, or the previous if it was last"""
    s = state()
    last = len(s["sessions"]) - 1
    cmd("cmdN", index=last)
    s = cmd("cmdW")
    check("previous selected", s["selected"] == len(s["sessions"]) - 1, summary(s))
    check("its terminal shown", s["sessions"][s["selected"]]["shown"], summary(s))


@test
def web_sessions():
    """web sessions (§9.18): named after the site, keep their URL, no status file"""
    s = cmd("new", command="poppy-web https://example.com/", directory=A)
    web = s["sessions"][-1]
    check("named after the site", web["name"] == "example.com", web["name"])
    check("header is the site name", s["header"] == "example.com", s["header"])
    check("command keeps the URL", web["command"] == "poppy-web https://example.com/", web["command"])
    check("no status file", web["statusFile"] == "", web["statusFile"])
    check("shown", web["shown"], summary(s))
    s = cmd("new", command="poppy-web", directory=A)
    blank = s["sessions"][-1]
    check("an empty one is 'Web'", blank["name"] == "Web" and blank["command"] == "poppy-web", str(blank))
    cmd("close", index=index_of(s, blank["id"]))
    s = cmd("close", index=index_of(state(), web["id"]))
    check("closed", by_id(s, web["id"]) is None, summary(s))


@test
def exited_agent_keeps_row():
    """an agent that exits on its own keeps its row"""
    s = cmd("new", command="exit 3", directory=A)
    sid = s["sessions"][-1]["id"]
    s = wait_for(lambda s: by_id(s, sid)["exited"], "agent exited", timeout=8)
    check("row kept", by_id(s, sid) is not None and by_id(s, sid)["status"] == "idle", summary(s))
    cmd("close", index=index_of(s, sid))


@test
def back_to_one_session():
    """closing down to one session hides the sidebar and the badge"""
    close_extra_sessions()
    s = state()
    check("one left, the first", len(s["sessions"]) == 1 and s["sessions"][0]["id"] == first_id, summary(s))
    check("sidebar hidden", s["sidebarWidth"] == 0, summary(s))
    check("label as before", " — " not in s["pill"]["label"], s["pill"]["label"])
    # (Closing the last session now removes the pill, M25: scripts/test-pills.py.)


@test
def folders_and_chats():
    """past chats by folder, with one session too; one opens in its folder; folders fold; ⌘n follows the rows"""
    filed = os.path.join(CHATS, "filed")
    os.makedirs(filed)

    def chat(cid, folder, title, age):
        path = os.path.join(filed, cid + ".jsonl")
        with open(path, "w") as f:
            f.write(json.dumps({"type": "user", "cwd": folder, "message": {"content": "hello"}}) + "\n")
            f.write(json.dumps({"type": "ai-title", "aiTitle": title}) + "\n")
        os.utime(path, (time.time() - age,) * 2)

    def group(s, title):
        return next((g for g in s["groups"] if g["title"] == title), None)

    for n in range(7):
        chat(f"b-{n}", B, f"Chat {n}", 100 + n)
    cmd("chats", directory=CHATS)
    s = wait_for(lambda s: group(s, "proj-b"), "the chats")
    check("sidebar with one session", s["sidebarWidth"] == 168, summary(s))
    check("newest three", group(s, "proj-b")["chats"] == [f"Chat {n}" for n in range(3)] and group(s, "proj-b")["more"] == 4,
          str(s["groups"]))
    s = cmd("showMore", directory=B)
    check("all seven", len(group(s, "proj-b")["chats"]) == 7 and group(s, "proj-b")["more"] == 0, str(s["groups"]))

    cmd("new", directory=B)
    cmd("new", directory=A)
    s = cmd("new", directory=B)
    settle()
    check("grouped", group(s, "proj-b")["sessions"] == [1, 3] and group(s, "proj-a")["sessions"] == [2], str(s["groups"]))
    s = cmd("cmdN", index=2)
    check("cmd-3 is the third row", s["selected"] == 3, summary(s))
    s = cmd("toggleFolder", directory=B)
    check("folded", group(s, "proj-b")["folded"], str(s["groups"]))
    cmd("cmdN", index=0)
    s = cmd("cmdN", index=1)
    check("selecting a session unfolds its folder", s["selected"] == 1 and not group(s, "proj-b")["folded"], str(s["groups"]))
    close_extra_sessions()

    # Claude itself isn't needed (nor installed on GitHub's runners): only the row matters.
    s = cmd("openChat", name="b-3")
    new = s["sessions"][-1]
    check("opened on its conversation, in its folder",
          (new["conversation"], new["directory"], new["name"]) == ("b-3", B, "Chat 3"), str(new))
    check("no longer listed as past", "Chat 3" not in group(s, "proj-b")["chats"], str(s["groups"]))
    settle()
    close_extra_sessions()
    s = state()
    check("listed again once closed", "Chat 3" in group(s, "proj-b")["chats"], str(s["groups"]))
    for name in os.listdir(filed):
        os.remove(os.path.join(filed, name))
    cmd("chats", directory=CHATS)
    wait_for(lambda s: s["sidebarWidth"] == 0, "the sidebar to go")


def thread_tool(chat, *args, text=None):
    """poppy-thread, as run by session `chat`'s agent"""
    p = subprocess.Popen([os.path.expanduser("~/.config/poppy-dev/bin/poppy-thread"), *args], text=True,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         env={**os.environ, "POPPY_SESSION": chat})
    p.stdin.write(text or "")
    p.stdin.close()
    return p


def ended(p):
    p.wait(timeout=10)
    return p.stdout.read()


def thread_file(sid, kind):
    return os.path.expanduser(f"~/.config/poppy-dev/threads/{sid}.{kind}")


@test
def threads():
    """poppy-thread: a nested session in its own worktree, its report, a follow-up, and closing it"""
    repo = os.path.join(TMP, "repo")
    subprocess.run(["git", "init", "-q", repo], check=True)
    subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com",
                    "commit", "-q", "--allow-empty", "-m", "first"], check=True)
    cmd("threadCommand", command="cat")
    s = cmd("new", directory=repo)
    settle()
    chat = s["sessions"][-1]["id"]
    selected = s["selected"]

    def tool(*args, text=None):
        return thread_tool(chat, *args, text=text)

    def finish(thread, message, paused=False):
        with open(thread_file(thread["id"], "report"), "w") as f:
            json.dump({"last_assistant_message": message, "background_tasks": [{"id": "1"}] if paused else []}, f)
        report(thread, "done")

    running = tool("start", "Fix the ring", text="do it")
    s = wait_for(lambda s: s["sessions"][-1]["parent"] == chat, "the thread", timeout=10)
    thread = s["sessions"][-1]
    check("named, on its branch", (thread["name"], thread["branch"]) == ("Fix the ring", "thread/fix-the-ring"), str(thread))
    check("in its worktree", os.path.realpath(thread["directory"]) == os.path.realpath(f"{repo}/.claude/worktrees/fix-the-ring"),
          thread["directory"])
    check("not selected", s["selected"] == selected, summary(s))
    group = next(g for g in s["groups"] if g["title"] == "repo")
    check("under its chat", group["sessions"][-2:] == [len(s["sessions"]) - 2, len(s["sessions"]) - 1], str(group))
    report(thread, "working")
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "working", "working")
    finish(thread, "not yet", paused=True)
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "done", "paused")
    time.sleep(1)
    check("still waiting while the thread is only paused", running.poll() is None)
    report(thread, "working")
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "working", "working again")
    finish(thread, "All fixed.")
    out = ended(running)
    check("report", running.returncode == 0 and "All fixed." in out and "thread/fix-the-ring: 0 commits" in out, out)
    s = state()
    check("no badge for a finished thread", s["pill"]["badge"] == 0, summary(s))

    short = thread["id"][:4].lower()
    out = ended(tool("list"))
    check("listed", all(x in out for x in (short, "Fix the ring", "task: do it", "last report: All fixed.")), out)
    with open(thread_file(thread["id"], "compactions"), "w") as f:
        f.write("xx")
    out = ended(tool("list"))
    check("its compactions listed", "compacted 2x" in out, out)
    check("no notes in a normal chat", "only a parent chat" in ended(tool("notes")))
    running = tool("send", short, text="one more thing")
    wait_for(lambda s: "one more thing" in by_id(s, thread["id"])["screen"], "the message in the thread")
    report(thread, "working")
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "working", "working on it")
    finish(thread, "That too.")
    check("second report", "That too." in ended(running))
    first = tool("send", short, text="job one")
    wait_for(lambda s: "job one" in by_id(s, thread["id"])["screen"], "job one in the thread")
    report(thread, "working")
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "working", "job one running")
    second = tool("send", short, text="job two")
    time.sleep(1.5)
    check("a busy thread isn't interrupted", "job two" not in by_id(state(), thread["id"])["screen"])
    finish(thread, "One is done.")
    check("the first report is for the first message", "One is done." in ended(first))
    wait_for(lambda s: "job two" in by_id(s, thread["id"])["screen"], "job two in the thread")
    check("still waiting for its own report", second.poll() is None)
    report(thread, "working")
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "working", "job two running")
    finish(thread, "Two is done.")
    check("then its own", "Two is done." in ended(second))
    out = ended(tool("send", "zzzz", text="x"))
    check("unknown thread", "no thread zzzz" in out, out)

    running = tool("close", short)
    ended(running)
    check("closed", by_id(state(), thread["id"]) is None and running.returncode == 0)
    check("its files are gone", not os.path.exists(thread_file(thread["id"], "report"))
          and not os.path.exists(thread_file(thread["id"], "compactions")))
    deadline = time.time() + 8
    while os.path.exists(thread["directory"]) and time.time() < deadline:
        time.sleep(0.2)
    check("nothing to keep: the worktree is gone", not os.path.exists(thread["directory"]))
    cmd("threadCommand")
    close_extra_sessions()


@test
def parent_chat():
    """a parent chat: its own instructions, kept through a restart, and saved"""
    s = cmd("newParent", command='basename "$POPPY_THREADS"; cat', directory=A)
    settle()
    sid = s["sessions"][-1]["id"]
    wait_for(lambda s: "poppy-thread-parent.txt" in by_id(s, sid)["screen"], "the parent chat's instructions", timeout=10)
    cmd("restart", index=index_of(state(), sid))
    wait_for(lambda s: "poppy-thread-parent.txt" in by_id(s, sid)["screen"], "them after a restart", timeout=10)
    with open(os.path.expanduser("~/.config/poppy-dev/state.json")) as f:
        saved = [x for p in json.load(f)["pills"] for x in p["sessions"] if x["id"] == sid]
    check("saved", saved and saved[0].get("isParentChat") is True, str(saved))
    s = cmd("new", command="cat", directory=A)
    check("the next session is a normal one", s["sessions"][-1]["parentChat"] is False)
    close_extra_sessions()


@test
def parent_chat_reopened():
    """a closed parent chat reopens with its threads, their last reports and its notes"""
    cmd("threadCommand", command="cat")
    s = cmd("newParent", command="cat", directory=A)
    settle()
    parent = s["sessions"][-1]
    sid = parent["id"]
    check("no notes yet", "no notes yet" in ended(thread_tool(sid, "notes")))
    check("too long", "not saved" in ended(thread_tool(sid, "notes", "--save", text="x" * 8001)))
    check("saved", "Notes saved" in ended(thread_tool(sid, "notes", "--save", text="Ship on Friday.")))

    running = thread_tool(sid, "start", "--here", "Look around", text="look")
    s = wait_for(lambda s: s["sessions"][-1]["parent"] == sid, "the thread", timeout=10)
    thread = s["sessions"][-1]
    report(thread, "working")
    wait_for(lambda s: by_id(s, thread["id"])["status"] == "working", "working")
    with open(thread_file(thread["id"], "report"), "w") as f:
        json.dump({"last_assistant_message": "Looked.", "background_tasks": []}, f)
    report(thread, "done")
    check("report", "Looked." in ended(running))
    cmd("restart", index=index_of(state(), thread["id"]))
    settle()
    out = ended(thread_tool(sid, "wait", thread["id"][:4].lower()))
    check("its report outlives its agent, marked as old", "Looked." in out and "before its agent restarted" in out, out)

    folder = os.path.join(CHATS, "parents")
    os.makedirs(folder)
    with open(os.path.join(folder, "p-1.jsonl"), "w") as f:
        f.write(json.dumps({"type": "user", "cwd": A, "message": {"content": "hello"}}) + "\n")
        f.write(json.dumps({"type": "ai-title", "aiTitle": "The plan"}) + "\n")
    with open(parent["statusFile"] + ".conversation", "w") as f:
        f.write("p-1")
    wait_for(lambda s: by_id(s, sid)["conversation"] == "p-1", "its conversation")
    cmd("close", index=index_of(state(), sid))
    s = wait_for(lambda s: by_id(s, sid) is None, "the parent chat closed")
    check("its thread stays", by_id(s, thread["id"]) is not None, summary(s))
    cmd("chats", directory=CHATS)
    wait_for(lambda s: any("The plan" in g["chats"] for g in s["groups"]), "it listed as a past chat")
    s = cmd("openChat", name="p-1")
    again = by_id(s, sid)
    check("the same session again, a parent chat", again is not None and again["parentChat"] is True, summary(s))
    out = ended(thread_tool(sid, "list"))
    check("with its thread and last report", "Look around" in out and "last report: Looked." in out, out)
    check("and its notes", "Ship on Friday." in ended(thread_tool(sid, "notes")))
    settle()
    os.remove(thread_file(sid, "notes.md"))
    cmd("threadCommand")
    close_extra_sessions()
    os.remove(os.path.join(folder, "p-1.jsonl"))
    cmd("chats", directory=CHATS)
    wait_for(lambda s: s["sidebarWidth"] == 0, "the sidebar to go")


# --- teardown ----------------------------------------------------------------------------

cmd("chats", directory=os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "projects"))

cmd("focus") if state()["state"] == "expanded" else None
if state()["state"] == "expanded":
    cmd("collapse")
    settle()
for key in ("autoOpenOnInput", "autoOpenOnDone", "autoOpenFocus"):
    default = key == "autoOpenFocus"
    cmd("autoOpen", key=key, value=original.get(key, default))

print(f"\n{len(passed)} passed, {len(failed)} failed")
sys.exit(1 if failed else 0)
