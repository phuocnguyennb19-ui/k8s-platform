import html, re, sys, unicodedata
md = open(sys.argv[1], encoding="utf-8").read()
src = open(sys.argv[2], encoding="utf-8").read()
fail = 0
def check(name, ok, detail=""):
    global fail
    print(f"{'PASS' if ok else 'FAIL'}  {name} {detail}")
    fail += 0 if ok else 1
fences = re.findall(r"^```(\w*)$", md, re.M)
check("code fences balanced", len(fences) % 2 == 0, f"({len(fences)} fence lines)")
blocks = re.findall(r"^```mermaid\n(.*?)\n```$", md, re.M | re.S)
check("16 mermaid blocks", len(blocks) == 16, f"({len(blocks)})")
html_blocks = [html.unescape(b).strip("\n") for b in re.findall(r'<pre class="mermaid">\n?(.*?)</pre>', src, re.S)]
same = [b.replace("#lt;", "<").replace("#gt;", ">") == h for b, h in zip(blocks, html_blocks)]
check("mermaid content == HTML source (entities decoded)", all(same), f"mismatch at {[i+1 for i,s in enumerate(same) if not s]}")
ids = re.findall(r'\["((?:CI|N|F)-?\d+)"', src)
rows = re.findall(r"^\| ((?:CI-|N|F)\d+) \| (High|Medium|Low) \|", md, re.M)
check("42 finding rows", len(rows) == 42, f"({len(rows)})")
check("finding IDs identical to HTML", [r[0] for r in rows] == ids)
for sev, n in (("High", 7), ("Medium", 19), ("Low", 16)):
    check(f"{sev} = {n}", sum(1 for r in rows if r[1] == sev) == n)
table = [l for l in md.splitlines() if re.match(r"^\| ((?:CI-|N|F)\d+) \|", l)]
check("table rows have 6 cells", all(len(re.split(r"(?<!\\)\|", l)) == 8 for l in table))
stripped = re.sub(r"`[^`]*`", "", "\n".join(table))
check("no raw <tag> outside code spans in findings", not re.search(r"<[a-zA-Z/]", stripped))
def slug(h):
    h = h.strip().lower()
    h = re.sub(r"[^\w\s-]", "", h)
    return re.sub(r"\s", "-", h)
anchors = {slug(h) for h in re.findall(r"^#{1,6} (.+)$", md, re.M)}
links = re.findall(r"\]\(#([^)]+)\)", md)
missing = [l for l in links if l not in anchors]
check("internal anchor links resolve (GitLab-style slug)", not missing, f"missing={missing}")
check("relative link to remediation report", "(AUDIT-2026-11-25-REMEDIATION-WAVE-1.md)" in md)
sys.exit(1 if fail else 0)
