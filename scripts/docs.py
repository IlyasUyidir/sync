#!/usr/bin/env python3
"""Tools for docs/build/: check it, regenerate CORE-API.md, print what a model should read.

  python3 scripts/docs.py check                  every check below; exit 1 on any failure
  python3 scripts/docs.py api                    write docs/build/CORE-API.md from db/migrations/
  python3 scripts/docs.py pack bank              what a builder of `bank` reads, as one text
  python3 scripts/docs.py pack ledger --review   the same, plus its SQL and the review questions
  python3 scripts/docs.py pack close bank --review   a review of how two files fit together
  python3 scripts/docs.py review                 the menu of review parts, each with its sentence
  python3 scripts/docs.py review ledger          one part of docs/build/REVIEW-PLAN.md, ready to paste
"""
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "docs/build"
MIGRATIONS = ROOT / "db/migrations"
API = BUILD / "CORE-API.md"
NOT_AREAS = {"INDEX", "CORE-API", "STACK", "REVIEW", "REVIEW-PLAN"}
PLAN = BUILD / "REVIEW-PLAN.md"
STATUSES = ("next", "optional", "done")
MAX_PART_TOKENS = 50000  # raised for the invoices part, which holds all of F4 and grew with its screens (48 758, Dec 2026)

# Change these numbers only when a rule, test or error code is added on purpose.
RULE_COUNT = 954
TEST_COUNT = 630
CODE_COUNT = 140

GUARDED = {"G5.3", "C1.12", "C1.19", "C2.17", "C8.4", "C8.23", "C10.2",
           "C12.2", "C12.10", "C13.8", "C16.6", "P5.3", "F5.14", "F5.24", "F5.39", "F6.10", "F6.39",
           "P7.1", "P7.8", "P8.3", "P8.5"}
RULE_ID = r"(?:G\d+|N|R|C\d+|P\d+|F\d+)\.\d+"
TEST_ID = r"[CGPF]\d+-\d+"
CODE = r"SYNC-([A-Z]+)-\d+"
BANNED = [r"\bWhy\b", r"\bWhat:", r"[Kk]nown limit", r"\bSPEC\b", r"\bQ\d+\b",
          r"\bD(?:[1-9]|1[0-7])\b(?! FF)", r"\bRG_[A-Z]+", r"§", r"\bX\d+\b", r"\bA\d+\b",
          r"\bRULES\.md", r"\bTESTS\.md", r"\bDATA-MODEL"]
PLUGINS = {"inbox": "inbox", "inv": "invoices", "bank": "bank", "tva": "tva",
           "rep": "reports", "close": "close", "home": "home", "cmd": "command-bar"}
PRIVATE_TABLES = {"session", "login_guard", "jwt_key", "plugin_secret", "journal_counter"}

errors = []


def fail(msg):
    errors.append(msg)


class Area:
    """One file of docs/build/ that holds rules."""

    def __init__(self, path):
        self.path = path
        self.name = str(path.relative_to(BUILD).with_suffix(""))
        self.text = path.read_text()
        self.lines = self.text.splitlines()
        self.sections = re.findall(r"^## ([A-Z]\d*) ", self.text, re.M)
        self.rules = re.findall(r"^- (" + RULE_ID + r"): (.*)$", self.text, re.M)
        self.tests = re.findall(r"^- \[(" + TEST_ID + r")\] ", self.text, re.M)
        self.codes = [m.group(1) for m in re.finditer(r"^- (SYNC-[A-Z]+-\d+) · \d{3} · ", self.text, re.M)]
        m = re.search(r"^Touches: (.*)$", self.text, re.M)
        self.touches = re.findall(r"`([\w/-]+)\.md`", m.group(1)) if m else []
        m = re.search(r"^SQL: (.*)$", self.text, re.M)
        self.sql = re.findall(r"`(\w+)`(?! \(to write\))", m.group(1)) if m else []

    def body(self):
        return "\n".join(l for l in self.lines if not l.startswith(("Touches: ", "SQL: ")))


def areas():
    return [Area(p) for p in sorted(BUILD.rglob("*.md")) if p.stem not in NOT_AREAS]


