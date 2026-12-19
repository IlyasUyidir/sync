#!/usr/bin/env python3
"""Tools for the frontend's identity with the mockup (docs/build/platform/frontend.md, P7 and P9).

  python3 scripts/ui.py golden     take design/Sync.html apart into design/golden/, then apply design/patches.json
  python3 scripts/ui.py font       copy the mockup's Archivo font and its licence into web/public/fonts/
  python3 scripts/ui.py tokens     print the tokens.css both golden files need (to start or refresh web/src/core/tokens.css)
  python3 scripts/ui.py check      tokens.css against the golden, literal values in web/src, the font file; exit 1 on a failure
"""
import base64
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MOCKUP = ROOT / "design/Sync.html"
SOURCE = ROOT / "design/SOURCE"
PATCHES = ROOT / "design/patches.json"
GOLDEN = ROOT / "design/golden"
WEB = ROOT / "web"
TOKENS = WEB / "src/core/tokens.css"
FONTS = WEB / "public/fonts"
BUILD = ROOT / "docs/build"

RULE_ID = re.compile(r"^(?:G\d+|N|R|C\d+|P\d+|F\d+)\.\d+$")


class UIError(Exception):
    pass


# ---------------------------------------------------------------- the mockup

def mockup_text():
    raw = MOCKUP.read_bytes()
    want = SOURCE.read_text().split()[0]
    # P7.1 GUARD
    if hashlib.sha256(raw).hexdigest() != want:
        raise UIError("design/Sync.html does not match design/SOURCE: the mockup is never edited (P7.1)")
    return raw.decode("utf-8")


def script_block(html, block_id):
    m = re.search(r'<script type="application/octet-stream" id="%s">(.*?)</script>' % re.escape(block_id), html, re.S)
    if not m:
        raise UIError(f"the mockup has no script block {block_id}")
    return m.group(1).strip()


def screens_html(outer):
    """The seven screens: a base64 HTML document inside the sign-in page (P7.3)."""
    return base64.b64decode(script_block(outer, "demo")).decode("utf-8")


def font_bytes(html):
    m = re.search(r"data:font/woff2;base64,([A-Za-z0-9+/=]+)'", html)
    if not m:
        raise UIError("the mockup embeds no woff2 font")
    return base64.b64decode(m.group(1))


def font_licence(outer):
    m = re.search(r"<!--\s*(Copyright .*?)-->", outer, re.S)
    if not m or "SIL OPEN FONT LICENSE" not in m.group(1):
        raise UIError("the mockup carries no OFL licence for its font")
    return m.group(1).rstrip() + "\n"


# ---------------------------------------------------------------- patches (P7.4, P7.5)

ADDITIONS = {  # P7.5: the only additions, each with the rule that allows it
    "demo-badge": "G3.6",
    "tva-link": "F1.6",
    "mask": "P7.9",
    "reduced-motion": "P7.10",
    "chart": "P7.6",
}
CHART_ATTRS = ("d", "cx", "cy", "points")
CHART_VALUE = re.compile(r"[MLHVZmlhvz0-9 .,-]*")
_N = r"-?\d+(?:\.\d+)?"
CHART_GRAMMAR = {  # P7.5: a move, then at least one straight segment; a circle at a number
    "d": re.compile(rf"M\s*{_N}[\s,]+{_N}(?:\s*(?:[LlMm]\s*{_N}[\s,]+{_N}|[HhVv]\s*{_N}))+(?:\s*[Zz])?"),
    "points": re.compile(rf"{_N}[\s,]+{_N}(?:\s+{_N}[\s,]+{_N})+"),
    "cx": re.compile(_N), "cy": re.compile(_N),
}
ADDITIONS_DIR = ROOT / "design/additions"
CONTENT_ATTRS = ("title", "aria-label", "alt", "placeholder")
# Bound to the template's structure or its handlers, not to the look. An href is code: it decides where a link goes (P7.4).
DATA_ATTRS = CONTENT_ATTRS + ("list", "value", "data-key", "hint-placeholder-val")
COLOUR = re.compile(r"#[0-9A-Fa-f]{3,8}\b|\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(", re.I)
UNIT = re.compile(r"\d(?:px|em|rem|%|s|ms|deg|turn|rad|grad|fr|vh|vw|vmin|vmax|dvh|svh|lvh|cqw|cqh|cqi|cqb|cqmin|cqmax|cm|mm|"
                  r"in|pt|pc|ch|ex|lh)\b", re.I)
