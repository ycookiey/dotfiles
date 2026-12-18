"""Undo a Claude Code rewind that restored code over other sessions' work.

    claude-rewind-undo list <session.jsonl> [-n N]
        print the last N file-history snapshots of the session (UTC time, tracked files)
    claude-rewind-undo diff <session.jsonl> <snapshot-time>
        list the tracked files whose content differs from the snapshot's backups
    claude-rewind-undo restore <session.jsonl> <snapshot-time> --window <from> <to>
                               [--also <path>]... [--stash <dir>] [--apply]
        write the snapshot's backups back over those files

"Restore code" in the rewind menu (Esc Esc, /rewind) writes old checkpoint contents
over every file the session has ever edited, including what other sessions sharing
the working tree wrote to those files afterwards. Right before a rewind the session
records a file-history snapshot: for each tracked file, the name of a backup holding
the content at that moment. This tool reads that snapshot from the session's
transcript and puts those backups back.

<session.jsonl> is the transcript of the session that was rewound
(<config dir>/projects/<project>/<session id>.jsonl). <snapshot-time> is a prefix of
the snapshot's UTC timestamp as `list` prints it, e.g. 2026-01-31T08:18; the last
snapshot it matches is used. Pick the last snapshot before the files were rewritten
(their modification times show when).

`diff` shows, per file, the lines the file now lacks and has extra compared with
the backup, and its modification time. A file also differs when someone edited it
after the rewind, so `restore` only touches files last modified inside --window
(local time, "YYYY-mm-dd HH:MM:SS", the moment of the rewind) or named with --also;
it reports the rest as skipped. Without --apply it only prints what it would do.
With --apply it first copies each file to the stash directory (default: a new
temporary directory, printed), then writes the backup's bytes.

Backups are looked up in <config dir>/file-history/<session id>/ for every
~/.claude* directory; use --history <dir> to name the directory.
"""
import argparse
import difflib
import glob
import json
import os
import shutil
import sys
import tempfile
import time


def load(log, prefix=None, last=None):
    """Return (snapshots, cwd): the session's file-history snapshots and its working directory."""
    snaps, cwd = [], None
    with open(log, encoding="utf-8", errors="replace") as f:
        for line in f:
            if cwd is None and '"cwd"' in line:
                try:
                    cwd = json.loads(line).get("cwd")
                except ValueError:
                    pass
            if '"file-history-snapshot"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            snap = entry.get("snapshot") or {}
            if entry.get("type") != "file-history-snapshot" or not snap.get("timestamp"):
                continue
            if prefix is None or snap["timestamp"].startswith(prefix):
                snaps.append(snap)
    return (snaps[-last:] if last else snaps), cwd


def history_dir(log, given):
    if given:
        return given
    session = os.path.splitext(os.path.basename(log))[0]
    found = [d for d in glob.glob(os.path.join(os.path.expanduser("~"), ".claude*", "file-history", session)) if os.path.isdir(d)]
    if not found:
        sys.exit(f"no file-history directory for session {session}; pass --history <dir>")
    return found[0]


def norm(data):
    return data.replace(b"\r\n", b"\n")


def differing(snap, hist, cwd):
    """Yield (path, backup path, current bytes, backup bytes) for tracked files that differ from their backup."""
    for key, info in sorted((snap.get("trackedFileBackups") or {}).items()):
        path = key if os.path.isabs(key) else os.path.join(cwd or os.getcwd(), key)
        name = info.get("backupFileName")
        if not name or not os.path.isfile(path):
            continue
        backup = os.path.join(hist, name)
        if not os.path.isfile(backup):
            continue
        with open(path, "rb") as f:
            current = f.read()
        with open(backup, "rb") as f:
            saved = f.read()
        if norm(current) != norm(saved):
            yield path, backup, current, saved


def line_counts(current, saved):
    """Lines the file lacks and has extra, compared with the backup."""
    lacks = extra = 0
    old = saved.decode("utf-8", "replace").splitlines()
    new = current.decode("utf-8", "replace").splitlines()
    for d in difflib.unified_diff(old, new, lineterm="", n=0):
        if d.startswith("-") and not d.startswith("---"):
            lacks += 1
        elif d.startswith("+") and not d.startswith("+++"):
            extra += 1
    return lacks, extra


def stamp(path):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(os.path.getmtime(path)))


def pick(args):
    snaps, cwd = load(args.log, prefix=args.snapshot)
    if not snaps:
        sys.exit(f"no file-history snapshot whose time starts with {args.snapshot}")
    return snaps[-1], history_dir(args.log, args.history), cwd


def cmd_list(args):
    snaps, _ = load(args.log, last=args.n)
    for snap in snaps:
        print(snap["timestamp"], len(snap.get("trackedFileBackups") or {}), "tracked")


def cmd_diff(args):
    snap, hist, cwd = pick(args)
    print("snapshot", snap["timestamp"])
    count = 0
    for path, backup, current, saved in differing(snap, hist, cwd):
        lacks, extra = line_counts(current, saved)
        print(f"{stamp(path)}  lacks {lacks}, extra {extra}  {path}  <- {os.path.basename(backup)}")
        count += 1
    print(f"{count} file(s) differ from the snapshot")


def cmd_restore(args):
    snap, hist, cwd = pick(args)
    lo, hi = (time.mktime(time.strptime(t, "%Y-%m-%d %H:%M:%S")) for t in args.window)
    also = {os.path.normcase(os.path.abspath(p)) for p in args.also}
    stash = None
    done = skipped = 0
    print("snapshot", snap["timestamp"])
    for path, backup, current, saved in differing(snap, hist, cwd):
        in_window = lo <= os.path.getmtime(path) <= hi
        if not in_window and os.path.normcase(os.path.abspath(path)) not in also:
            print(f"skip (modified {stamp(path)}, outside the window): {path}")
            skipped += 1
            continue
        print(f"{'restore' if args.apply else 'would restore'} {path} <- {os.path.basename(backup)} ({len(current)} -> {len(saved)} bytes)")
        if args.apply:
            if stash is None:
                stash = args.stash or tempfile.mkdtemp(prefix="claude-rewind-undo-")
            kept = os.path.join(stash, os.path.abspath(path).replace(":", "").lstrip("\\/"))
            os.makedirs(os.path.dirname(kept), exist_ok=True)
            shutil.copy2(path, kept)
            tmp = path + ".rewind-undo-tmp"
            with open(tmp, "wb") as f:
                f.write(saved)
            os.replace(tmp, path)
        done += 1
    print(f"{'restored' if args.apply else 'to restore'}: {done}; skipped: {skipped}")
    if stash:
        print("previous contents kept in", stash)


def main():
    parser = argparse.ArgumentParser(prog="claude-rewind-undo", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("list")
    p.add_argument("log")
    p.add_argument("-n", type=int, default=10)
    p.set_defaults(func=cmd_list)
    for name, func in (("diff", cmd_diff), ("restore", cmd_restore)):
        p = sub.add_parser(name)
        p.add_argument("log")
        p.add_argument("snapshot")
        p.add_argument("--history")
        p.set_defaults(func=func)
    p.add_argument("--window", nargs=2, required=True, metavar=("FROM", "TO"))
    p.add_argument("--also", action="append", default=[])
    p.add_argument("--stash")
    p.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