def migrations():
    return {re.sub(r"^\d+_", "", p.stem): p for p in sorted(MIGRATIONS.glob("*.sql"))}


FUNCTION = re.compile(r"^\s*CREATE (?:OR REPLACE )?FUNCTION\s+([\w.]+)\s*\(", re.M | re.I)


def last_definitions():
    """Function name -> the migration whose definition of it is the one in force (the last one applied)."""
    return {name.lower(): s for s, p in migrations().items() for name in FUNCTION.findall(p.read_text())}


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


def statements(text):
    """(first line number, lines) of each SQL statement with the comments above it."""
    out, cur, start, quoted = [], [], 1, False
    for n, line in enumerate(text.splitlines(), 1):
        if not cur and not line.strip():
            continue
        if not cur:
            start = n
        cur.append(line)
        if line.count("$$") % 2:
            quoted = not quoted
        if not quoted and re.sub(r"\s*--.*", "", line).endswith(";"):
            out.append((start, cur))
            cur = []
    return out


def section_of(rid):
    sec = rid.rsplit(".", 1)[0]
    return "G" if re.fullmatch(r"G[1-9]\d*", sec) else sec


def homes(all_areas):
    """section -> area name, code prefix -> area name"""
    sec = {s: a.name for a in all_areas for s in a.sections}
    pre = {re.match(CODE, c).group(1): a.name for a in all_areas for c in a.codes}
    return sec, pre


def cited(area, sec, pre):
    """Names of the areas whose rules, codes or schemas this one cites."""
    text, out = area.body(), set()
    for rid in re.findall(r"\b" + RULE_ID + r"\b", text):
        out.add(sec.get(section_of(rid)))
    for s in re.findall(r"\b([CFP]\d+)\b(?![.\-]\d)", text):
        out.add(sec.get(s))
    for p in re.findall(CODE, text):
        out.add(pre.get(p))
    for schema in re.findall(r"`(" + "|".join(PLUGINS) + r")\.[a-z_]+", text):
        out.add("features/" + PLUGINS[schema])
    return out - {None, area.name, "SHARED", "PLUGINS"}


# ---------------------------------------------------------------- CORE-API.md

def split_top(s):
    """Split on commas outside parentheses."""
    out, depth, cur = [], 0, ""
    for ch in s:
        depth += (ch == "(") - (ch == ")")
        if ch == "," and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    return [x.strip() for x in out + [cur] if x.strip()]


def balanced(text, start):
    """Text between the parenthesis at `start` and its match, and the position after it."""
    depth = 0
    for i in range(start, len(text)):
        depth += (text[i] == "(") - (text[i] == ")")
        if depth == 0:
            return text[start + 1:i], i + 1
    raise ValueError("unbalanced parenthesis")