JS_STRING = re.compile(r"'(?:\\.|[^'\\\n])*'|\"(?:\\.|[^\"\\\n])*\"|`(?:\\.|[^`\\])*`")
CSS_KEYWORDS = {"inherit", "initial", "unset", "revert", "revert-layer", "currentcolor", "transparent"}
REAL_CLOCK = {"when"}  # G3.4: the template keys whose values follow the real clock, the only ones P7.9 masks
REDUCED = re.compile(r"@media\s*\(\s*prefers-reduced-motion\s*:\s*reduce\s*\)\s*\{")
NUMBER = re.compile(r"\d+(?:\.\d+)?")
WORD = re.compile(r"[A-Za-z_$][\w$]*")


def rule_ids():
    ids = set()
    for p in BUILD.rglob("*.md"):
        ids.update(re.findall(r"^- ((?:G\d+|N|R|C\d+|P\d+|F\d+)\.\d+): ", p.read_text(), re.M))
    return ids


def strip_reduced(css):
    """CSS without its prefers-reduced-motion rules."""
    out, pos = [], 0
    for m in REDUCED.finditer(css):
        if m.start() < pos:
            continue
        depth, i = 1, m.end()
        while i < len(css) and depth:
            depth += {"{": 1, "}": -1}.get(css[i], 0)
            i += 1
        out.append(css[pos:m.start()])
        pos = i
    return "".join(out) + css[pos:]


def style_keys(html):
    """Keys a template binds into markup other than text and content attributes: their literals set the look."""
    keys = set()
    for tag in re.findall(r"<[^>]*\{\{[^>]*>", html):
        for name, value in re.findall(r'([\w:-]+)="([^"]*)"', tag):
            if name not in DATA_ATTRS and not name.lower().startswith("on"):
                keys.update(re.findall(r"\{\{(?:[\w$]+\.)*(\w+)\}\}", value))
    return keys


def block_end(src, open_at):
    """Index just past the bracket that closes the one at `open_at`."""
    depth, i = 0, open_at
    while i < len(src):
        depth += {"{": 1, "}": -1}.get(src[i], 0)
        i += 1
        if depth == 0:
            break
    return i


def css_like(lit, classes=frozenset()):
    """A literal that sets a look: a colour, a length or time, a declaration, or the golden's own class names."""
    body = lit[1:-1]
    if COLOUR.search(body) or UNIT.search(body) or re.search(r"[a-z-]+\s*:\s*[^;:]+;", body):
        return True
    words = body.split()
    return bool(words) and (any(w.lower() in NAMED_COLOURS | CSS_KEYWORDS for w in words)
                            or all(w in classes for w in words))


def class_names(html):
    return frozenset(re.findall(r"\.([A-Za-z_][\w-]*)", " ".join(css_texts(html))))


def code_strings(src):
    """String values the script uses as code: compared (`===`, `case`), used as an index (`X["home"]`), or a name the
    script also writes bare, in lower case (`'drafts'` where `done.drafts` or `{ drafts: … }` exists; initials such as
    `'S'` stay data). Every literal of such a value
    is code, so a default (`|| 'ALL'`) cannot drift from the comparisons it feeds."""
    src = re.sub(r"/\*.*?\*/|(?<![:\w'\"])//[^\n]*", "", src, flags=re.S)
    names = set(WORD.findall(JS_STRING.sub(" ", src)))
    out = set()
    for m in JS_STRING.finditer(src):
        body, before, after = m.group(0)[1:-1], src[max(0, m.start() - 40):m.start()].rstrip(), src[m.end():m.end() + 40].lstrip()
        if (re.search(r"(?:[!=]==?|\bcase)$", before) or re.match(r"[!=]==?", after)
                or (before.endswith("[") and re.search(r"[\w$\])]$", before[:-1].rstrip()) and after.startswith("]"))
                or (re.fullmatch(r"[a-z][a-z0-9_]{2,}", body) and body in names)):
            out.add(body)
    return out


