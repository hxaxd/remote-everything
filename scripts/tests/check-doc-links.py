"""Check local Markdown links and heading anchors in tracked documentation."""

import re
import subprocess
from pathlib import Path
from urllib.parse import unquote, urlsplit


ROOT = Path(__file__).resolve().parents[2]


def prose(path):
    fence = None
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        prefix = line.lstrip()[:3]
        if prefix in ("```", "~~~"):
            if not fence:
                fence = prefix
            elif prefix == fence:
                fence = None
        elif not fence:
            yield number, line


def headings(path):
    anchors = set()
    for _, line in prose(path):
        if match := re.match(r"#{1,6}\s+(.+)", line):
            slug = re.sub(r"[^\w -]", "", match[1].strip().lower()).replace(" ", "-")
            anchor = slug
            count = 0
            while anchor in anchors:
                count += 1
                anchor = f"{slug}-{count}"
            anchors.add(anchor)
    return anchors


files = subprocess.check_output(["git", "ls-files", "-z", "--", "*.md"], cwd=ROOT)
docs = {ROOT / name for name in files.decode().split("\0") if name}
anchors = {path: headings(path) for path in docs}
checked = failures = 0
for path in sorted(docs):
    for number, line in prose(path):
        for link in re.findall(r"\]\(([^\s)]+)(?:\s+[^)]*)?\)", line):
            url = urlsplit(link)
            if url.scheme or url.netloc:
                continue
            target = (path.parent / unquote(url.path)).resolve() if url.path else path
            checked += 1
            if target.is_relative_to(ROOT) and target.exists():
                if not url.fragment or target not in docs or unquote(url.fragment) in anchors[target]:
                    continue
            failures += 1
            print(f"{path.relative_to(ROOT)}:{number}: broken link {link}")

print(f"{checked} local links across {len(docs)} Markdown files, {failures} broken")
raise SystemExit(bool(failures))