def core_api():
    tables, types, funcs, grants, ids = {}, [], {}, defaultdict(list), defaultdict(list)
    for name, path in migrations().items():
        # C16.16: the grants and revocations of core functions, from every migration in order (a plugin's included)
        up = re.sub(r"--.*", "", path.read_text().split("-- migrate:down")[0])
        for m in re.finditer(r"(GRANT|REVOKE) EXECUTE ON FUNCTION\s+(.*?)\s+(?:TO|FROM)\s+(.*?);", up, re.S):
            roles = re.findall(r"\w+", m.group(3))
            for fn in re.findall(r"core\.(\w+)\(", m.group(2)):
                if m.group(1) == "GRANT":
                    grants[fn] += [r for r in roles if r not in grants[fn]]
                else:
                    grants[fn] = [r for r in grants[fn] if r not in roles]
        if not name.startswith("core_"):
            continue
        raw = path.read_text()
        if re.search(r"ALTER TABLE core\.\w+\s+(?:DROP|ALTER|RENAME) (?:COLUMN )", raw):
            sys.exit(f"{path.name}: column changes other than ADD COLUMN are not supported yet; extend core_api() in scripts/docs.py")
        for m in re.finditer(r"((?:^-- .*\n)*)^(?:CREATE (?:OR REPLACE )?|GRANT EXECUTE ON )FUNCTION\s+core\.(\w+)", raw, re.M):
            for line in m.group(1).splitlines():
                tag = re.match(r"-- (" + RULE_ID + r"(?: GUARD)?(?:, " + RULE_ID + r"(?: GUARD)?)*)$", line)
                for rid in re.findall(RULE_ID, tag.group(1)) if tag else []:
                    if rid not in ids[m.group(2)] and not rid.startswith("R."):
                        ids[m.group(2)].append(rid)
        text = re.sub(r"--.*", "", raw)
        for m in re.finditer(r"CREATE TYPE core\.(\w+) AS ENUM\s*\((.*?)\)", text, re.S):
            types.append(f"- `core.{m.group(1)}`: " + ", ".join(re.findall(r"'([^']*)'", m.group(2))))
        for m in re.finditer(r"CREATE TABLE core\.(\w+) \(", text):
            if m.group(1) in PRIVATE_TABLES:
                continue
            cols = []
            for item in split_top(balanced(text, m.end() - 1)[0]):
                item = re.sub(r"\s+", " ", item)
                if re.match(r"(CHECK|UNIQUE|PRIMARY|FOREIGN|EXCLUDE|CONSTRAINT)\b", item):
                    continue
                c = re.match(r"(\w+) ([\w.]+(?:\([\d,]+\))?)", item)
                if c.group(1).endswith("_hash"):
                    continue
                ref = re.search(r"REFERENCES core\.(\w+)", item)
                null = "" if re.search(r"NOT NULL|PRIMARY KEY", item) else "?"
                cols.append(c.group(1) + null + " " + c.group(2) + (f" → {ref.group(1)}" if ref else ""))
            tables[m.group(1)] = cols
        for m in re.finditer(r"ALTER TABLE core\.(\w+) ADD COLUMN (\w+) ([\w.]+(?:\([\d,]+\))?)([^;]*);", text):
            if m.group(1) in tables:
                null = "" if "NOT NULL" in m.group(4) else "?"
                ref = re.search(r"REFERENCES core\.(\w+)", m.group(4))
                tables[m.group(1)].append(m.group(2) + null + " " + m.group(3) + (f" → {ref.group(1)}" if ref else ""))
        for m in re.finditer(r"CREATE (?:OR REPLACE )?FUNCTION core\.(\w+)\(", text):
            args, end = balanced(text, m.end() - 1)
            rest = text[end:end + 600]
            outs = [a[4:] for a in split_top(args) if a.startswith("OUT ")]
            args = ", ".join(re.sub(r"\s+", " ", a) for a in split_top(args) if not a.startswith("OUT "))
            r = re.match(r"\s*RETURNS\s+TABLE\s*\(", rest)
            if outs:
                ret = "(" + ", ".join(outs) + ")"
            elif r:
                ret = "rows (" + re.sub(r"\s+", " ", balanced(rest, r.end() - 1)[0]).strip() + ")"
            else:
                ret = re.sub(r"\s+", " ", re.match(r"\s*RETURNS\s+(.*?)\s+LANGUAGE", rest, re.S).group(1))
            funcs[m.group(1)] = (args, ret)

    def line(fn, roles):
        args, ret = funcs[fn]
        tag = " · " + ", ".join(ids[fn]) if ids[fn] else ""
        return f"- `core.{fn}({args})` → `{ret}` · {', '.join(roles)}{tag}"

    plugin_roles = ["sync_" + p for p in PLUGINS]
    users = ["anon", "accountant", "finance_manager", "auditor", "sysadmin", "sync_ops"]
    by_plugin, by_user = [], []
    for fn in funcs:
        if fn == "check_request" or fn == "content_disposition":
            continue
        pl = [r for r in grants[fn] if r in plugin_roles]
        us = [r for r in grants[fn] if r in users]
        if pl:
            by_plugin.append(line(fn, ["every plugin"] if len(pl) == len(plugin_roles) else pl))
        if us and fn != "ice_ok":
            by_user.append(line(fn, us))
    out = ["# Core API", "",
           "Generated by `python3 scripts/docs.py api` from `db/migrations/`. Do not edit.",
           "What code outside core can call and read. The rule ids after a function hold its behaviour.", "",
           "## Functions plugins call", "", *by_plugin, "",
           "## Functions users call (`POST /api/rpc/<name>`)", "",
           "A plugin gets the stud 2 ones by a grant in its own migration (C16.16).", "", *by_user, "",
           "## Types", "", *types, "",
           "## Tables", "",
           "Read only for plugins (C16.2). `?` = may be null; `→` = foreign key.", "",
           *[f"- `core.{t}`: " + ", ".join(c) for t, c in tables.items()], ""]
    return "\n".join(out)


