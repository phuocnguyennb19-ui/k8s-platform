"""Minimal GitLab CODEOWNERS evaluator for the pattern forms used here: '*', '/file', '/dir/', '/a/*/b' (no sections).
Last matching pattern wins. Usage: python3 -I codeowners_sim.py <CODEOWNERS> <path>..."""
import re, sys
def rules(path):
    out, bad = [], []
    for n, raw in enumerate(open(path, encoding="utf-8"), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 2 or not all(p.startswith("@") for p in parts[1:]) or line.startswith("["):
            bad.append((n, line))
        out.append((n, parts[0], parts[1:]))
    return out, bad
def matches(pat, p):
    if pat == "*":
        return True
    rx = re.escape(pat.lstrip("/")).replace(r"\*", "[^/]*")
    rx = "^" + rx + (".*" if pat.endswith("/") else "$")
    return re.match(rx, p) is not None
rs, bad = rules(sys.argv[1])
print(f"syntax: {len(rs)} rules, {len(bad)} malformed {bad if bad else ''}")
for p in sys.argv[2:]:
    hit = [r for r in rs if matches(r[1], p)]
    n, pat, owners = hit[-1]
    print(f"  {p:42} <- line {n:>2} {pat:22} {' '.join(o.split('/')[-1] for o in owners)}")