def js_shape(src, locked_keys, classes=frozenset(), row=False, code=None):
    """The script with its data abstracted: string literals become placeholders, except the per-screen CSS (STYLES),
    the literals of keys bound into markup, and any literal that reads as CSS. A number is code (a delay, an index),
    except inside a row of sample data (`row`)."""
    out, i, n = [], 0, len(src)
    depth, lock_depth, prev = 0, None, ""
    code = code_strings(src) if code is None else code
    m = re.search(r"const STYLES = \{", src)
    styles = (m.start(), block_end(src, m.end() - 1)) if m else (-1, -1)
    while i < n:
        ch = src[i]
        if i == styles[0]:
            out.append(src[styles[0]:styles[1]])
            i = styles[1]
            continue
        if src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
            continue
        if src.startswith("/*", i):
            j = src.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if ch in "'\"`":
            j = i + 1
            while j < n and src[j] != ch:
                j += 2 if src[j] == "\\" else 1
            lit = src[i:j + 1]
            out.append(lit if lock_depth is not None or css_like(lit, classes) or lit[1:-1] in code else "'·'")
            i, prev = j + 1, "lit"
            continue
        if ch == "/" and prev in ("", "(", ",", "=", ":", "[", "!", "&", "|", "?", "{", "}", ";", "return"):
            j = i + 1
            while j < n and src[j] not in "/\n":
                j += 2 if src[j] == "\\" else 1
            out.append(src[i:j + 1])
            i, prev = j + 1, "lit"
            continue
        w = WORD.match(src, i)
        if w:
            word = w.group(0)
            if lock_depth is None and word in locked_keys and re.match(r"\s*:(?!:)", src[w.end():w.end() + 20]):
                lock_depth = depth
            out.append(word)
            i, prev = w.end(), word
            continue
        d = NUMBER.match(src, i)
        if d:
            out.append("#" if row and lock_depth is None else d.group(0))
            i, prev = d.end(), "lit"
            continue
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
            if lock_depth is not None and depth < lock_depth:
                lock_depth = None
        elif ch in ",;" and lock_depth is not None and depth == lock_depth:
            lock_depth = None
        if not ch.isspace():
            out.append(ch)
            prev = ch
        i += 1
    return " ".join(out)


def tags_of(segment, chart=False):
    attrs = "|".join(CONTENT_ATTRS)
    tags = [re.sub(r'(?<![\w-])(%s)="[^"]*"' % attrs, r"\1=·", t) for t in re.findall(r"<[^>]*>", segment)]
    if chart:
        pat = re.compile(r'(?<![\w-])(%s)="([^"]*)"' % "|".join(CHART_ATTRS))
        tags = [pat.sub(lambda m: f"{m.group(1)}=·" if CHART_VALUE.fullmatch(m.group(2)) else m.group(0), t) for t in tags]
    return "".join(tags)


def fingerprint(html, chart=False):
    """What a content patch may not change (P7.4): tags and their attributes (not the content attributes), CSS,
    and the script's code."""
    keys, classes = style_keys(html), class_names(html)
    parts, pos = [], 0
    for m in re.finditer(r"(<script\b[^>]*>)(.*?)</script>|(<style\b[^>]*>)(.*?)</style>", html, re.S):
        parts.append(tags_of(html[pos:m.start()], chart))
        if m.group(1):
            raw = "application/octet-stream" in m.group(1)
            parts.append(m.group(1) + (m.group(2) if raw else js_shape(m.group(2), keys, classes)))
        else:
            parts.append(m.group(3) + m.group(4))
        pos = m.end()
    parts.append(tags_of(html[pos:], chart))
    return "\n".join(parts)


def array_items(array):
    """The top-level elements of one JS array literal that is the whole of `array`; quotes are read as quotes.
    Refuses a comment, a hole, a template string and anything after the closing bracket."""
    if not array.startswith("["):
        raise UIError("a list patch replaces one JS array literal by another")
    items, depth, start, i, quote = [], 0, 1, 0, None
    while i < len(array):
        ch = array[i]
        if quote:
            if ch == "\\":
                i += 1
            elif ch == quote:
                quote = None
            elif ch == "\n":
                raise UIError("a list row breaks a string across lines")
        elif ch in "'\"":
            quote = ch
        elif ch == "`" or array.startswith("//", i) or array.startswith("/*", i):
            raise UIError("a list holds data only: no comment or template string")
        elif ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
            if depth == 0:
                if i != len(array) - 1 or ch != "]":
                    raise UIError("a list patch replaces one JS array literal by another")
                items.append(array[start:i])
                break
        elif ch == "," and depth == 1:
            items.append(array[start:i])
            start = i + 1
        i += 1
    else:
        raise UIError("a list patch replaces one JS array literal by another")
    items = [x.strip() for x in items]
    if items and not items[-1]:
        items.pop()  # a trailing comma
    if any(not x for x in items):
        raise UIError("a list has a hole")
    return items


def in_script(html, at):
    m = None
    for m in re.finditer(r"<script\b[^>]*>", html[:at]):
        pass
    return bool(m) and "application/octet-stream" not in m.group(0) and html.find("</script>", m.end()) > at


