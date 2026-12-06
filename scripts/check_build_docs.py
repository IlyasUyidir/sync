#!/usr/bin/env python3
"""Checks docs/build/RULES.md, docs/build/TESTS.md and the rule ids in db/migrations/.

Usage: python3 scripts/check_build_docs.py

A rule lives either in RULES.md (`- C8.23: ...`) or, once enforced in SQL, as a
comment on the statement that enforces it (`-- C8.23: ...`). Ids are never reused.
Exit 1 on any failure.
"""
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RULES = ROOT / "docs/build/RULES.md"
TESTS = ROOT / "docs/build/TESTS.md"
MIGRATIONS = ROOT / "db/migrations"

# TESTS.md is the baseline: change this number only when a test id is added on purpose.
TEST_COUNT = 281

GUARDED = {"G5.3", "C1.12", "C1.19", "C8.4", "C8.23", "C10.2",
           "C12.2", "C12.10", "C13.8", "C16.6", "P5.3"}
RULE_ID = r"(?:G\d+|N|R|C\d+|P\d+|F\d+)\.\d+"
TEST_ID = r"[CGPF]\d+-\d+"
BANNED = [r"\bWhy\b", r"\bWhat:", r"[Kk]nown limit", r"\bSPEC\b", r"\bQ\d+\b",
          r"\bD(?:[1-9]|1[0-7])\b(?! FF)", r"\bRG_[A-Z]+", r"§1[0-5]\b", r"\bX\d+\b", r"\bA\d+\b"]

errors = []


def fail(msg):
    errors.append(msg)


def line_of(text, pos):
    return text.count("\n", 0, pos) + 1


def sql_comments(text):
    """(line number, comment text) for every `--` comment, outside string literals."""
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        in_str = False
        for i, ch in enumerate(line):
            if ch == "'":
                in_str = not in_str
            elif not in_str and line.startswith("--", i):
                out.append((n, line[i + 2:].strip()))
                break
    return out


def main():
    rules = RULES.read_text()
    tests = TESTS.read_text()
    migrations = {p.name: p.read_text() for p in sorted(MIGRATIONS.glob("*.sql"))} if MIGRATIONS.is_dir() else {}

    # 1. Test ids: unique, numbered 1..n per section, TEST_COUNT in all.
    test_list = re.findall(r"^- \[(" + TEST_ID + r")\] ", tests, re.M)
    if len(test_list) != len(set(test_list)):
        fail("TESTS.md: duplicate test ids")
    per_sec = defaultdict(list)
    for tid in test_list:
        sec, num = tid.rsplit("-", 1)
        per_sec[sec].append(int(num))
    for sec, nums in per_sec.items():
        if nums != list(range(1, len(nums) + 1)):
            fail(f"TESTS.md: {sec} ids are not numbered 1..{len(nums)} in order")
    if len(test_list) != TEST_COUNT:
        fail(f"TESTS.md has {len(test_list)} test ids, expected {TEST_COUNT}")
    print(f"test ids: {len(test_list)} in {len(per_sec)} sections")

    # 2. Rule ids: defined once, in RULES.md or in a migration; 1..n per section across both.
    defs = {}  # id -> (place, text)
    order = []
    for m in re.finditer(r"^- (" + RULE_ID + r"): (.*)$", rules, re.M):
        rid = m.group(1)
        if rid in defs:
            fail(f"RULES.md:{line_of(rules, m.start())}: duplicate rule id {rid}")
        defs[rid] = (f"RULES.md:{line_of(rules, m.start())}", m.group(2))
        order.append(rid)
    in_sql = 0
    for name, text in migrations.items():
        for n, c in sql_comments(text):
            m = re.match(r"(" + RULE_ID + r"): (.*)$", c)
            if not m:
                continue
            rid = m.group(1)
            if rid in defs:
                fail(f"{name}:{n}: rule {rid} already defined at {defs[rid][0]}")
            defs[rid] = (f"{name}:{n}", m.group(2))
            in_sql += 1
    by_sec = defaultdict(list)
    for rid in defs:
        sec, num = rid.rsplit(".", 1)
        by_sec[sec].append(int(num))
    for sec, nums in by_sec.items():
        missing = sorted(set(range(1, max(nums) + 1)) - set(nums))
        if missing:
            fail(f"rule ids: {sec} has no rule " + ", ".join(f"{sec}.{i}" for i in missing))
    for i, rid in enumerate(order):
        sec, num = rid.rsplit(".", 1)
        prev = next((p for p in reversed(order[:i]) if p.rsplit(".", 1)[0] == sec), None)
        if prev and int(prev.rsplit(".", 1)[1]) >= int(num):
            fail(f"RULES.md: {rid} out of order (after {prev})")
    print(f"rule ids: {len(defs)} in {len(by_sec)} sections ({len(defs) - in_sql} in RULES.md, {in_sql} in SQL)")

    # 3. Every rule reference resolves.
    docs = {"RULES.md": rules, "TESTS.md": tests}
    for doc, text in docs.items():
        for m in re.finditer(r"\b" + RULE_ID + r"\b", text):
            if m.group(0) not in defs:
                fail(f"{doc}:{line_of(text, m.start())}: reference to undefined rule {m.group(0)}")
    for name, text in migrations.items():
        for n, c in sql_comments(text):
            for ref in re.findall(r"\b" + RULE_ID + r"\b", c):
                if ref not in defs:
                    fail(f"{name}:{n}: reference to undefined rule {ref}")

    # 4. GUARD tags: exactly the listed rules, wherever they live.
    guarded = {rid for rid, (_, text) in defs.items() if "GUARD:" in text}
    if guarded != GUARDED:
        fail(f"GUARD on {sorted(guarded - GUARDED)}, missing on {sorted(GUARDED - guarded)}")

    # 5. Error codes: every code used is defined once in section E.
    codes = re.findall(r"^- (SYNC-[A-Z]+-\d+) ·", rules, re.M)
    if len(codes) != len(set(codes)):
        fail("RULES.md: duplicate error code")
    for doc, text in list(docs.items()) + list(migrations.items()):
        for code in sorted(set(re.findall(r"SYNC-[A-Z]+-\d+", text)) - set(codes)):
            fail(f"{doc}: undefined error code {code}")

    # 6. No history, reasons or human-only references in builder docs and migration comments.
    for doc, text in docs.items():
        for pat in BANNED:
            for m in re.finditer(pat, text):
                fail(f"{doc}:{line_of(text, m.start())}: banned text '{m.group(0)}'")
    for name, text in migrations.items():
        for n, c in sql_comments(text):
            for pat in BANNED:
                for m in re.finditer(pat, c):
                    fail(f"{name}:{n}: banned text '{m.group(0)}'")

    for e in errors:
        print("FAIL", e)
    print("ok" if not errors else f"{len(errors)} failure(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
