#!/usr/bin/env python3
"""A stand-in for nerdr, to try the app without one: the connector runs it
in nerdr's place, with --nerdr.

    nerdr-mobile serve --nerdr app/tool/fake_nerdr.py

It answers `list --json` and `api FOLDER` as nerdr's API does
(https://nerdr.app/api/requests/), for one folder, FAKE_NERDR_ROOT or
~/develop, with two tabs whose agents work, ask and finish by themselves.
It keeps nothing: each `api` starts afresh.
"""

import json
import os
import sys
import threading
import time

ROOT = os.environ.get("FAKE_NERDR_ROOT", os.path.expanduser("~/develop"))

lock = threading.Lock()
subscribed = False


def out(obj):
    with lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()


def event(obj):
    if subscribed:
        out(obj)


ASK = """
  Bash command

    rm -rf build && go test ./...

  Do you want to proceed?
  > 1. Yes
    2. Yes, and don't ask again for rm commands
    3. No, and tell Claude what to do differently (esc)
"""

tabs = [
    {
        "id": "t1",
        "name": "fix-login",
        "dir": ROOT + "/fix-login",
        "status": "tests pass, writing the docs",
        "task": "The login form forgets the user name when the password is wrong. Fix it, with a test.",
        "agents": [
            {"id": "t1", "num": 1, "kind": "claude", "model": "opus", "state": "working", "context_percent": 41},
        ],
        "branches": [
            {"repo": "web", "branch": "fix-login", "ahead": 3, "behind": 0, "lines_added": 120,
             "lines_deleted": 14, "files_changed": 4, "pushed": True, "pr": 42, "pr_state": "OPEN",
             "ci": "pending", "pr_url": "https://github.com/example/web/pull/42"},
        ],
        "terminals": [{"id": "t1-term", "name": "terminal", "command": "npm run dev", "running": True}],
    },
    {
        "id": "t2",
        "name": "ci-cache",
        "dir": ROOT + "/ci-cache",
        "status": "done: the cache halves the CI time",
        "task": "Cache the Go modules in CI.",
        "agents": [
            {"id": "t2", "num": 1, "kind": "codex", "state": "done", "context_percent": 77},
            {"id": "a3", "num": 2, "kind": "claude", "state": "blocked", "reviewer": True},
        ],
        "branches": [
            {"repo": "api", "branch": "ci-cache", "ahead": 1, "behind": 2, "lines_added": 18,
             "lines_deleted": 2, "files_changed": 1, "pushed": True, "pr": 7, "pr_state": "OPEN", "ci": "pass"},
            {"repo": "web", "branch": "ci-cache", "ahead": 1, "behind": 0, "lines_added": 9,
             "lines_deleted": 0, "files_changed": 1, "pushed": False},
        ],
        "terminals": [],
    },
]
questions = [
    {"id": 1, "kind": "plugin_run", "text": "May 1:claude run the plugin deploy-preview in fix-login?",
     "agent": "t1", "plugin": "deploy-preview"},
]
screens = {
    "t1": ["$ go test ./...", "ok   example/web/login  0.412s"],
    "t2": ["Done. The cache is keyed on go.sum; CI went from 6m to 3m."],
    "a3": ["Reviewing ci-cache.", ASK],
    "t1-term": ["> web@1.0.0 dev", "> vite", "", "  VITE ready in 312 ms", "  ➜  Local: http://localhost:5173/"],
}
next_question = 2
next_tab = 3
step = 0


def agents():
    for t in tabs:
        for a in t["agents"]:
            yield t, a


def find(agent_id):
    for t, a in agents():
        if a["id"] == agent_id:
            return t, a
    return None, None


def waiting():
    blocked = [a["id"] for _, a in agents() if a["state"] == "blocked"]
    done = [a["id"] for _, a in agents() if a["state"] == "done"]
    return blocked + done


def set_state(tab, agent, state):
    was = agent["state"]
    if was == state:
        return
    agent["state"] = state
    event({"event": "agent", "tab_id": tab["id"], "name": tab["name"], "agent": agent, "was": was})
    event({"event": "waiting", "waiting": waiting()})


