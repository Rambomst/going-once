"""Read the first release in CHANGELOG.md from stdin. An expected tag selects its notes."""
import re
import sys

sections = re.split(r"^## ", sys.stdin.read(), flags=re.MULTILINE)
if len(sections) < 2:
    sys.exit("CHANGELOG.md needs a release heading")
tag, _, body = sections[1].partition("\n")
if not re.fullmatch(r"v(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)", tag) or not body.strip():
    sys.exit("Expected a ## vMAJOR.MINOR.PATCH heading followed by release notes")
if len(sys.argv) == 1:
    print(tag)
elif sys.argv[1:] == [tag]:
    print(f"## {tag}\n\n{body.strip()}")
else:
    sys.exit(f"The release tag must match the first changelog heading ({tag})")
