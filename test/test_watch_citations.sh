#!/bin/bash
# Check the watch PR's citations of Finamp's own code: every `// Finamp:` (and every other comment naming a repo file)
# names a file that exists and, after it, the function, class, field or l10n key it copies, which must still be in
# that file. Citations name things, never line numbers, because line numbers move whenever Finamp changes.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import glob, re, sys

files = sorted(glob.glob("ios/FinampWatch Watch App/**/*.swift", recursive=True)) \
    + sorted(glob.glob("ios/FinampWatch Complication/**/*.swift", recursive=True)) + ["ios/Runner/WatchBridge.swift"] \
    + sorted(glob.glob("lib/services/watch/*.dart")) + ["lib/services/watch_helper.dart"]
path_re = re.compile(r"`((?:lib|ios/Runner)/[\w/.\-]+\.(?:dart|arb|swift))`")
line_re = re.compile(r"(?:lib|ios/Runner)/[\w/.\-]+\.(?:dart|arb|swift):\d+|`:\d+`")
name_re = re.compile(r"`([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)?)`")
list_re = re.compile(r"(?:,\s*`[A-Za-z_][\w.]*`(?:\s*\([^()]*\))?)+")
texts, problems, checked = {}, [], 0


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
                last = name.split(".")[-1]
                found = (f'"{last}"' in body) if path.endswith(".arb") else re.search(r"\b" + re.escape(last) + r"\b", body)
                if not found:
                    problems.append(f"{f}:{number}: `{name}` is not in {path}")

for p in problems:
    print(p)
if problems:
    sys.exit(f"Finamp citations: {len(problems)} problem(s)")
print(f"Finamp citations passed ({checked} names checked)")
PY
