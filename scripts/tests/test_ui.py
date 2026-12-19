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
    "app.html": '<p style="color:#18181B">June</p><span title="Ilyas, Finance manager">IB</span>'
                '<span title="Ilyas, Finance manager">IB</span><script>const T = { metric: \'3\', msub: \'8,494.20\' };</script>',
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
            "CSS property": patch(old="June", new="color: red"),
            "colour": patch(old="June", new="#4535A6"),
            "twice": patch(old="IB", new="KB"),
            "not at all": patch(old="Juni", new="July"),
            "in twice": patch(old="IB", new="KB", **{"in": "manager\">IB"}),
            "old not in its in": patch(old="KB", new="SA", **{"in": "<script>"}),
            "no rule": patch(rule=None),
            "unknown rule": patch(rule="P7.99"),
            "markup addition without its rule": patch(old="<p", new="<p data-mask", add="mask", rule="P7.6"),
            "mask that adds more": patch(old="<p", new="<p data-mask hidden", add="mask", rule="P7.9"),
        }
        for why, p in refused.items():
            with self.subTest(why), self.assertRaises(ui.UIError):
                ui.apply_patches(FILES, [p], RULES)
        ok = ui.apply_patches(FILES, [
            patch(),
            patch(old="IB", new="KB", **{"in": "<span title=\"Ilyas, Finance manager\">IB</span><script>"}),
            patch(old="'3'", new="'2'", **{"in": "metric: '3'"}),
            patch(old="<p", new="<p data-mask", add="mask", rule="P7.9"),
        ], RULES)
        self.assertIn('<p data-mask style="color:#18181B">July</p>', ok["app.html"])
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
                    ".r{background:white}"):
            self.assertTrue(ui.check(self.APP, self.TOKENS, [("x.css", css)]), css)
        extra = ui.check(self.APP, self.TOKENS.replace("}", ";--fs-16:16px}"), [])
        self.assertEqual(extra, ["tokens.css holds the font size 16px the golden does not use"])
        missing = ui.check(self.APP, self.TOKENS.replace("--c-b:#FAFAF8;", ""), [])
        self.assertEqual(missing, ["tokens.css misses the colour #FAFAF8 the golden uses"])

    def test_P9_2(self):
        """the font file's SHA-256 equals that of the font embedded in the mockup."""
        mockup = ui.font_bytes(ui.mockup_text())
        font = ui.FONTS / "archivo.woff2"
        self.assertEqual(hashlib.sha256(font.read_bytes()).hexdigest(), hashlib.sha256(mockup).hexdigest())
        self.assertTrue(ui.check(self.APP, self.TOKENS, [], mockup[:-1] + bytes([mockup[-1] ^ 1]), mockup))

    def test_tokens_match_golden(self):
        app = ui.apply_patches({"app.html": ui.screens_html(ui.mockup_text()), "login.html": ""},
                               [p for p in json.loads(ui.PATCHES.read_text()) if p["file"] == "app.html"])["app.html"]
        self.assertEqual(ui.check(app, ui.TOKENS.read_text(), []), [])


if __name__ == "__main__":
    unittest.main()