def check_list(text, at, old, new):
    """P7.4: a list of the script's sample data, replaced as a whole by rows each shaped like one of its rows."""
    rows, items = array_items(old), array_items(new)
    kept = {m.group(0) for m in JS_STRING.finditer(old)}
    for m in JS_STRING.finditer(new):  # each new string of the rows is content (P7.4); a row's own colours stay legal
        if m.group(0) not in kept:
            check_content(m.group(0)[1:-1], m.group(0)[1:-1])
    if not in_script(text, at) or re.search(r"const STYLES = \{", text[:at]) and at < block_end(text, text.index("const STYLES = {") + 15):
        raise UIError("a list patch is a list of the screens' script")
    # an array literal starts where a value starts; after a name or a bracket, `[` reads a property
    if not re.search(r"(?:[=:(,\[?]|\breturn)\s*$", text[:at]):
        raise UIError("a list patch replaces an array literal, not a property access")
    keys, classes = style_keys(text), class_names(text)
    script = text[text.rfind("<script", 0, at):text.find("</script>", at)]
    code = code_strings(script)
    shapes = {js_shape(x, keys, classes=classes, row=True, code=code) for x in rows}
    if not items:
        raise UIError("a list keeps at least one row")
    for x in items:
        if js_shape(x, keys, classes=classes, row=True, code=code) not in shapes:
            raise UIError(f"row {x[:40]!r} has the shape of none of the list's rows")
    # rows that carry keys of the code (a screen's tabs, steps) keep them, each in its place
    key_rows = lambda xs: [tuple(m.group(0)[1:-1] for m in JS_STRING.finditer(x) if m.group(0)[1:-1] in code) for x in xs]
    if any(key_rows(rows)) and key_rows(items) != key_rows(rows):
        raise UIError("a list whose rows carry the script's keys keeps each key in its row")


def inside_tag(text, at):
    return text.rfind("<", 0, at) > text.rfind(">", 0, at)


def check_content(old, new):
    """P7.4: early, readable refusals; the fingerprint decides."""
    for side in (old, new):
        if re.search(r"[<>]", side):
            raise UIError("holds markup")
        if re.search(r"(?<![\w-])style\s*=", side):
            raise UIError("holds a style attribute")
        bare = side.strip().strip("'\"").strip().lower()
        if COLOUR.search(side) or UNIT.search(side) or bare in NAMED_COLOURS | CSS_KEYWORDS:
            raise UIError("holds a colour or a CSS length or time")


def changed_span(before, after):
    """Where `after` differs from `before`: [start, end) in `before`, and the matching end in `after`."""
    start = 0
    while start < min(len(before), len(after)) and before[start] == after[start]:
        start += 1
    tail = 0
    while tail < min(len(before), len(after)) - start and before[-1 - tail] == after[-1 - tail]:
        tail += 1
    return start, len(before) - tail, len(after) - tail


def in_css(html, at):
    """Whether `at` is inside a style element or the per-screen CSS of the script."""
    o, c = html.rfind("<style", 0, at), html.rfind("</style>", 0, at)
    if o > c and html.find("</style>", at) >= 0:
        return True
    m = re.search(r"const STYLES = \{", html)
    return bool(m) and m.start() < at < block_end(html, m.end() - 1)


def check_addition(kind, before, after, at):
    """P7.5: what each kind of addition may change; `at` is where the patch wrote in `after`."""
    lo, hi, hi_after = changed_span(before, after)
    if kind == "mask":
        k = after.find(" data-mask", at)
        if k < 0 or after[:k] + after[k + len(" data-mask"):] != before or not inside_tag(after, k):
            raise UIError("a mask adds only data-mask, inside one tag")
        # P7.9: the masked element holds one real-clock value alone
        body = re.match(r"[^>]*>([^<]*)</", after[k:])
        value = body and re.fullmatch(r"\{\{(?:[\w$]+\.)*(\w+)\}\}", body.group(1))
        if not value or value.group(1) not in REAL_CLOCK:
            raise UIError(f"a mask wraps one real-clock value alone ({', '.join(sorted(REAL_CLOCK))})")
    elif kind == "reduced-motion":
        if not in_css(before, lo) or strip_reduced(before) != strip_reduced(after):
            raise UIError("a reduced-motion fix changes only prefers-reduced-motion rules")
    elif kind == "chart":
        start = before.rfind("<svg", 0, lo)
        end = before.find("</svg>", lo)
        if (start < 0 or 'role="img"' not in before[start:before.find(">", start)] or end < hi
                or before.rfind("</svg>", 0, lo) > start or lo < before.find(">", start)):
            raise UIError("a chart patch stays inside one svg with role=\"img\"")
        drawn = re.findall(r'(?<![\w-])(d|points|cx|cy)="([^"]*)"', after[start:end + (hi_after - hi)])
        if fingerprint(before, chart=True) != fingerprint(after, chart=True) or any(
                not CHART_GRAMMAR[a].fullmatch(v.strip()) for a, v in drawn):
            raise UIError("a chart patch changes only the numbers of d, cx, cy and points (straight lines)")
    elif kind in ("demo-badge", "tva-link"):
        f = ADDITIONS_DIR / f"{kind}.html"
        if not f.exists():
            raise UIError(f"design/additions/{kind}.html does not exist yet: its look is approved first (P7.12)")
        markup = f.read_text().strip()
        k = after.find(markup, at)
        if (k < 0 or after[:k] + after[k + len(markup):] != before or inside_tag(after, k)
                or not before[:k].endswith(">") or not before[k:].startswith("<")):
            raise UIError(f"{kind} inserts exactly design/additions/{kind}.html, between tags")
    else:
        raise UIError(f"unknown addition {kind}")


