# Validation summary — Remediation Wave 1 (audit 2026-11-25)

Only local, static or fixture checks. No cluster, no GitLab, no cloud. Tool versions: ShellCheck 0.11.0, bash (macOS
system and Homebrew), Python 3 (`-I`), yq v4. Not installed and not added: markdownlint, `mmdc` (Mermaid CLI), checkov.

| # | Check | Command | Exit | Result | Evidence |
|---|---|---|---|---|---|
| 1 | Backup identical to source | `cp -Rp` + sha256 of 1874 files, `diff -q` | 0 | PASS | `backup-manifest.txt` |
| 2 | Audit Markdown vs HTML baseline | `python3 -I check_audit_md.py` (16 mermaid blocks equal to HTML, 42 IDs equal, 7/19/16, fences, anchors, table shape, no raw tags) | 0 | PASS 12/12 (re-run at the end, after the report existed) | this file, section “Final document checks” |
| 3 | Mermaid syntax | — | — | NOT VALIDATED (no `mmdc`; only fence balance + byte equality with the published HTML diagrams) | `AUDIT-2026-11-25.md` Review notes |
| 4 | CI-01 shell syntax | `bash -n scripts/verify.sh` | 0 | PASS | `ci-01-diff.patch` |
| 5 | CI-01 stray command line gone | `grep -nE '^-' scripts/verify.sh`; ShellCheck SC2215 count | 1 / 0 | PASS (no match, 0) | `ci-01-diff.patch` |
| 6 | ShellCheck gate, baseline | `cd scripts && shellcheck -x -s bash ./*.sh ../providers/*/provider.sh` on the backup | 1 | 81 findings | `ci-02-shellcheck-before-after.txt` |
| 7 | ShellCheck gate, after | same command on the current tree; also `-S style`; also from repo root | 0 | PASS, 0 findings | `ci-02-shellcheck-before-after.txt` |
| 8 | All scripts parse | `bash -n` on 11 scripts | 0 | PASS | — |
| 9 | Behaviour equivalence of 3 code changes | old vs new snippets on scratch fixtures | 0 | EQUAL ×3 | `ci-02-shellcheck-before-after.txt` |
| 10 | CI-08 negative tests | `validate-repo.sh --only placeholders prod` in fixtures t1, t2, t3, t6, t7 | 1 | PASS (FAIL reported as expected; old script missed t1–t3) | `ci-08-placeholder-tests.txt` |
| 11 | CI-08 positive tests | same in t4 (no dirs), t5 (clean) | 0 | PASS | `ci-08-placeholder-tests.txt` |
| 12 | CI-08 non-prod severity | t2 dev, t6 dev+staging | 0 / 1 | PASS (WARN for dev/staging, FAIL only for prod) | `ci-08-placeholder-tests.txt` |
| 13 | Real repos untouched by tests | `diff -rq <backup>/k8s-deploy k8s-deploy` after the runs | 0 | PASS | — |
| 14 | CODEOWNERS syntax + precedence | `python3 -I codeowners_sim.py` before/after, 3 repos | 0 | PASS: 0 malformed, intended owners, unrelated paths unchanged | `n8-codeowners-review.txt` |
| 15 | Only in-scope files changed | `diff -rq <backup> kubernetes`; `cmp` of 9 protected files | — | PASS: 8 modified + new docs/evidence/.shellcheckrc; 9/9 protected files same | `final-git-status.txt` |
| 16 | No secrets in docs/evidence | `gitleaks dir <path> --redact` on the evidence dir and both reports | 0 | PASS: “no leaks found” ×3 | this file |
| 17 | Report completeness | grep: 42 IDs in remaining table; 6 High rows PENDING SEPARATE APPROVAL; all relative links and 9 evidence files exist | 0 | PASS | — |

## Final document checks (`check_audit_md.py`, run after the report existed)

```text
PASS  code fences balanced (32 fence lines)
PASS  16 mermaid blocks (16)
PASS  mermaid content == HTML source (entities decoded)
PASS  42 finding rows (42)
PASS  finding IDs identical to HTML
PASS  High = 7
PASS  Medium = 19
PASS  Low = 16
PASS  table rows have 6 cells
PASS  no raw <tag> outside code spans in findings
PASS  internal anchor links resolve (GitLab-style slug)
PASS  relative link to remediation report
```

## Not run (by rule)

Helm install/upgrade/uninstall, `helmfile diff|apply|sync`, any `kubectl`, `-e prod` renders, `verify.sh`, `e2e.sh`,
`helmfile-deploy.sh`, `ci-helmfile.sh`, GitLab pipelines, SOPS decrypt. Static results are not runtime results: the
GitLab jobs `shellcheck`, `platform:verify`, `validate:*` and `placeholders:prod` remain NOT TESTED.

## Limitations

- The CODEOWNERS evaluator is a minimal model of GitLab’s rules for the pattern forms used here; GitLab itself was not
  queried. Group names are placeholders (PENDING).
- Mermaid diagrams were not rendered in this run; they are identical to the diagrams of the published HTML audit.
- `initial-inventory.txt` omits the hash of 19 files with secret-like names (templates and fixtures); compare those
  against the backup instead.
