"""Tests of scripts/ui.py, named by test id (docs/build/platform/frontend.md). Run: python3 -m unittest discover scripts/tests"""
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import ui  # noqa: E402

FILES = {
    "app.html": '<style>.a{color:#18181B}@media (prefers-reduced-motion:reduce){.a{animation:none}}</style>'
                '<p style="color:#18181B">June</p><span title="Ilyas, Finance manager">IB</span>'
                '<span title="Ilyas, Finance manager">IB</span><svg><rect fill="#18181B"></rect></svg>'
                '<svg role="img" viewBox="0 0 220 54"><path d="M2 40 H62 V20" stroke="#4535A6"></path>'
                '<circle cx="2" cy="40" r="4"></circle></svg>'
                '<template id="tpl-home"><b style="color:{{k.fg}}">{{k.t}}</b></template>'
                '<script>const T = { metric: \'3\', msub: \'8,494.20\' };\n'
                'SCREENS["home"] = class { v() { const O = 1; return { fg: s ? \'ink\' : \'paper\', t: \'Jun\', '
                'rows: [row(\'A\', \'\', \'1,00\'), row(\'B\', O, \'2,00\')] }; } }</script>',
    "login.html": "<p>Sign in</p>",
}
RULES = {"G0.3", "P7.6", "P7.9", "P7.10", "G3.6", "F1.6"}


def patch(**kw):
    p = {"file": "app.html", "old": "June", "new": "July", "rule": "P7.6"}
    p.update(kw)
    return {k: v for k, v in p.items() if v is not None}


class Golden(unittest.TestCase):
    def test_P7_1(self):
        """`scripts/ui.py golden` run twice gives identical files; `design/Sync.html` matches `design/SOURCE`."""
        first, second = ui.build_golden(), ui.build_golden()
        self.assertEqual(first, second)
        self.assertEqual(sorted(first), ["app.html", "login.html"])
        with tempfile.TemporaryDirectory() as d:
            source = Path(d) / "SOURCE"
            source.write_text("0" * 64 + "  design/Sync.html\n")
            with mock.patch.object(ui, "SOURCE", source):
                with self.assertRaisesRegex(ui.UIError, "never edited"):
                    ui.build_golden()

    def test_P7_2(self):
        """a patch with markup or a `style` attribute, not one of P7.5 → refused; a patch whose `old` occurs twice or
        not at all → refused; a patch with no rule → refused."""
        refused = {
            "markup": patch(old="June", new="<b>June</b>"),
            "style attribute": patch(old="IB", new='IB" style="x', **{"in": "Finance manager\">IB"}),
            "CSS property": patch(old="color", new="border", **{"in": "<p style=\"color"}),
            "colour": patch(old="June", new="#4535A6"),
            "twice": patch(old="IB", new="KB"),
            "not at all": patch(old="Juni", new="July"),
            "in twice": patch(old="IB", new="KB", **{"in": "manager\">IB"}),
            "old not in its in": patch(old="KB", new="SA", **{"in": "<script>"}),
            "no rule": patch(rule=None),
            "unknown rule": patch(rule="P7.99"),
            "markup addition without its rule": patch(old="<p style", new="<p data-mask style", add="mask", rule="P7.6"),
            "mask that adds more": patch(old="<p style", new="<p data-mask hidden style", add="mask", rule="P7.9"),
            "a colour inside an attribute": patch(old="18181B", new="FFFFFF", **{"in": "fill=\"#18181B\""}),
            "a literal bound into a style": patch(old="ink", new="red", **{"in": "s ? 'ink'"}),
            "a style rule's text": patch(old=".a{", new=".b{"),
            "a reduced-motion fix outside its rule": patch(old="color:#18181B}@", new="color:#FFFFFF}@", add="reduced-motion",
                                                           rule="P7.10"),
            "a badge before its look is approved": patch(old="</rect></svg>", new="</rect></svg><i>29/06</i>", add="demo-badge",
                                                         rule="G3.6"),
            "a TVA link that replaces markup": patch(old="<p style", new="<a style", add="tva-link", rule="F1.6"),
            "a list row of a new shape": patch(old="[row('A', '', '1,00'), row('B', O, '2,00')]",
                                               new="[row('A', 'red', '1,00')]", list=True),
            "a list row with new code": patch(old="[row('A', '', '1,00'), row('B', O, '2,00')]",
                                              new="[row('A', '', '1,00'), go()]", list=True),
            "an empty list": patch(old="[row('A', '', '1,00'), row('B', O, '2,00')]", new="[]", list=True),
            "a chart's colour": patch(old='stroke="#4535A6"', new='stroke="#B33A0B"', add="chart", rule="P7.6"),
            "a chart's curve": patch(old="M2 40 H62 V20", new="M2 40 C9 9 9 9 62 20", add="chart", rule="P7.6"),
            "a chart outside an svg of role img": patch(old='<rect fill="#18181B">', new='<rect fill="#18181B" d="M1 1">',
                                                        add="chart", rule="P7.6"),
        }
        for why, p in refused.items():
            with self.subTest(why), self.assertRaises(ui.UIError):
                ui.apply_patches(FILES, [p], RULES)
        ok = ui.apply_patches(FILES, [
            patch(),
            patch(old="IB", new="KB", **{"in": "<span title=\"Ilyas, Finance manager\">IB</span><svg>"}),
            patch(old="'3'", new="'2'", **{"in": "metric: '3'"}),
            patch(old="Jun", new="Jul", **{"in": "t: 'Jun'"}),
            patch(old="Ilyas", new="Aya", **{"in": "<span title=\"Ilyas, Finance manager\">KB"}),
            patch(old="<p style", new="<p data-mask style", add="mask", rule="P7.9"),
            patch(old="animation:none", new="animation:none;transition:none", add="reduced-motion", rule="P7.10"),
            patch(old="[row('A', '', '1,00'), row('B', O, '2,00')]",
                  new="[row('C', O, '3,00'), row('D', O, '4,00'), row('E', '', '5,00')]", list=True),
            patch(old='d="M2 40 H62 V20" stroke="#4535A6"></path><circle cx="2" cy="40"',
                  new='d="M2 42 H56 V19 H110 V24" stroke="#4535A6"></path><circle cx="2" cy="42"',
                  add="chart", rule="P7.6"),
        ], RULES)
        self.assertIn("rows: [row('C', O, '3,00'), row('D', O, '4,00'), row('E', '', '5,00')]", ok["app.html"])
        self.assertIn('d="M2 42 H56 V19 H110 V24"', ok["app.html"])
        self.assertIn('<p data-mask style="color:#18181B">July</p>', ok["app.html"])
        self.assertIn("t: 'Jul'", ok["app.html"])
        self.assertIn('<span title="Aya, Finance manager">KB', ok["app.html"])
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "demo-badge.html").write_text('<i class="badge">29/06</i>\n')
            with mock.patch.object(ui, "ADDITIONS_DIR", Path(d)):
                badge = ui.apply_patches(FILES, [patch(old="</rect></svg>", new='</rect></svg><i class="badge">29/06</i>',
                                                       add="demo-badge", rule="G3.6")], RULES)
                self.assertIn('</rect></svg><i class="badge">29/06</i>', badge["app.html"])
                with self.assertRaises(ui.UIError):
                    ui.apply_patches(FILES, [patch(old="</rect></svg>", new='</rect></svg><i class="badge" hidden>29/06</i>',
                                                   add="demo-badge", rule="G3.6")], RULES)
        self.assertEqual(ok["app.html"].count(">KB<"), 1)
        self.assertIn("metric: '2'", ok["app.html"])

    def test_patches_file_applies(self):
        ui.build_golden()  # design/patches.json is valid against the mockup