def apply_patches(files, patches, known_rules=None):
    known_rules = rule_ids() if known_rules is None else known_rules
    out = dict(files)
    for n, p in enumerate(patches, 1):
        try:
            for key in ("file", "old", "new", "rule"):
                if not isinstance(p.get(key), str) or (key != "new" and not p[key]):
                    raise UIError(f"needs {key}")
            extra = set(p) - {"file", "in", "old", "new", "rule", "add", "list"}
            if extra:
                raise UIError(f"unknown keys {sorted(extra)}")
            if p["file"] not in out:
                raise UIError(f"no golden file {p['file']}")
            if not RULE_ID.match(p["rule"]) or p["rule"] not in known_rules:
                raise UIError(f"names no rule of docs/build/ ({p['rule']})")
            if p["old"] == p["new"]:
                raise UIError("changes nothing")
            if "add" in p:
                if ADDITIONS.get(p["add"]) != p["rule"]:
                    raise UIError(f"addition {p['add']} needs rule {ADDITIONS.get(p['add'])}")
            elif not p.get("list"):
                check_content(p["old"], p["new"])
            text = out[p["file"]]
            ctx = p.get("in", p["old"])
            if text.count(ctx) != 1:
                raise UIError(f"{'in' if 'in' in p else 'old'} occurs {text.count(ctx)} times, not once")
            if p["old"] not in ctx:
                raise UIError("old does not occur in its in")
            after = text.replace(ctx, ctx.replace(p["old"], p["new"]))
            at = text.index(ctx) + ctx.index(p["old"])
            if "add" in p:
                check_addition(p["add"], text, after, at)
            elif p.get("list"):
                base = text.index(ctx)
                for m in re.finditer(re.escape(p["old"]), ctx):
                    check_list(text, base + m.start(), p["old"], p["new"])
            elif fingerprint(after) != fingerprint(text):
                raise UIError("changes markup, an attribute other than content, CSS or the script's code (P7.4)")
            out[p["file"]] = after
        except UIError as e:
            raise UIError(f"patch {n} ({p.get('file')}: {p.get('old', '')[:40]!r}): {e}") from None
    return out


def build_golden():
    outer = mockup_text()
    files = {"app.html": screens_html(outer), "login.html": outer}
    patches = json.loads(PATCHES.read_text()) if PATCHES.exists() else []
    return apply_patches(files, patches)


def cmd_golden():
    files = build_golden()
    GOLDEN.mkdir(parents=True, exist_ok=True)
    for name, text in files.items():
        (GOLDEN / name).write_text(text, encoding="utf-8")
    print(f"design/golden: {', '.join(sorted(files))} ({len(json.loads(PATCHES.read_text()) if PATCHES.exists() else [])} patches)")


def cmd_font():
    outer = mockup_text()
    FONTS.mkdir(parents=True, exist_ok=True)
    (FONTS / "archivo.woff2").write_bytes(font_bytes(outer))
    (FONTS / "OFL.txt").write_text(font_licence(outer))
    print("web/public/fonts: archivo.woff2, OFL.txt")


# ---------------------------------------------------------------- tokens (P9.1, P9.2)

CATEGORIES = {  # token name prefix → what it holds
    "c": "colour", "fs": "font size", "fw": "font weight", "fx": "font width", "lh": "line height",
    "ls": "letter spacing", "r": "radius", "sh": "shadow", "gap": "gap", "t": "duration",
}
COLOUR_PROPS = {"color", "background", "background-color", "border", "border-top", "border-bottom", "border-left",
                "border-right", "border-color", "border-top-color", "border-bottom-color", "border-left-color",
                "border-right-color", "outline", "outline-color", "fill", "stroke", "text-shadow",
                "text-decoration-color", "caret-color", "background-image"}
SHADOW_PROPS = {"box-shadow"}
PLAIN = {"font-size": "fs", "font-weight": "fw", "font-stretch": "fx", "line-height": "lh",
         "letter-spacing": "ls", "border-radius": "r", "gap": "gap", "row-gap": "gap", "column-gap": "gap"}
