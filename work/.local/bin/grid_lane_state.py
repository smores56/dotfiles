"""Where Grid lanes keep their state, shared by grid-lane and grid-lanes.

One directory per lane under `$XDG_STATE_HOME/claude-lanes/<repo>--<branch>`:
`lane.json` (what was asked and how it ended), `pid` while it runs, `out/`
(the only directory the lane itself can write: its report), `result.json`,
`parked.json` once parked, and `acked` once the orchestrator reviewed it.
"""

import hashlib
import json
import os
import stat
import subprocess
import time
from pathlib import Path


def xdg(var, default):
    return Path(os.environ.get(var) or Path.home() / default)


def state_dir():
    return xdg("XDG_STATE_HOME", ".local/state") / "claude-lanes"


def paused_marker():
    return state_dir() / "paused"


def lane_dir(repo, branch):
    return state_dir() / ("%s--%s" % (Path(repo).name, branch.replace("/", "-")))


def alive(pid_file):
    try:
        os.kill(int(Path(pid_file).read_text().split()[0]), 0)
        return True
    except (OSError, ValueError, IndexError):
        return False


def write_private(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w") as handle:
        handle.write(text)


def read_record(lane, name="lane.json"):
    try:
        return json.loads((Path(lane) / name).read_text())
    except (OSError, ValueError):
        return None


def write_record(lane, record, name="lane.json"):
    tmp = Path(lane) / (name + ".tmp")
    write_private(tmp, json.dumps(record, indent=1, sort_keys=True))
    os.replace(tmp, Path(lane) / name)


def update_record(lane, **fields):
    record = read_record(lane) or {}
    record.update(fields)
    write_record(lane, record)
    return record


def lanes():
    root = state_dir()
    return sorted(p for p in root.iterdir() if p.is_dir()) if root.is_dir() else []


def transcript_dir(worktree):
    """Where Claude Code keeps a session's transcripts: the cwd with / and . as -."""
    escaped = str(Path(worktree).resolve()).replace("/", "-").replace(".", "-")
    return Path.home() / ".claude" / "projects" / escaped


def last_activity(worktree, fallback):
    """The newest transcript write for this worktree, else `fallback`."""
    times = [p.stat().st_mtime for p in transcript_dir(worktree).glob("*.jsonl")]
    return max(times) if times else fallback


def now():
    return time.time()


def gitdir_of(repo, worktree):
    """The worktree's git directory, read from the repository's own records.

    The lane can rewrite the `.git` pointer file in its worktree, so trusted git
    never follows it."""
    common = subprocess.run(["git", "-C", str(repo), "rev-parse", "--path-format=absolute",
                             "--git-common-dir"], capture_output=True, text=True).stdout.strip()
    want = Path(worktree).resolve() / ".git"
    for pointer in Path(common).glob("worktrees/*/gitdir"):
        if Path(pointer.read_text().strip()).resolve() == want:
            return str(pointer.parent)
    return None


def lane_git(record, *argv):
    """git on a lane's tree from outside the sandbox, so nothing the lane wrote runs
    or misleads: an explicit git directory, no hooks or fsmonitor, and no replace
    objects or grafts, which the lane could plant to show a review other content."""
    env = {**os.environ, "GIT_NO_REPLACE_OBJECTS": "1", "GIT_GRAFT_FILE": "/dev/null"}
    return subprocess.run(["git", "--git-dir", record["gitdir"], "--work-tree", record["worktree"],
                           "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *argv],
                          cwd=record["worktree"], capture_output=True, text=True, env=env)


def ref_snapshot(record):
    """Every ref, the worktree's HEAD and the shallow and grafts files: a lane only
    edits files, so any change here between runs is the lane writing git state."""
    common = lane_git(record, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip()
    parts = [lane_git(record, "for-each-ref", "--format=%(refname) %(objectname)").stdout,
             lane_git(record, "rev-parse", "HEAD").stdout]
    for name in ("shallow", "info/grafts"):
        path = Path(common) / name
        parts.append(hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else "-")
    return "\n".join(parts)


def tree_problem(record):
    """Why trusted git must not touch the lane's tree, or None: a nested repository
    or gitlink would make git run with configuration the lane wrote."""
    for root, dirs, files in os.walk(record["worktree"]):
        if root != record["worktree"] and (".git" in dirs or ".git" in files):
            return "a nested git repository at %s" % root
        dirs[:] = [d for d in dirs if d != ".git"]
    staged = lane_git(record, "ls-files", "-s").stdout
    if any(line.startswith("160000 ") for line in staged.splitlines()):
        return "a gitlink (submodule) in the index"
    return None


def read_report(path, since, limit=64 * 1024):
    """The lane's report if this run wrote it as a small regular file, else ''.
    A FIFO would hang the read and a symlink could point at a secret."""
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return ""
    if not stat.S_ISREG(info.st_mode) or info.st_mtime < since or info.st_size > limit:
        return ""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd) as handle:
        return handle.read(limit)


def lane_process(pid_file):
    """The live pid in pid_file if it is still a grid-lane, else None: a pid reused
    after a crash belongs to something else."""
    if not alive(pid_file):
        return None
    pid = int(Path(pid_file).read_text().split()[0])
    command = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout
    return pid if "grid-lane" in command else None
