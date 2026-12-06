#!/usr/bin/env python3
"""Checks docs/build/RULES.md and docs/build/TESTS.md.

Usage: python3 scripts/check_build_docs.py [SPEC_REV]

SPEC_REV is the commit holding docs/SPEC.md v0.5.0 (default 136c149).
Exit 1 on any failure.
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RULES = ROOT / "docs/build/RULES.md"
TESTS = ROOT / "docs/build/TESTS.md"
SPEC_REV = sys.argv[1] if len(sys.argv) > 1 else "136c149"

GUARDED = {"G5.3", "C1.12", "C1.19", "C8.4", "C8.23", "C10.2",
           "C12.2", "C12.10", "C13.8", "C16.6", "P5.3"}
RULE_ID = r"(?:G\d+|N|R|C\d+|P\d+|F\d+)\.\d+"
TEST_ID = r"[CGPF]\d+-\d+"
BANNED = [r"\bWhy\b", r"\bWhat:", r"[Kk]nown limit", r"\bSPEC\b", r"\bQ\d+\b",
          r"\bD(?:[1-9]|1[0-7])\b(?! FF)", r"\bRG_[A-Z]+", r"§1[0-5]\b", r"\bX\d+\b", r"\bA\d+\b"]

errors = []


def fail(msg):
    errors.append(msg)


def spec_tests():
    text = subprocess.run(["git", "-C", str(ROOT), "show", f"{SPEC_REV}:docs/SPEC.md"],
                          capture_output=True, text=True, check=True).stdout
    return dict(re.findall(r"^- `\[(" + TEST_ID + r")\]` (.*)$", text, re.M))


def main():
    rules = RULES.read_text()
    tests = TESTS.read_text()

    # 1. Test ids: same set as SPEC v0.5.0, no duplicates.
    old = spec_tests()
    new_list = re.findall(r"^- \[(" + TEST_ID + r")\] (.*)$", tests, re.M)
    new = dict(new_list)
    if len(new_list) != len(new):
        fail("TESTS.md: duplicate test ids")
    for i in sorted(set(old) - set(new)):
        fail(f"TESTS.md: missing {i}")
    for i in sorted(set(new) - set(old)):
        fail(f"TESTS.md: unknown {i}")
    reworded = [i for i in old if i in new and old[i] != new[i]]
    print(f"test ids: SPEC {len(old)}, TESTS {len(new)}, reworded {len(reworded)}")
    for i in reworded:
        print(f"  [{i}]\n    was: {old[i]}\n    now: {new[i]}")
    if len(old) != 281:
        fail(f"SPEC at {SPEC_REV} has {len(old)} ids, expected 281")

    # 2. Rule ids: unique, numbered 1..n per section, every reference resolves.
    defined = re.findall(r"^- (" + RULE_ID + r"):", rules, re.M)
    if len(defined) != len(set(defined)):
        fail("RULES.md: duplicate rule ids")
    seen = {}
    for rid in defined:
        sec, num = rid.rsplit(".", 1)
        seen[sec] = seen.get(sec, 0) + 1
        if int(num) != seen[sec]:
            fail(f"RULES.md: {rid} out of sequence")
    known = set(defined)
    for doc, text in (("RULES.md", rules), ("TESTS.md", tests)):
        for ref in sorted(set(re.findall(r"\b" + RULE_ID + r"\b", text))):
            if ref not in known:
                fail(f"{doc}: reference to undefined rule {ref}")
    print(f"rule ids: {len(defined)} in {len(seen)} sections")

    # 3. GUARD tags: exactly the listed rules.
    guarded = set(re.findall(r"^- (" + RULE_ID + r"):.*GUARD:", rules, re.M))
    if guarded != GUARDED:
        fail(f"RULES.md: GUARD on {sorted(guarded - GUARDED)}, missing on {sorted(GUARDED - guarded)}")

    # 4. Error codes: every code used is defined once in section E.
    codes = re.findall(r"^- (SYNC-[A-Z]+-\d+) ·", rules, re.M)
    if len(codes) != len(set(codes)):
        fail("RULES.md: duplicate error code")
    for doc, text in (("RULES.md", rules), ("TESTS.md", tests)):
        for code in sorted(set(re.findall(r"SYNC-[A-Z]+-\d+", text)) - set(codes)):
            fail(f"{doc}: undefined error code {code}")

    # 5. No history, reasons or human-only references in builder docs.
    for doc, text in (("RULES.md", rules), ("TESTS.md", tests)):
        for pat in BANNED:
            for m in re.finditer(pat, text):
                line = text.count("\n", 0, m.start()) + 1
                fail(f"{doc}:{line}: banned text '{m.group(0)}'")

    for e in errors:
        print("FAIL", e)
    print("ok" if not errors else f"{len(errors)} failure(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