# ---------------------------------------------------------------- check

def check():
    all_areas = areas()
    sec_home, pre_home = homes(all_areas)
    migs = {n: p.read_text() for n, p in migrations().items()}
    index = (BUILD / "INDEX.md").read_text()

    # 1. Rules: one home, under their own section, in order, no id missing.
    defs, by_sec = {}, defaultdict(list)
    for a in all_areas:
        current = None
        for n, l in enumerate(a.lines, 1):
            h = re.match(r"## (.*)$", l)
            if h:
                s = re.match(r"([A-Z]\d*) ", h.group(1))
                current = s.group(1) if s else h.group(1)
            m = re.match(r"- (" + RULE_ID + r"): (.*)$", l)
            if not m:
                continue
            rid = m.group(1)
            if rid in defs:
                fail(f"{a.name}:{n}: rule {rid} already defined in {defs[rid][0]}")
            if section_of(rid) != current:
                fail(f"{a.name}:{n}: rule {rid} sits under section {current}")
            defs[rid] = (a.name, m.group(2))
            sec, num = rid.rsplit(".", 1)
            by_sec[sec].append(int(num))
    for s in sec_home:
        if sum(a.sections.count(s) for a in all_areas) != 1:
            fail(f"section {s} appears more than once")
    for sec, nums in by_sec.items():
        if nums != list(range(1, len(nums) + 1)):
            fail(f"rules of {sec} are not numbered 1..{len(nums)} in order")
    if len(defs) != RULE_COUNT:
        fail(f"{len(defs)} rules, expected {RULE_COUNT}")

    # 2. Tests: in the file of their section, numbered 1..n.
    tests = defaultdict(list)
    for a in all_areas:
        for tid in a.tests:
            sec, num = tid.rsplit("-", 1)
            tests[sec].append(int(num))
            if sec_home.get("G" if sec.startswith("G") else sec) != a.name:  # G1 to G10 share the heading G
                fail(f"{a.name}: test {tid} belongs to {sec_home.get(sec)}")
    for sec, nums in tests.items():
        if nums != list(range(1, len(nums) + 1)):
            fail(f"tests of {sec} are not numbered 1..{len(nums)} in order")
    total = sum(len(v) for v in tests.values())
    if total != TEST_COUNT:
        fail(f"{total} tests, expected {TEST_COUNT}")

    # 3. Error codes: defined once, one file per prefix.
    codes = [c for a in all_areas for c in a.codes]
    if len(codes) != len(set(codes)):
        fail("duplicate error code")
    for a in all_areas:
        for c in a.codes:
            if pre_home[re.match(CODE, c).group(1)] != a.name:
                fail(f"{a.name}: {c} belongs to {pre_home[re.match(CODE, c).group(1)]}")
    if len(codes) != CODE_COUNT:
        fail(f"{len(codes)} error codes, expected {CODE_COUNT}")

    # 4. Every id and code cited exists.
    tagged = set()
    cites = [(a.name, n, l) for a in all_areas for n, l in enumerate(a.lines, 1)]
    cites += [("STACK", n, l) for n, l in enumerate((BUILD / "STACK.md").read_text().splitlines(), 1)]
    for name, text in migs.items():
        for n, c in sql_comments(text):
            cites.append((name, n, c))
            tagged |= set(re.findall(r"\b" + RULE_ID + r"\b", c)) if re.match(RULE_ID, c) else set()
            if re.match(RULE_ID + r": ", c):
                fail(f"{name}:{n}: rule text in SQL; keep the id only")
            for rid in re.findall(r"(" + RULE_ID + r")(?! GUARD)(?=, |$)", c) if re.match(RULE_ID, c) else []:
                if rid in GUARDED and "(" not in c:
                    fail(f"{name}:{n}: {rid} needs the mark GUARD")
        for code in set(m.group(0) for m in re.finditer(CODE, text)) - set(codes):
            fail(f"{name}: undefined error code {code}")
    for name, n, l in cites:
        for rid in re.findall(r"\b" + RULE_ID + r"\b", l):
            if rid not in defs:
                fail(f"{name}:{n}: reference to undefined rule {rid}")
        for m in re.finditer(CODE, l):
            if m.group(0) not in codes:
                fail(f"{name}:{n}: undefined error code {m.group(0)}")

    # 5. GUARD tags.
    guarded = {rid for rid, (_, text) in defs.items() if "GUARD:" in text}
    if guarded != GUARDED:
        fail(f"GUARD on {sorted(guarded - GUARDED)}, missing on {sorted(GUARDED - guarded)}")

    # 6. Headers: Touches names every file cited; SQL names migrations that exist; each core migration has a home.
    names, homed = {a.name for a in all_areas}, set()
    for a in all_areas:
        missing = cited(a, sec_home, pre_home) - set(a.touches)
        if missing and a.name not in ("SHARED", "PLUGINS"):
            fail(f"{a.name}: Touches lacks {', '.join(sorted(missing))}")
        for t in a.touches:
            if t not in names:
                fail(f"{a.name}: Touches names {t}.md, which does not exist")
        for s in a.sql:
            homed.add(s)
            if s not in migs:
                fail(f"{a.name}: SQL names {s}, which does not exist")
        m = re.search(r"^- `" + re.escape(a.name) + r"\.md` \(([^)]*)\)", index, re.M)
        if not m:
            fail(f"INDEX.md does not list {a.name}.md")
        elif m.group(1).split(", ") != a.sections:
            fail(f"INDEX.md: {a.name}.md holds {', '.join(a.sections)}")
    for n in sorted(set(migs) - homed):
        fail(f"migration {n} is in no file's SQL line")

    # 7. No history or human-only references.
    for a in all_areas:
        for n, l in enumerate(a.lines, 1):
            for pat in BANNED:
                if re.search(pat, l):
                    fail(f"{a.name}:{n}: banned text '{re.search(pat, l).group(0)}'")
    for name, text in migs.items():
        for n, c in sql_comments(text):
            for pat in BANNED:
                if re.search(pat, c):
                    fail(f"{name}:{n}: banned text '{re.search(pat, c).group(0)}'")

    # 8. CORE-API.md is current.
    if not API.exists() or API.read_text() != core_api():
        fail("CORE-API.md is stale: run python3 scripts/docs.py api")

    # 9. The review plan covers every file, and every link between two files.
    check_plan(all_areas)

    print(f"{len(defs)} rules ({len(tagged)} named in SQL), {total} tests, {len(codes)} error codes, {len(all_areas)} files")
    for e in errors:
        print("FAIL", e)
    print("ok" if not errors else f"{len(errors)} failure(s)")
    return 1 if errors else 0