def tick():
    """The first tab's agent works, asks now and then, and goes on."""
    global step
    while True:
        time.sleep(1)
        with state_lock:
            step += 1
            t, a = find("t1")
            if a is None:
                continue
            if a["state"] == "working":
                screens["t1"].append(f"  working… step {step}")
                if step % 12 == 0:
                    screens["t1"].append(ASK)
                    set_state(t, a, "blocked")
            if step % 15 == 0:
                b = t["branches"][0]
                b["ci"] = {"pending": "pass", "pass": "fail", "fail": "pending"}[b["ci"]]
                event({"event": "tab", "tab": t})


state_lock = threading.RLock()
next_pane = 1


def handle(req):
    global subscribed, next_question, next_tab, next_pane
    op = req.get("op")
    if op == "subscribe":
        subscribed = True
        return {}
    if op == "state":
        return {"root": ROOT, "tabs": tabs, "waiting": waiting(), "questions": questions,
                "agents": ["claude", "codex"]}
    if op == "read":
        target = req.get("target") or req.get("agent")
        if target not in screens:
            raise ValueError(f"there is no agent or terminal {target}")
        lines = "\n".join(screens[target]).split("\n")
        return {"text": "\n".join(lines[-int(req.get("lines") or 80):])}
    if op == "type":
        target = req.get("target") or req.get("agent")
        if target not in screens:
            raise ValueError(f"there is no agent or terminal {target}")
        typed = (req.get("text") or "") + "".join(
            k if len(k) == 1 else f"<{k}>" for k in req.get("keys") or [])
        screens[target].append(f"(typed: {typed})")
        t, a = find(target)
        if a is not None and a["state"] in ("blocked", "idle", "done"):
            screens[target].append("  working…")
            set_state(t, a, "working")
        return {}
    if op == "send":
        t, a = find(req.get("agent"))
        if a is None:
            raise ValueError("there is no such agent")
        screens[a["id"]].append(f"> {req.get('text')}")
        set_state(t, a, "working")
        return {}
    if op == "seen":
        t, a = find(req.get("agent"))
        if a is None:
            raise ValueError("there is no such agent")
        if a["state"] == "done":
            set_state(t, a, "idle")
        return {}
    if op == "answer":
        q = next((q for q in questions if q["id"] == req.get("question")), None)
        if q is None:
            raise ValueError("there is no such question")
        questions.remove(q)
        event({"event": "answered", "question_id": q["id"]})
        event({"event": "notice", "text": f"{'Yes' if req.get('yes') else 'No'} to {q['plugin'] or q['kind']}"})
        return {}
    if op == "wake":
        return {}
    if op == "repos":
        return [{"name": "web", "path": ROOT + "/web"}, {"name": "api", "path": ROOT + "/api"}]
    if op == "new_tab":
        branch = req.get("branch") or ""
        if not branch or " " in branch:
            raise ValueError(f"{branch!r} is not a valid branch name")
        tid = f"t{next_tab}"
        next_tab += 1
        tab = {"id": tid, "name": branch, "dir": f"{ROOT}/{branch}", "status": "", "task": req.get("task", ""),
               "agents": [{"id": tid, "num": 1, "kind": req.get("agent") or "claude", "state": "starting"}],
               "branches": [{"repo": r, "branch": branch, "ahead": 0, "behind": 0, "lines_added": 0,
                             "lines_deleted": 0, "files_changed": 0, "pushed": False} for r in req.get("repos", [])],
               "terminals": []}
        screens[tid] = [f"Starting {tab['agents'][0]['kind']} on: {tab['task']}"]

        def later():
            time.sleep(1)
            with state_lock:
                tabs.append(tab)
                event({"event": "tab_opened", "tab": tab})
                event({"event": "agent", "tab_id": tid, "name": branch, "agent": tab["agents"][0]})
        threading.Thread(target=later, daemon=True).start()
        return {"branch": branch}
    if op in ("new_terminal", "new_agent", "close_tab"):
        tab = next((t for t in tabs if t["id"] == req.get("tab")), None)
        if tab is None:
            raise ValueError(f"there is no tab {req.get('tab')!r}")
        if op == "close_tab":
            # As nerdr: with remove, refused while work would be lost; here
            # while any branch is not pushed.
            if req.get("remove"):
                for b in tab["branches"]:
                    if not b["pushed"]:
                        raise ValueError(f"not closed: commits not pushed in {b['repo']}; "
                                         "push them, or close without remove")
            tabs.remove(tab)
            event({"event": "tab_closed", "tab_id": tab["id"], "name": tab["name"]})
            event({"event": "waiting", "waiting": waiting()})
            what = " and deleted its worktree" if req.get("remove") else ""
            return {"text": f"closed {tab['name']}{what}"}
        pid = f"{tab['id']}-p{next_pane}"
        next_pane += 1
        if op == "new_terminal":
            term = {"id": pid, "name": f"terminal {len(tab.get('terminals', [])) + 1}",
                    "command": "", "running": True}
            tab.setdefault("terminals", []).append(term)
            screens[pid] = [f"{tab['dir']} $ "]
            event({"event": "tab", "tab": tab})
            return {"id": pid}
        agent = {"id": pid, "num": max(a["num"] for a in tab["agents"]) + 1,
                 "kind": req.get("agent") or "claude", "model": req.get("model", ""), "state": "starting"}
        tab["agents"].append(agent)
        screens[pid] = [f"Starting {agent['kind']}…"] + ([f"> {req['task']}"] if req.get("task") else [])
        event({"event": "agent", "tab_id": tab["id"], "name": tab["name"], "agent": agent, "was": ""})
        return {"id": pid}
    if op == "close_pane":
        # As nerdr: any agent or terminal but the tab's first agent.
        target = req.get("target")
        for tab in tabs:
            if target == tab["id"]:
                raise ValueError(f"{tab['agents'][0]['num']}:{tab['agents'][0]['kind']} is the tab's "
                                 "first agent: it stays as long as the tab; close the tab")
            terms = tab.get("terminals", [])
            if any(x["id"] == target for x in terms):
                tab["terminals"] = [x for x in terms if x["id"] != target]
            elif any(a["id"] == target for a in tab["agents"]):
                tab["agents"] = [a for a in tab["agents"] if a["id"] != target]
                event({"event": "waiting", "waiting": waiting()})
            else:
                continue
            screens.pop(target, None)
            event({"event": "tab", "tab": tab})
            return None
        raise ValueError(f"there is no agent or terminal {target!r}")
    if op == "review":
        t, a = find(req.get("agent"))
        if a is None:
            raise ValueError("there is no such agent")
        pid = f"{t['id']}-r{next_pane}"
        next_pane += 1
        if a.get("reviewer"):
            raise ValueError(f"{a['num']}:{a['kind']} is a reviewer itself")
        rev = {"id": pid, "num": max(x["num"] for x in t["agents"]) + 1, "kind": req.get("by") or "claude",
               "model": req.get("model", ""), "state": "working", "reviewer": True}
        t["agents"].append(rev)
        screens[pid] = [f"Reviewing {a['num']}:{a['kind']}'s work…"]
        event({"event": "agent", "tab_id": t["id"], "name": t["name"], "agent": rev, "was": ""})
        return {}
    if op == "quit":
        os._exit(0)
    raise ValueError(f"there is no op {op}")


def api():
    out({"api": 1, "version": "v0.0.0-fake", "root": ROOT})
    threading.Thread(target=tick, daemon=True).start()
    for line in sys.stdin:
        try:
            req = json.loads(line)
        except ValueError:
            continue
        try:
            with state_lock:
                out({"id": req.get("id"), "result": handle(req)})
        except ValueError as e:
            out({"id": req.get("id"), "error": str(e)})


def main():
    args = sys.argv[1:]
    if args[:2] == ["list", "--json"]:
        print(json.dumps([{"root": ROOT, "running": True, "waiting": len(waiting())}]))
    elif args[:1] == ["api"]:
        api()
    else:
        print("fake nerdr: takes list --json, and api FOLDER", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