TIME_PROPS = {"animation", "animation-duration", "animation-delay", "transition", "transition-duration",
              "transition-delay"}
COLOUR_FN = r"\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^)]*\)"
COLOUR_VALUE = re.compile(r"#[0-9A-Fa-f]{3,8}\b|(?i:" + COLOUR_FN + ")")
NAMED_COLOURS = set("""aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown
burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray
darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen darkslateblue
darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue firebrick floralwhite
forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory
khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen
lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray lightslategrey lightsteelblue lightyellow lime
limegreen linen magenta maroon mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen mediumslateblue
mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive
olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum
powderblue purple rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue
slateblue slategray slategrey snow springgreen steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke
yellow yellowgreen""".split())
NAMED = re.compile(r"(?<![\w-])(%s)(?![\w-])" % "|".join(sorted(NAMED_COLOURS, key=len, reverse=True)), re.I)
TIME_VALUE = re.compile(r"(?<![\w.-])(\d*\.?\d+)(ms|s)\b")
LENGTH_VALUE = re.compile(r"-?\d*\.?\d+(?:px|em|rem|%)?")
NAMES = {"#18181B": "ink", "#ECEBE7": "paper", "#FAFAF8": "card", "#4535A6": "violet", "#B33A0B": "orange",
         "#55534E": "muted", "#D6D4CE": "line"}


def num(v):
    f = float(v)
    return str(int(f)) if f == int(f) else repr(f).lstrip("0") if 0 < f < 1 else repr(f)


def norm_colour(v):
    v = v.strip()
    if v.startswith("#"):
        return v.upper()
    return re.sub(r"\s+", "", v).replace(",0.", ",.")


def norm(cat, v):
    v = v.strip()
    if cat == "c":
        return norm_colour(v)
    if cat == "sh":
        return COLOUR_VALUE.sub(lambda m: norm_colour(m.group(0)), re.sub(r"\s*,\s*", ",", re.sub(r"\s+", " ", v)))
    if cat == "t":
        m = TIME_VALUE.fullmatch(v)
        ms = float(m.group(1)) * (1000 if m.group(2) == "s" else 1)
        return f"{num(ms)}ms"
    m = re.fullmatch(r"(-?\d*\.?\d+)(px|em|rem|%)?", v)
    if m:
        return ("-" if v.startswith("-") else "") + num(m.group(1).lstrip("-")) + (m.group(2) or "")
    return v


def css_texts(html):
    """Every piece of CSS the document uses: style blocks, style attributes, the per-screen CSS in its script."""
    texts = [re.sub(r"@font-face\s*\{[^}]*\}", "", t) for t in re.findall(r"<style[^>]*>(.*?)</style>", html, re.S)]
    texts += re.findall(r'\sstyle="([^"]*)"', html)
    m = re.search(r"const STYLES = (\{.*?\});\n", html, re.S)
    if m:
        texts += list(json.loads(m.group(1)).values())
    return texts


def js_expr_after(src, start):
    """The JS expression that starts at `start`, up to its top-level `,` or closing bracket."""
    depth, i, quote = 0, start, None
    while i < len(src):
        ch = src[i]
        if quote:
            if ch == "\\":
                i += 1
            elif ch == quote:
                quote = None
        elif ch in "'\"`":
            quote = ch
        elif ch in "([{":
            depth += 1
        elif ch in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif ch == "," and depth == 0:
            break
        i += 1
    return src[start:i]


def screen_parts(html):
    """(template, script) per screen: a template binds only to its own screen's logic."""
    scripts = "\n".join(re.findall(r"<script>(.*?)</script>", html, re.S))
    logic = dict(re.findall(r'SCREENS\["(\w+)"\] = class(.*?)(?=\nSCREENS\[|\Z)', scripts, re.S))
    parts = []
    for sid, tpl in re.findall(r'<template id="tpl-(\w+)">(.*?)</template>', html, re.S):
        parts.append((tpl, logic.get(sid, "")))
    return parts


def script_bindings(tpl, logic):
    """Values a template binds through {{x.key}}: the literals of `key:` in its screen's logic."""
    out = {}
    for key in set(re.findall(r"\{\{(?:[\w$]+\.)*(\w+)\}\}", tpl)):
        vals = []
        for m in re.finditer(r"(?<![\w.])%s\s*:\s*" % re.escape(key), logic):
            expr = js_expr_after(logic, m.end())
            vals += re.findall(r"'([^']*)'", expr)
            bare = re.sub(r"'[^']*'", "''", expr)
            bare = re.sub(r"[=!<>]=*\s*-?\d+(?:\.\d+)?|-?\d+(?:\.\d+)?\s*(?:[=!<>]=*|[-+*/%])", "", bare)
            vals += re.findall(r"(?<!['\w.#])(\d+(?:\.\d+)?)(?![\w'.%])", bare)
        out[key] = vals
    return out