def check_plan(all_areas):
    if not PLAN.exists():
        fail("REVIEW-PLAN.md is missing")
        return
    parts = plan()
    short = {a.name.split("/")[-1].lower(): a.name for a in all_areas}
    seen, ids = set(), set()
    for p in parts:
        if p["id"] in ids:
            fail(f"REVIEW-PLAN.md: part {p['id']} appears twice")
        ids.add(p["id"])
        if p["status"] not in STATUSES:
            fail(f"REVIEW-PLAN.md: part {p['id']} needs a Status: {', '.join(STATUSES)}")
        if not p["verify"]:
            fail(f"REVIEW-PLAN.md: part {p['id']} has no Verify sentence")
        if not p["areas"]:
            fail(f"REVIEW-PLAN.md: part {p['id']} has no Areas line")
        for w in p["areas"]:
            if w.lower() not in short:
                fail(f"REVIEW-PLAN.md: part {p['id']} names unknown file {w}")
        names = {short[w.lower()] for w in p["areas"] if w.lower() in short}
        p["names"] = names
        if len(names) == 1:
            seen |= names
        own_sql = {s for a in all_areas if a.name in names for s in a.sql}
        for s in p["sql"] if isinstance(p["sql"], list) else []:
            if s not in own_sql:
                fail(f"REVIEW-PLAN.md: part {p['id']} names migration {s}, not one of its areas")
    for a in all_areas:
        if a.name not in seen:
            fail(f"REVIEW-PLAN.md: {a.name} has no part of its own")
        held = {s for p in parts if p.get("names") == {a.name}
                for s in (a.sql if p["sql"] is True else p["sql"] or [])}
        for s in a.sql:
            if any(p.get("names") == {a.name} and p["sql"] is not False for p in parts) and s not in held:
                fail(f"REVIEW-PLAN.md: migration {s} is in no part of {a.name}")
    for a in all_areas:
        if a.name == "platform/tests-ci":
            continue  # its Touches line lists every file whose tests it cites
        for t in a.touches:
            if not any({a.name, t} <= p["names"] for p in parts if "names" in p):
                fail(f"REVIEW-PLAN.md: no part holds {a.name} and {t} together")
    for p in parts:
        if p.get("names") and not errors:
            size = len(part_text(p)) // 4
            if size > MAX_PART_TOKENS:
                fail(f"REVIEW-PLAN.md: part {p['id']} is about {size:,} tokens; the limit is {MAX_PART_TOKENS:,}")


