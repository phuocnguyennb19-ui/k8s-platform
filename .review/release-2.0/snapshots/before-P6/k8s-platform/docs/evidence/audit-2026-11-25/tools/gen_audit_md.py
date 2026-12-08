"""Build AUDIT-2026-11-25.md from the published HTML audit and a hand-written template.

Mermaid sources and the 42-finding array are extracted from the HTML, not retyped, so the Markdown
cannot drift from the audit baseline. Usage: python3 -I gen_audit_md.py <audit.html> <template.md> <out.md>
"""
import html
import json
import re
import sys

AREA = {"Chart": "Chart + Helmfile", "CI": "CI/CD", "Sec": "Bảo mật"}
NON_BR_TAG = re.compile(r"<(?!br/?>)([^<>\n]*)>")


def mermaid_blocks(src):
    blocks = re.findall(r'<pre class="mermaid">\n?(.*?)</pre>', src, re.S)
    out = []
    for b in blocks:
        text = html.unescape(b).strip("\n")
        out.append(NON_BR_TAG.sub(r"#lt;\1#gt;", text))
    return out


def findings(src):
    m = re.search(r"const F = (\[.*?\n\]);", src, re.S)
    if not m:
        sys.exit("finding array not found")
    return json.loads(m.group(1))


def md_cell(s):
    s = re.sub(r"</?strong>", "**", s)
    s = re.sub(r"</?code>", "`", s)
    if re.search(r"<[a-z/]", s):
        sys.exit(f"unconverted HTML left in cell: {s!r}")
    s = html.unescape(s)
    return s.replace("|", "\\|").replace("\n", " ")


def findings_table(rows):
    lines = ["| ID | Mức | Lớp | Vấn đề | Bằng chứng | Đề xuất của auditor |", "|---|---|---|---|---|---|"]
    for fid, sev, area, title, evidence, fix in rows:
        lines.append(f"| {fid} | {sev} | {AREA[area]} | {md_cell(title)} | {md_cell(evidence)} | {md_cell(fix)} |")
    return "\n".join(lines)


def main(html_path, tpl_path, out_path):
    src = open(html_path, encoding="utf-8").read()
    tpl = open(tpl_path, encoding="utf-8").read()
    diagrams = mermaid_blocks(src)
    rows = findings(src)
    if len(diagrams) != 16 or len(rows) != 42:
        sys.exit(f"expected 16 diagrams / 42 findings, got {len(diagrams)} / {len(rows)}")
    for i, d in enumerate(diagrams, 1):
        tpl = tpl.replace("{{D%d}}" % i, "```mermaid\n%s\n```" % d)
    tpl = tpl.replace("{{FINDINGS}}", findings_table(rows))
    counts = {k: 0 for k in ("High", "Medium", "Low", "Chart", "CI", "Sec")}
    for r in rows:
        counts[r[1]] += 1
        counts[r[2]] += 1
    for k, v in counts.items():
        tpl = tpl.replace("{{COUNT_%s}}" % k, str(v))
    tpl = tpl.replace("{{COUNT_ALL}}", str(len(rows)))
    left = re.findall(r"\{\{[A-Z0-9_]+\}\}", tpl)
    if left:
        sys.exit(f"unfilled placeholders: {left}")
    open(out_path, "w", encoding="utf-8").write(tpl)
    print(f"wrote {out_path}: {len(diagrams)} diagrams, {len(rows)} findings, counts={counts}")


if __name__ == "__main__":
    main(*sys.argv[1:4])