def declarations(css):
    for prop, value in re.findall(r"(?<![\w-])(-?-?[a-z][a-z-]*)\s*:\s*((?:\{\{[^{}]*\}\}|[^;{}])+)", css):
        yield prop, value.replace("!important", "").strip()


def golden_values(html):
    vals = {k: set() for k in CATEGORIES}
    parts = screen_parts(html)
    # the document's own CSS and the per-screen CSS bind nothing; each template binds its own screen's values
    sources = [(css, {}) for css in css_texts(re.sub(r"<template.*?</template>", "", html, flags=re.S))]
    for tpl, logic in parts:
        binds = script_bindings(tpl, logic)
        sources += [(css, binds) for css in re.findall(r'\sstyle="([^"]*)"', tpl)]
        for c in re.findall(r'\s(?:fill|stroke|stop-color|color)="(#[0-9A-Fa-f]{3,8})"', tpl):
            vals["c"].add(norm("c", c))
        for key, vs in binds.items():
            vals["c"].update(norm("c", v) for v in vs if COLOUR_VALUE.fullmatch(v))

    for css, binds in sources:
        for prop, raw in declarations(css):
            values = [raw]
            for key in dict.fromkeys(re.findall(r"\{\{(?:[\w$]+\.)*(\w+)\}\}", raw)):
                pat = re.compile(r"\{\{(?:[\w$]+\.)*%s\}\}" % re.escape(key))
                values = [pat.sub(lambda _, v=v: v, o) for o in values for v in binds.get(key, [])]
            for value in values:
                if prop in SHADOW_PROPS:
                    if value not in ("none", ""):
                        vals["sh"].add(norm("sh", value))
                    continue
                if prop in PLAIN:
                    for part in value.split():
                        if LENGTH_VALUE.fullmatch(part):
                            vals[PLAIN[prop]].add(norm(PLAIN[prop], part))
                    continue
                if prop in TIME_PROPS:
                    for t in TIME_VALUE.finditer(value):
                        vals["t"].add(norm("t", t.group(0)))
                if prop in COLOUR_PROPS or prop in TIME_PROPS or prop.startswith("--"):
                    for c in COLOUR_VALUE.findall(value):
                        vals["c"].add(norm("c", c))
                    if prop in COLOUR_PROPS:
                        vals["c"].update(c.lower() for c in NAMED.findall(value))
    for c in re.findall(r'\s(?:fill|stroke|stop-color|color)="(#[0-9A-Fa-f]{3,8})"',
                        re.sub(r"<template.*?</template>", "", html, flags=re.S)):
        vals["c"].add(norm("c", c))
    return vals


def token_name(cat, value, taken):
    if cat == "c":
        base = NAMES.get(value) or (value[1:].lower() if value.startswith("#") else value if value.isalpha() else
                                    "a" + "-".join(re.findall(r"[\d]+", value.replace(".", "p"))))
    elif cat == "sh":
        base = str(len([n for n in taken if n.startswith("--sh-")]) + 1)
    else:
        base = value.replace("ms", "").replace("%", "").replace("px", "").replace("em", "em").replace(".", "p").replace("-", "m")
    name = f"--{cat}-{base}"
    while name in taken:
        name += "x"
    taken.add(name)
    return name


def golden_app():
    path = GOLDEN / "app.html"
    if not path.exists():
        raise UIError("design/golden/app.html is missing: run `python3 scripts/ui.py golden`")
    return path.read_text(encoding="utf-8")


def cmd_tokens():
    vals = union_values(golden_files())
    taken = set()
    lines = ["/* P9.1: every value the golden uses, by kind. Checked by `python3 scripts/ui.py check`. */", ":root {"]
    for cat, label in CATEGORIES.items():
        lines.append(f"  /* {label} */")
        for v in sorted(vals[cat], key=lambda x: (len(x), x)):
            lines.append(f"  {token_name(cat, v, taken)}: {v};")
    lines.append("}")
    print("\n".join(lines))


def read_tokens(text):
    out = {k: {} for k in CATEGORIES}
    for name, value in re.findall(r"(--[\w-]+)\s*:\s*([^;}]+)", text):
        cat = name[2:].split("-")[0]
        if cat not in CATEGORIES:
            raise UIError(f"tokens.css: {name} has no known kind ({', '.join(CATEGORIES)})")
        out[cat][name] = norm(cat, value)
    return out