# ---------------------------------------------------------------- pack

def pack(wanted, review, focus=None, with_sql=True):
    """Return the text to paste. `focus` is one sentence added to the review questions."""
    all_areas = areas()
    by_name = {a.name: a for a in all_areas}
    short = {a.name.split("/")[-1].lower(): a for a in all_areas}
    chosen = []
    for w in wanted:
        a = by_name.get(w) or short.get(w.lower())
        if not a:
            sys.exit(f"no file named {w}; try: {', '.join(sorted(short))}")
        chosen.append(a)
    parts = [by_name["SHARED"]]
    if any(a.name.startswith("features/") or a.name == "PLUGINS" for a in chosen):
        parts.append(by_name["PLUGINS"])
    parts += [a for a in chosen if a not in parts]
    out = []
    if review:
        text = (BUILD / "REVIEW.md").read_text()
        title = "Areas together" if len(chosen) > 1 else "One area" if chosen[0].sql else "Rules only"
        prompt = re.search(r"^## " + title + r"\n+(.*?)(?=^## |\Z)", text, re.M | re.S).group(1).strip()
        out.append(prompt.replace("<area>", ", ".join(a.name for a in chosen)))
        if not with_sql:
            out[-1] = out[-1].replace(" SQL is included where it exists.", " The SQL is left out; the functions the core offers are in CORE-API.md.")
        if focus:
            out[-1] += f"\n\nWhat matters most in this review: {focus}"
    out += [f"===== docs/build/{a.name}.md =====\n\n{a.text.strip()}" for a in parts]

    # Rules and codes the chosen files cite, whose text is in a file not included here.
    have = "\n".join(a.text for a in parts)
    rules = {rid: (a.name, t) for a in all_areas for rid, t in a.rules}
    codes = {m.group(1): m.group(0) for a in all_areas
             for m in re.finditer(r"^- (SYNC-[A-Z]+-\d+) · .*$", a.text, re.M)}
    sql = [(s, migrations()[s]) for a in chosen for s in a.sql
           if with_sql is True or not review or s in with_sql] if with_sql or not review else []
    mine = {s for a in chosen for s in a.sql}
    text = "\n".join(a.text for a in chosen) + ("\n".join(p.read_text() for _, p in sql) if review else "")
    key = lambda r: (re.sub(r"\d", "", r), [int(x) for x in re.findall(r"\d+", r)])
    extra = [f"- {r}: {rules[r][1]}" for r in sorted(set(re.findall(r"\b" + RULE_ID + r"\b", text)), key=key)
             if r in rules and f"- {r}: " not in have]
    extra += [codes[c] for c in sorted(set(m.group(0) for m in re.finditer(CODE, text)))
              if c in codes and f"- {c} · " not in have]
    if extra:
        out.append("===== cited from other files =====\n\n" + "\n".join(extra))
    if any(a.name.startswith("features/") for a in chosen) or not sql:
        out.append(f"===== docs/build/CORE-API.md =====\n\n{API.read_text().strip()}")
    for s, p in sql if review else []:
        # Numbered, so that a finding can name a line.
        body = "\n".join(f"{n:4} {l}" for n, l in enumerate(p.read_text().splitlines(), 1))
        out.append(f"===== db/migrations/{p.name} =====\n\n{body}")
    if review and with_sql:
        # Statements of other migrations that enforce a rule of the chosen files.
        own = {rid for a in chosen if a.name != "SHARED" for rid, _ in a.rules}
        last = last_definitions()
        for s, p in migrations().items():
            if s in mine:  # its own, here or in another part of the same area
                continue
            hits = [(n, ls) for n, ls in statements(p.read_text())
                    if any(re.match(RULE_ID, c) and own & set(re.findall(RULE_ID, c))
                           for _, c in sql_comments("\n".join(ls)))
                    # a function a later migration defines again is shown in that version only
                    and all(last.get(f.lower()) == s for f in FUNCTION.findall("\n".join(ls)))]
            if hits:
                body = "\n\n".join("\n".join(f"{i:4} {l}" for i, l in enumerate(ls, n)) for n, ls in hits)
                out.append(f"===== db/migrations/{p.name} (extract) =====\n\n{body}")
    return "\n\n\n".join(out)