class Tokens(unittest.TestCase):
    APP = ('<style>.a:hover{background:#E0DED8;animation:x .35s}</style><template id="tpl-home">'
           '<b style="font-size:15px;border-radius:24px;color:{{k.fg}}">x</b></template>'
           '<script>SCREENS["home"] = class { v() { return { fg: s ? \'#FAFAF8\' : \'#18181B\' }; } }</script>')
    TOKENS = (":root{--c-a:#E0DED8;--c-b:#FAFAF8;--c-c:#18181B;--fs-15:15px;--r-24:24px;--t-350:350ms}")

    def test_P9_1(self):
        """`scripts/ui.py check` fails on a literal colour in a component, on a token the golden does not use, and on a
        golden value missing from `tokens.css`."""
        self.assertEqual(ui.check(self.APP, self.TOKENS, []), [])
        self.assertEqual(ui.check(self.APP, self.TOKENS, [("rail.css", ".r{color:var(--c-c);gap:var(--fs-15)}")]), [])
        literal = ui.check(self.APP, self.TOKENS, [("rail.css", ".r{color:#18181B}")])
        self.assertTrue(any("literal colour" in e for e in literal), literal)
        for css in (".r{border-radius:24px}", ".r{animation:x .35s ease}", ".r{box-shadow:0 1px 2px var(--c-c)}",
                    ".r{background:white}", ".r{color:red}", ".r{background:hsl(120 50% 50%)}", ".r{font:700 14px Archivo}",
                    ".r{border-top-left-radius:14px}", ".r{color:var(--c-nope)}"):
            self.assertTrue(ui.check(self.APP, self.TOKENS, [("x.css", css)]), css)
        for ts in ("const a = '#18181B';", "// a comment\nconst a = '#18181B';", "const u = 'https://x.ma'; const a = '#18181B';"):
            self.assertTrue(ui.check(self.APP, self.TOKENS, [], scripts=[("x.tsx", ts)]), ts)
        self.assertEqual(ui.check(self.APP, self.TOKENS, [], scripts=[("x.tsx", "// was #18181B\nconst a = 1;")]), [])
        extra = ui.check(self.APP, self.TOKENS.replace("}", ";--fs-16:16px}"), [])
        self.assertEqual(extra, ["tokens.css holds the font size 16px the golden does not use"])
        missing = ui.check(self.APP, self.TOKENS.replace("--c-b:#FAFAF8;", ""), [])
        self.assertEqual(missing, ["tokens.css misses the colour #FAFAF8 the golden uses"])

    def test_login_tokens(self):
        login = '<style>.ink{color:#FAFAF9;font-size:42px;transition:opacity .22s}</style>'
        errs = ui.check([self.APP, login], self.TOKENS, [])
        self.assertIn("tokens.css misses the colour #FAFAF9 the golden uses", errs)
        self.assertIn("tokens.css misses the duration 220ms the golden uses", errs)

    def test_P9_2(self):
        """the font file's SHA-256 equals that of the font embedded in the mockup."""
        mockup = ui.font_bytes(ui.mockup_text())
        font = ui.FONTS / "archivo.woff2"
        self.assertEqual(hashlib.sha256(font.read_bytes()).hexdigest(), hashlib.sha256(mockup).hexdigest())
        self.assertTrue(ui.check(self.APP, self.TOKENS, [], mockup[:-1] + bytes([mockup[-1] ^ 1]), mockup))

    def test_tokens_match_golden(self):
        golden = ui.build_golden()
        self.assertEqual(ui.check([golden["app.html"], golden["login.html"]], ui.TOKENS.read_text(), []), [])


if __name__ == "__main__":
    unittest.main()
