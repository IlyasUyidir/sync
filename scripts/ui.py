#!/usr/bin/env python3
"""Tools for the frontend's identity with the mockup (docs/build/platform/frontend.md, P7 and P9).

  python3 scripts/ui.py golden     take design/Sync.html apart into design/golden/, then apply design/patches.json
  python3 scripts/ui.py font       copy the mockup's Archivo font and its licence into web/public/fonts/
  python3 scripts/ui.py tokens     print the tokens.css the golden needs (to start or refresh web/src/core/tokens.css)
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
}
COLOUR = re.compile(r"#[0-9A-Fa-f]{3,8}\b|rgba?\(")
UNIT = re.compile(r"\d(?:px|em|rem|%|s|ms|deg|fr)\b")


def rule_ids():
    ids = set()
    for p in BUILD.rglob("*.md"):
        ids.update(re.findall(r"^- ((?:G\d+|N|R|C\d+|P\d+|F\d+)\.\d+): ", p.read_text(), re.M))
    return ids


def css_property_names(files):
    names = set()
    for text in files.values():
        names.update(re.findall(r"(?<![\w-])([a-z][a-z-]+)\s*:\s*[^;{}'\"]", " ".join(css_texts(text))))
    return {n for n in names if "-" in n or n in CSS_WORDS}


CSS_WORDS = {"color", "background", "border", "margin", "padding", "width", "height", "top", "left", "right",
             "bottom", "display", "flex", "gap", "inset", "opacity", "outline", "overflow", "position", "transform",
             "transition", "animation", "filter", "cursor", "fill", "stroke", "translate", "content"}


def check_content(old, new, css_names):
    """P7.4: a patch changes content only."""
    for side in (old, new):
        if re.search(r"[<>]", side):
            raise UIError("holds markup")
        if re.search(r"(?<![\w-])style\s*=", side):
            raise UIError("holds a style attribute")
        if COLOUR.search(side) or UNIT.search(side):
            raise UIError("holds a colour or a CSS length or time")
        for name in re.findall(r"(?<![\w-])([a-z][a-z-]*)\s*:", side):
            if name in css_names:
                raise UIError(f"holds the CSS property {name}")


def check_addition(kind, old, new):
    """P7.5: what each kind of addition may change."""
    if kind == "mask":
        i = new.find(" data-mask")
        if i < 0 or new[:i] + new[i + len(" data-mask"):] != old:
            raise UIError("a mask adds only data-mask")
    elif kind == "reduced-motion":
        if "prefers-reduced-motion" not in old or new.count("prefers-reduced-motion") != old.count("prefers-reduced-motion"):
            raise UIError("a reduced-motion fix changes only a prefers-reduced-motion rule")
    elif kind not in ADDITIONS:
        raise UIError(f"unknown addition {kind}")


def apply_patches(files, patches, known_rules=None):
    known_rules = rule_ids() if known_rules is None else known_rules
    css_names = css_property_names(files)
    out = dict(files)
    for n, p in enumerate(patches, 1):
        where = f"patch {n}"
        try:
            for key in ("file", "old", "new", "rule"):
                if not isinstance(p.get(key), str) or (key != "new" and not p[key]):
                    raise UIError(f"needs {key}")
            extra = set(p) - {"file", "in", "old", "new", "rule", "add"}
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
                check_addition(p["add"], p["old"], p["new"])
            else:
                check_content(p["old"], p["new"], css_names)
            text = out[p["file"]]
            ctx = p.get("in", p["old"])
            if text.count(ctx) != 1:
                raise UIError(f"{'in' if 'in' in p else 'old'} occurs {text.count(ctx)} times, not once")
            if p["old"] not in ctx:
                raise UIError("old does not occur in its in")
            out[p["file"]] = text.replace(ctx, ctx.replace(p["old"], p["new"]))
        except UIError as e:
            raise UIError(f"{where} ({p.get('file')}: {p.get('old', '')[:40]!r}): {e}") from None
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
COLOUR_VALUE = re.compile(r"#[0-9A-Fa-f]{3,8}\b|rgba?\([^)]*\)")
TIME_VALUE = re.compile(r"(?<![\w.-])(\d*\.?\d+)(ms|s)\b")
LENGTH_VALUE = re.compile(r"-?\d*\.?\d+(?:px|em|rem|%)?")
NAMES = {"#18181B": "ink", "#ECEBE7": "paper", "#FAFAF8": "card", "#4535A6": "violet", "#B33A0B": "orange",
         "#55534E": "muted", "#D6D4CE": "line", "#FFFFFF": "white"}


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
    for c in re.findall(r'\s(?:fill|stroke|stop-color|color)="(#[0-9A-Fa-f]{3,8})"',
                        re.sub(r"<template.*?</template>", "", html, flags=re.S)):
        vals["c"].add(norm("c", c))
    return vals


def token_name(cat, value, taken):
    if cat == "c":
        base = NAMES.get(value) or (value[1:].lower() if value.startswith("#") else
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
    vals = golden_values(golden_app())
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
        bare = re.sub(r"var\(--[\w-]+\)", "", value)
        if COLOUR_VALUE.search(bare) or re.search(r"(?<![\w-])(?:white|black)(?![\w-])", bare):
            probs.append(f"{where}: literal colour in {prop}: {value}")
        elif prop in SHADOW_PROPS and bare.strip() not in ("", "none"):
            probs.append(f"{where}: literal shadow: {value}")
        elif prop in PLAIN and re.search(r"\d", bare):
            probs.append(f"{where}: literal {prop}: {value}")
        elif prop in TIME_PROPS and TIME_VALUE.search(bare):
            probs.append(f"{where}: literal duration in {prop}: {value}")
    return probs


def check(app_html, tokens_text, css_files, font=None, mockup_font=None):
    errs = []
    want = golden_values(app_html)
    have = read_tokens(tokens_text)
    for cat, label in CATEGORIES.items():
        got = set(have[cat].values())
        for v in sorted(want[cat] - got):
            errs.append(f"tokens.css misses the {label} {v} the golden uses")
        for v in sorted(got - want[cat]):
            errs.append(f"tokens.css holds the {label} {v} the golden does not use")
    for where, css in css_files:
        errs += literal_problems(css, where)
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
    css_files = [(str(p.relative_to(ROOT)), p.read_text()) for p in sorted((WEB / "src").rglob("*.css")) if p != TOKENS]
    for p in sorted((WEB / "src").rglob("*.ts*")):
        for c in COLOUR_VALUE.findall(re.sub(r"//.*|/\*.*?\*/", "", p.read_text(), flags=re.S)):
            errs.append(f"{p.relative_to(ROOT)}: literal colour {c}: colours live in CSS through tokens.css (P9.2)")
    font_path = FONTS / "archivo.woff2"
    font = font_path.read_bytes() if font_path.exists() else b""
    errs += check(golden_app(), tokens, css_files, font, font_bytes(mockup_text()))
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