# ---------------------------------------------------------------- review plan

def plan():
    """Parse REVIEW-PLAN.md: a list of {group, id, status, areas, sql, verify}."""
    parts, group, cur = [], "", None
    for l in PLAN.read_text().splitlines():
        if l.startswith("## "):
            group = l[3:].strip()
        elif l.startswith("### "):
            cur = {"group": group, "id": l[4:].strip(), "status": "", "areas": [], "sql": True, "verify": ""}
            parts.append(cur)
        elif cur and l.startswith("Status: "):
            cur["status"] = l[8:].strip()
        elif cur and l.startswith("Areas: "):
            cur["areas"] = [x.strip() for x in l[7:].split(",")]
        elif cur and l.startswith("SQL: "):
            v = l[5:].strip()
            # `no`, or the migrations of its areas this part holds (the others go to another part of the same area)
            cur["sql"] = False if v == "no" else [x.strip(" `") for x in v.split(",")]
        elif cur and l.startswith("Verify: "):
            cur["verify"] = l[8:].strip()
    return parts


def part_text(part):
    return pack(part["areas"], True, part["verify"], part["sql"])


def review(names):
    parts = plan()
    by_id = {p["id"]: p for p in parts}
    if not names:
        for p in parts:
            if p["status"] != "next":
                continue
            print(f"\n{p['id']}  ({', '.join(p['areas'])})")
            print(f"  python3 scripts/docs.py review {p['id']} | pbcopy")
            print(f"  {p['verify']}")
        for status in STATUSES[1:]:
            print(f"\n{status}: {', '.join(p['id'] for p in parts if p['status'] == status)}")
        return 0
    if names[0] not in by_id:
        sys.exit(f"no part named {names[0]}; run: python3 scripts/docs.py review")
    result = part_text(by_id[names[0]])
    print(result)
    print(f"about {len(result) // 4:,} tokens", file=sys.stderr)
    return 0


def main(argv):
    if argv == ["check"]:
        return check()
    if argv == ["api"]:
        API.write_text(core_api())
        print("wrote docs/build/CORE-API.md")
        return 0
    if len(argv) >= 2 and argv[0] == "pack":
        names = [a for a in argv[1:] if a != "--review"]
        if names:
            result = pack(names, "--review" in argv)
            print(result)
            print(f"about {len(result) // 4:,} tokens", file=sys.stderr)
            return 0
    if argv and argv[0] == "review" and len(argv) <= 2:
        return review(argv[1:])
    print(__doc__.strip())
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