def literal_problems(css, where):
    """P9.2: outside tokens.css, the token properties take their values through var() only."""
    probs = []
    css = re.sub(r"@font-face\s*\{[^}]*\}", "", re.sub(r"/\*.*?\*/", "", css, flags=re.S))
    for prop, value in declarations(css):
        bare = re.sub(r"var\(\s*--[\w-]+\s*\)", "", value)
        if COLOUR_VALUE.search(bare) or NAMED.search(bare):  # a local custom property too: it would carry it in
            probs.append(f"{where}: literal colour in {prop}: {value}")
        elif prop == "font" and bare.strip() not in ("", "inherit"):
            probs.append(f"{where}: the font shorthand: use its longhands through var(): {value}")
        elif prop in SHADOW_PROPS and bare.strip() not in ("", "none"):
            probs.append(f"{where}: literal shadow: {value}")
        elif prop.startswith("--"):
            continue
        elif (prop in PLAIN or prop.endswith("-radius")) and (re.search(r"\d", bare)
                                                              or re.search(r"\b(?:bold|bolder|lighter)\b", bare)):
            probs.append(f"{where}: literal {prop}: {value}")
        elif prop in TIME_PROPS and TIME_VALUE.search(bare):
            probs.append(f"{where}: literal duration in {prop}: {value}")
    return probs


def script_colours(text):
    """Colours written in TypeScript (comments removed, not URLs), named ones in a JSX colour attribute too."""
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"(?<![:\w'\"])//[^\n]*", "", text)
    named = [v for v in re.findall(r"\b(?:fill|stroke|color|stopColor|floodColor|lightingColor)\s*=\s*\{?\s*[\"'`]([^\"'`]*)",
                                   text) if NAMED.fullmatch(v.strip())]
    return COLOUR_VALUE.findall(text) + named


def golden_files():
    return [(GOLDEN / n).read_text(encoding="utf-8") for n in ("app.html", "login.html") if (GOLDEN / n).exists()] or [golden_app()]


def union_values(htmls):
    vals = {k: set() for k in CATEGORIES}
    for h in htmls:
        for k, v in golden_values(h).items():
            vals[k] |= v
    return vals


def check(goldens, tokens_text, css_files, font=None, mockup_font=None, scripts=()):
    errs = []
    want = union_values([goldens] if isinstance(goldens, str) else goldens)
    have = read_tokens(tokens_text)
    for cat, label in CATEGORIES.items():
        got = set(have[cat].values())
        for v in sorted(want[cat] - got):
            errs.append(f"tokens.css misses the {label} {v} the golden uses")
        for v in sorted(got - want[cat]):
            errs.append(f"tokens.css holds the {label} {v} the golden does not use")
    names = {n for cat in have.values() for n in cat}
    for where, css in css_files:
        errs += literal_problems(css, where)
        local = set(re.findall(r"(--[\w-]+)\s*:", css))
        errs += [f"{where}: var({n}) is no token of tokens.css" for n in sorted(set(re.findall(r"var\(\s*(--[\w-]+)", css)) - names - local)]
    for where, text in scripts:
        errs += [f"{where}: literal colour {c}: colours live in CSS through tokens.css (P9.2)" for c in script_colours(text)]
    if font is not None and hashlib.sha256(font).digest() != hashlib.sha256(mockup_font).digest():
        errs.append("web/public/fonts/archivo.woff2 is not the mockup's font, byte for byte (P9.3)")
    return errs


def cmd_check():
    errs = []
    if not TOKENS.exists():
        errs.append("web/src/core/tokens.css is missing")
        tokens = ""
    else:
        tokens = TOKENS.read_text()
    src = WEB / "src"
    css_files = [(str(p.relative_to(ROOT)), p.read_text()) for p in sorted(src.rglob("*.css")) if p != TOKENS]
    scripts = [(str(p.relative_to(ROOT)), p.read_text()) for p in sorted(src.rglob("*.ts*"))]
    font_path = FONTS / "archivo.woff2"
    font = font_path.read_bytes() if font_path.exists() else b""
    errs += check(golden_files(), tokens, css_files, font, font_bytes(mockup_text()), scripts)
    for e in errs:
        print(e)
    print("ok" if not errs else f"{len(errs)} problems")
    return 1 if errs else 0


def main(argv):
    cmds = {"golden": cmd_golden, "font": cmd_font, "tokens": cmd_tokens, "check": cmd_check}
    if len(argv) != 2 or argv[1] not in cmds:
        print(__doc__.strip())
        return 2
    try:
        return cmds[argv[1]]() or 0
    except UIError as e:
        print(e)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
