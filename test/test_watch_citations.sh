#!/bin/bash
# Check the watch PR's citations of Finamp's own code: every `// Finamp:` (and every other comment naming a repo file)
# names a file that exists and, after it, the function, class, field or l10n key it copies, which must still be in
# that file. Citations name things, never line numbers, because line numbers move whenever Finamp changes.
#
# `--since <commit>` also lists the cited code that differs from that commit, with the watch files that follow it: what to
# read again after Finamp changes. It only reports; a change there is often fine for the watch.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "$@" <<'PY'
import glob, os, re, subprocess, sys

files = sorted(glob.glob("ios/FinampWatch Watch App/**/*.swift", recursive=True)) \
    + sorted(glob.glob("ios/FinampWatch Complication/**/*.swift", recursive=True)) + ["ios/Runner/WatchBridge.swift"] \
    + sorted(glob.glob("lib/services/watch/*.dart")) + ["lib/services/watch_helper.dart"]
path_re = re.compile(r"`((?:lib|ios/Runner)/[\w/.\-]+\.(?:dart|arb|swift))`")
line_re = re.compile(r"(?:lib|ios/Runner)/[\w/.\-]+\.(?:dart|arb|swift):\d+|`:\d+`")
name_re = re.compile(r"`([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)?)`")
list_re = re.compile(r"(?:,\s*`[A-Za-z_][\w.]*`(?:\s*\([^()]*\))?)+")
texts, problems, checked = {}, [], 0
followed = {}  # (path, name): the watch files citing it


def text(path):
    if path not in texts:
        try:
            texts[path] = open(path, encoding="utf-8").read()
        except FileNotFoundError:
            texts[path] = None
    return texts[path]


for f in files:
    # Consecutive comment lines are one block, so a citation wrapped onto the next line is read whole.
    blocks, current = [], None
    for number, line in enumerate(open(f, encoding="utf-8"), 1):
        at = line.find("//")
        if at < 0:
            current = None
            continue
        comment = line[at:].lstrip("/").strip()
        if line[:at].strip() == "" and current is not None:
            current[1].append(comment)
        else:
            current = (number, [comment])
            blocks.append(current)
    for number, parts in blocks:
        comment = " ".join(parts)
        if line_re.search(comment):
            problems.append(f"{f}:{number}: a line number; name the function, class or key instead")
        # Each `path` is followed by the names it cites, up to the next path.
        spots = list(path_re.finditer(comment))
        for k, spot in enumerate(spots):
            path = spot.group(1)
            body = text(path)
            if body is None:
                problems.append(f"{f}:{number}: {path} does not exist")
                continue
            # Its names: the list right after it, `path`, `Name`, `Other` (a note), up to the first other word.
            listed = list_re.match(comment, spot.end())
            for name in name_re.findall(listed.group(0) if listed else ""):
                checked += 1
                followed.setdefault((path, name), set()).add(os.path.basename(f))
                last = name.split(".")[-1]
                found = (f'"{last}"' in body) if path.endswith(".arb") else re.search(r"\b" + re.escape(last) + r"\b", body)
                if not found:
                    problems.append(f"{f}:{number}: `{name}` is not in {path}")

for p in problems:
    print(p)
if problems:
    sys.exit(f"Finamp citations: {len(problems)} problem(s)")
print(f"Finamp citations passed ({checked} names checked)")

if len(sys.argv) != 3 or sys.argv[1] != "--since":
    sys.exit("usage: test_watch_citations.sh [--since <commit>]" if len(sys.argv) > 1 else 0)
since = sys.argv[2]
if subprocess.run(["git", "rev-parse", "--verify", "--quiet", since + "^{commit}"], stdout=subprocess.DEVNULL).returncode:
    sys.exit(f"{since} is not a commit here")


def without_comments(source):
    return re.sub(r"^\s*//.*$", "", source, flags=re.M)


def declaration(source, name):
    """The code of a class, function or field, without its spacing; None when it isn't declared here."""
    *owner, member = name.split(".")
    if owner:
        kind = r"^(?:\w+ )*(?:class|enum|mixin|extension(?: type)?) " + re.escape(owner[0]) + r"\b.*?^\}"
        found = re.search(kind, source, re.M | re.S)
        source = found.group(0) if found else ""
    # A declaration starts its line, at the top level or as a class member; a call or a use is deeper or after "return".
    start = re.search(r"^(?:  )?(?!return\b|\}|\))[^\s/@][^\n=(;]*?\b" + re.escape(member) + r"\b|^(?:  )?" + re.escape(member)
                      + r"\b", source, re.M)
    if not start:
        return None
    depth = 0
    for at in range(start.start(), len(source)):
        if source[at] in "([{":
            depth += 1
        elif source[at] in ")]}":
            depth -= 1
        # A body's closing brace or a statement's semicolon ends it (an enum value runs on to the enum's end).
        if depth < 0 or depth == 0 and (source[at] == ";" or source[at] == "}" and source[at + 1:at + 2] == "\n"):
            return "".join(source[start.start():at + 1].split())
    return None


changed = []
for (path, name), users in sorted(followed.items()):
    if not path.endswith(".dart") or "/watch" in path:
        continue
    shown = subprocess.run(["git", "show", f"{since}:{path}"], capture_output=True, encoding="utf-8")
    before, now = without_comments(shown.stdout), without_comments(text(path))
    if before != now:
        old, new = declaration(before, name), declaration(now, name)
        if old is None or new is None or old != new:
            unsure = "" if old and new else " (not found as a declaration: compare the file)"
            changed.append(f"  {path}, {name}{unsure}: {', '.join(sorted(users))}")
print(f"Cited code changed since {since}: {len(changed)} of {len(followed)}", *changed, sep="\n")
PY
