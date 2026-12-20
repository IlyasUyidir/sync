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
                '<circle cx="2" cy="40" r="4"></circle></svg><p>next 4 weeks</p>'
                '<template id="tpl-home"><b style="color:{{k.fg}}">{{k.t}}</b><a href="{{c.href}}">{{c.go}}</a>'
                '<i style="color:#55534E">{{a.when}}</i><i style="color:#55534E">{{a.cash}}</i></template>'
                '<script>const T = { metric: \'3\', msub: \'8,494.20\', href: \'Journal.dc.html\', go: \'Open\' };\n'
                'SCREENS["home"] = class { v() { const O = 1; setTimeout(add, 520); const jf = st.jf || \'ALL\'; '
                'const track = [[\'drafts\', \'Drafts\'], [\'bank\', \'Bank\']].map((k) => done[k[0]]); '
                'const ok = done.drafts && done.bank && jf === \'ALL\'; return { fg: s ? \'ink\' : \'paper\', '
                't: \'Jun\', status: M[t.k][0], rows: [row(\'A\', \'\', \'1,00\'), row(\'B\', O, \'2,00\')] }; } }</script>',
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
        """a patch with markup or a `style` attribute, not one of P7.5 → refused; a patch that changes a colour inside an
        attribute without its `#`, a literal bound into a style, or a CSS rule → refused; a patch whose `old` occurs twice
        or not at all, or whose `in` occurs twice or does not hold `old` → refused; a patch with no rule → refused; a badge
        with no `design/additions/demo-badge.html`, or other markup than it → refused; a reduced-motion fix outside its
        rule → refused; a list row of a shape the list does not have, or an empty list → refused, rows of its shapes in
        any number → accepted; a chart patch that changes a colour, draws a curve or leaves an `svg` of `role="img"` →
        refused."""
        rows = "[row('A', '', '1,00'), row('B', O, '2,00')]"
        code = "changes markup, an attribute other than content, CSS or the script's code"
        chart = "changes only the numbers of d, cx, cy and points"
        refused = {  # why → the reason the refusal must give
            "markup": (patch(old="June", new="<b>June</b>"), "holds markup"),
            "style attribute": (patch(old="IB", new='IB" style="x', **{"in": "manager\">IB</span><svg>"}),
                                "holds a style attribute"),
            "CSS property": (patch(old="color", new="border", **{"in": "<p style=\"color"}), code),
            "colour": (patch(old="June", new="#4535A6"), "holds a colour"),
            "named colour": (patch(old="4 weeks", new="red"), "holds a colour"),
            "CSS keyword": (patch(old="4 weeks", new="inherit"), "holds a colour"),
            "CSS length": (patch(old="4 weeks", new="1cm"), "holds a colour or a CSS length"),
            "twice": (patch(old="IB", new="KB"), "old occurs 2 times"),
            "not at all": (patch(old="Juni", new="July"), "old occurs 0 times"),
            "in twice": (patch(old="IB", new="KB", **{"in": "manager\">IB"}), "in occurs 2 times"),
            "old not in its in": (patch(old="KB", new="SA", **{"in": "<script>"}), "old does not occur in its in"),
            "no rule": (patch(rule=None), "needs rule"),
            "unknown rule": (patch(rule="P7.99"), "names no rule"),
            "markup addition without its rule": (patch(old="<p style", new="<p data-mask style", add="mask", rule="P7.6"),
                                                 "addition mask needs rule P7.9"),
            "mask that adds more": (patch(old="<i style=\"color:#55534E\">{{a.when", add="mask", rule="P7.9",
                                          new="<i data-mask hidden style=\"color:#55534E\">{{a.when"),
                                    "a mask adds only data-mask"),
            "mask on a book figure": (patch(old="<i style=\"color:#55534E\">{{a.cash", add="mask", rule="P7.9",
                                            new="<i data-mask style=\"color:#55534E\">{{a.cash"),
                                      "a mask wraps one real-clock value alone"),
            "mask on text": (patch(old="<p style", new="<p data-mask style", add="mask", rule="P7.9"),
                             "a mask wraps one real-clock value alone"),
            "a colour inside an attribute": (patch(old="18181B", new="FFFFFF", **{"in": "fill=\"#18181B\""}), code),
            "a literal bound into a style": (patch(old="ink", new="sand", **{"in": "s ? 'ink'"}), code),
            "a link's target": (patch(old="Journal.dc", new="Bank.dc"), code),
            "a number of the script's code": (patch(old="520", new="1"), code),
            "a style rule's text": (patch(old=".a{", new=".b{", **{"in": "<style>.a{"}), code),
            "a reduced-motion fix outside its rule": (patch(old="color:#18181B}@", new="color:#FFFFFF}@",
                                                            add="reduced-motion", rule="P7.10"),
                                                      "changes only prefers-reduced-motion rules"),
            "a reduced-motion fix that changes text": (patch(old="next 4 weeks", new="next 3 weeks", add="reduced-motion",
                                                             rule="P7.10"), "changes only prefers-reduced-motion rules"),
            "a badge before its look is approved": (patch(old="</rect></svg>", new="</rect></svg><i>29/06</i>",
                                                          add="demo-badge", rule="G3.6"), "does not exist yet"),
            "a list row of a new shape": (patch(old=rows, new="[row('A', x, '1,00')]", list=True), "has the shape of none"),
            "a list row with a colour": (patch(old=rows, new="[row('A', 'RGB(0 128 0)', '1,00')]", list=True),
                                         "holds a colour"),
            "a list row with markup": (patch(old=rows, new="[row('<b>A</b>', '', '1,00')]", list=True), "holds markup"),
            "a screen's registration key": (patch(old='"home"', new='"other"', **{"in": 'SCREENS["home"]'}), code),
            "a default the code compares": (patch(old="'ALL'", new="'BQ'", **{"in": "|| 'ALL'"}), code),
            "a list that moves a key to another row": (patch(old="[['drafts', 'Drafts'], ['bank', 'Bank']]",
                                                             new="[['bank', 'Drafts'], ['bank', 'Bank']]", list=True),
                                                       "keeps each key in its row"),
            "an upper-case length": (patch(old="4 weeks", new="1PX"), "holds a colour or a CSS length"),
            "a container length": (patch(old="4 weeks", new="2cqw"), "holds a colour or a CSS length"),
            "a list row with new code": (patch(old=rows, new="[row('A', '', '1,00'), go()]", list=True),
                                         "has the shape of none"),
            "a list row with a CSS keyword": (patch(old=rows, new="[row('A', 'inherit', '1,00')]", list=True),
                                              "holds a colour"),
            "an empty list": (patch(old=rows, new="[]", list=True), "keeps at least one row"),
            "a list with a hole": (patch(old=rows, new="[row('A', '', '1,00'),, row('B', O, '2,00')]", list=True),
                                   "has a hole"),
            "a list whose comment eats its bracket": (patch(old=rows, new="[row('A', '', '1,00') // ]", list=True),
                                                      "no comment"),
            "a property access as a list": (patch(old="[0]", new="[1, 2]", list=True, **{"in": "M[t.k][0]"}),
                                            "not a property access"),
            "a chart's colour": (patch(old='stroke="#4535A6"', new='stroke="#B33A0B"', add="chart", rule="P7.6"), chart),
            "a chart's curve": (patch(old="M2 40 H62 V20", new="M2 40 C9 9 9 9 62 20", add="chart", rule="P7.6"), chart),
            "a chart with no line": (patch(old="M2 40 H62 V20", new="", add="chart", rule="P7.6"), chart),
            "a chart that only moves": (patch(old="M2 40 H62 V20", new="M2 42", add="chart", rule="P7.6"), chart),
            "a circle at no number": (patch(old='cy="40"', new='cy="Z"', add="chart", rule="P7.6"), chart),
            "a chart outside an svg of role img": (patch(old='<rect fill="#18181B">', new='<rect fill="#18181B" d="M1 1">',
                                                         add="chart", rule="P7.6"), "stays inside one svg"),
            "a chart patch that runs past its svg": (patch(old='r="4"></circle></svg><p>next 4', add="chart", rule="P7.6",
                                                           new='r="4"></circle></svg><p>next 3'), "stays inside one svg"),
        }
        for why, (p, reason) in refused.items():
            with self.subTest(why), self.assertRaisesRegex(ui.UIError, reason.replace("(", r"\(")):
                ui.apply_patches(FILES, [p], RULES)
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "tva-link.html").write_text('<a class="tva">TVA</a>\n')
            with mock.patch.object(ui, "ADDITIONS_DIR", Path(d)):
                for why, p in {"a TVA link that replaces markup": patch(old="<p style", new='<a class="tva">TVA</a><a style'),
                               "a TVA link inside a word": patch(old="June", new='Ju<a class="tva">TVA</a>ne')}.items():
                    with self.subTest(why), self.assertRaisesRegex(ui.UIError, "tva-link inserts exactly"):
                        ui.apply_patches(FILES, [dict(p, add="tva-link", rule="F1.6")], RULES)
        ok = ui.apply_patches(FILES, [
            patch(),
            patch(old="IB", new="KB", **{"in": "<span title=\"Ilyas, Finance manager\">IB</span><svg>"}),
            patch(old="'3'", new="'2'", **{"in": "metric: '3'"}),
            patch(old="Jun", new="Jul", **{"in": "t: 'Jun'"}),
            patch(old="next 4 weeks", new="Orange Maroc"),
            patch(old="Ilyas", new="Aya", **{"in": "<span title=\"Ilyas, Finance manager\">KB"}),
            patch(old="<i style=\"color:#55534E\">{{a.when", new="<i data-mask style=\"color:#55534E\">{{a.when",
                  add="mask", rule="P7.9"),
            patch(old="animation:none", new="animation:none;transition:none", add="reduced-motion", rule="P7.10"),
            patch(old=rows, new="[row('C', O, '3,00'), row('D', O, '4,00'), row('E', '', '5,00'), row('1]2', '', '6,00')]",
                  list=True),
            patch(old='d="M2 40 H62 V20" stroke="#4535A6"></path><circle cx="2" cy="40"',
                  new='d="M2 42 H56 V19 H110 V24" stroke="#4535A6"></path><circle cx="2" cy="42"',
                  add="chart", rule="P7.6"),
        ], RULES)
        self.assertIn("rows: [row('C', O, '3,00'), row('D', O, '4,00'), row('E', '', '5,00'), row('1]2', '', '6,00')]",
                      ok["app.html"])
        self.assertIn('d="M2 42 H56 V19 H110 V24"', ok["app.html"])
        self.assertIn('<i data-mask style="color:#55534E">{{a.when}}</i>', ok["app.html"])
        self.assertIn('<p style="color:#18181B">July</p>', ok["app.html"])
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

    def test_P7_2_home_additions(self):
        """Home's TVA alert word and cash label (F9.12, F9.4): each inserts exactly its file between two tags, a line break
        between them allowed; other markup, or the wrong rule → refused."""
        files = {"app.html": '<div><span>TVA return</span><span>1 day</span></div>\n<div><span>→ 1,00</span></div>\n</div>'}
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "tva-alert.html").write_text('<span class="alert">Due soon</span>\n')
            (Path(d) / "cash-label.html").write_text('<div class="note">Projection</div>\n')
            with mock.patch.object(ui, "ADDITIONS_DIR", Path(d)):
                out = ui.apply_patches(files, [
                    patch(old="TVA return</span>", new='TVA return</span><span class="alert">Due soon</span>', add="tva-alert",
                          rule="F9.12"),
                    patch(old="</div>", new='</div><div class="note">Projection</div>', add="cash-label", rule="F9.4",
                          **{"in": "1,00</span></div>"}),
                ], RULES | {"F9.12", "F9.4"})
                self.assertIn('<span>TVA return</span><span class="alert">Due soon</span><span>1 day</span>', out["app.html"])
                self.assertIn('<span>→ 1,00</span></div><div class="note">Projection</div>\n</div>', out["app.html"])
                refused = {
                    "other markup": (patch(old="TVA return</span>", new='TVA return</span><span class="alert" hidden>Due soon</span>',
                                           add="tva-alert", rule="F9.12"), "tva-alert inserts exactly"),
                    "inside a word": (patch(old="TVA return", new='TVA <div class="note">Projection</div>return', add="cash-label",
                                            rule="F9.4"), "cash-label inserts exactly"),
                    "another rule": (patch(old="TVA return</span>", new='TVA return</span><span class="alert">Due soon</span>',
                                           add="tva-alert", rule="F9.4"), "needs rule F9.12"),
                }
                for why, (p, reason) in refused.items():
                    with self.subTest(why), self.assertRaisesRegex(ui.UIError, reason):
                        ui.apply_patches(files, [p], RULES | {"F9.12", "F9.4"})

    def test_P7_2_amounts_and_maps(self):
        """G2.1: the mockup's en-US amount format, replaced in its script by exactly design/additions/amounts.js; another
        expression, other code, a format outside the script or the wrong rule → refused. P7.4: a map of the sample data
        follows the books like a list: entries of its shapes, keys numbers or quoted strings; a name as key, another
        shape, an array for a map or an empty map → refused."""
        files = {"app.html": "<p>n.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })</p>"
                             "<script>SCREENS[\"journal\"] = class { v() { const A = { 3455: 'TVA', 4411: 'Customers' };\n"
                             "const D = { 'VTE-0001': ['A', 'x'] };\n"
                             "const num = (n) => n.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });\n"
                             "const abs = (n) => Math.abs(n).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });"
                             " return { a: A[1], d: D[2], t: num(1) }; } }</script>"}
        fmt = "{n}.toFixed(2).replace('.', ',').replace(/\\B(?=(\\d{3})+(?!\\d))/g, ' ')"
        en = "toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })"
        rules = RULES | {"G2.1"}
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "amounts.js").write_text(fmt + "\n")
            with mock.patch.object(ui, "ADDITIONS_DIR", Path(d)):
                out = ui.apply_patches(files, [
                    patch(old=f"n.{en}", new=fmt.replace("{n}", "n"), add="amounts", rule="G2.1", **{"in": f"(n) => n.{en}"}),
                    patch(old=f"Math.abs(n).{en}", new=fmt.replace("{n}", "Math.abs(n)"), add="amounts", rule="G2.1"),
                    patch(old="{ 3455: 'TVA', 4411: 'Customers' }", new="{ 3421: 'Clients', 34552: 'TVA', 5141: 'Banques' }",
                          list=True),
                    patch(old="{ 'VTE-0001': ['A', 'x'] }", new="{ '—': ['', ''] }", list=True),
                ], rules)["app.html"]
                self.assertIn("const num = (n) => n.toFixed(2)", out)
                self.assertIn("const abs = (n) => Math.abs(n).toFixed(2)", out)
                self.assertIn("<p>n.toLocaleString('en-US'", out)
                self.assertIn("{ 3421: 'Clients', 34552: 'TVA', 5141: 'Banques' }", out)
                refused = {
                    "other code": (patch(old=f"n.{en}", new=fmt.replace("{n}", "n") + ".trim()", add="amounts", rule="G2.1",
                                         **{"in": f"(n) => n.{en}"}), "writes exactly"),
                    "another receiver": (patch(old=f"n.{en}", new=fmt.replace("{n}", "m"), add="amounts", rule="G2.1",
                                               **{"in": f"(n) => n.{en}"}), "writes exactly"),
                    "outside the script": (patch(old=f"<p>n.{en}", new="<p>" + fmt.replace("{n}", "n"), add="amounts",
                                                 rule="G2.1"), "in the screens' script"),
                    "another expression": (patch(old="num(1)", new="num(2)", add="amounts", rule="G2.1"), "en-US amount format"),
                    "the wrong rule": (patch(old=f"n.{en}", new=fmt.replace("{n}", "n"), add="amounts", rule="P7.6",
                                             **{"in": f"(n) => n.{en}"}), "needs rule G2.1"),
                    "a name as key": (patch(old="{ 3455: 'TVA', 4411: 'Customers' }", new="{ x: 'TVA' }", list=True),
                                      "keys that are numbers or quoted strings"),
                    "another shape": (patch(old="{ 3455: 'TVA', 4411: 'Customers' }", new="{ 3455: ['TVA'] }", list=True),
                                      "shape of none"),
                    "a number for a string key": (patch(old="{ 'VTE-0001': ['A', 'x'] }", new="{ 12: ['A', 'x'] }", list=True),
                                                  "shape of none"),
                    "an array for a map": (patch(old="{ 3455: 'TVA', 4411: 'Customers' }", new="['TVA']", list=True),
                                           "a map by a map"),
                    "an empty map": (patch(old="{ 3455: 'TVA', 4411: 'Customers' }", new="{}", list=True), "at least one row"),
                }
                for why, (p, reason) in refused.items():
                    with self.subTest(why), self.assertRaisesRegex(ui.UIError, reason):
                        ui.apply_patches(files, [p], rules)

    def test_P7_2_maps_and_amounts_hold(self):
        """P7.4: a map entry the markup binds, or that the script uses as code, stays as it is; a map holds literal data
        only. G2.1: a later patch cannot change the format an amounts addition wrote; the en-US format inside a string of
        the script is not code → refused."""
        fmt = "{n}.toFixed(2).replace('.', ',').replace(/\\B(?=(\\d{3})+(?!\\d))/g, ' ')"
        en = "toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })"
        files = {"app.html": "<template id=\"tpl-x\"><i style=\"height:{{p.height}}px\">{{p.t}}</i></template>"
                             "<script>SCREENS[\"x\"] = class { v() { const H = { 'height': 2, 'width': 3 };\n"
                             "const R = { 1: rows[0] };\nconst C = { 'a': '#B33A0B', 'b': '#4535A6', 'c': '#4535A6' };\n"
                             "const s = 'n." + en + "';\n"
                             "const num = (n) => n." + en + ";\n"
                             "return { p: { height: H.height, t: num(1) }, x: C['a'] + C['b'], s }; } }</script>"}
        rules = RULES | {"G2.1"}
        refused = {
            "a bound entry changed": (patch(old="{ 'height': 2, 'width': 3 }", new="{ 'height': 92, 'width': 3 }", list=True),
                                      "keeps each entry the markup binds"),
            "an expression in a map": (patch(old="{ 1: rows[0] }", new="{ 1: rows[3] }", list=True), "literal data only"),
            "code keys swapped": (patch(old="{ 'a': '#B33A0B', 'b': '#4535A6', 'c': '#4535A6' }",
                                        new="{ 'a': '#4535A6', 'b': '#B33A0B', 'c': '#4535A6' }", list=True),
                                  "keeps each entry the markup binds or the script uses as code"),
            "the format in a string": (patch(old=f"'n.{en}", new="'" + fmt.replace("{n}", "n"), add="amounts", rule="G2.1"),
                                       "in the screens' script"),
        }
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "amounts.js").write_text(fmt + "\n")
            with mock.patch.object(ui, "ADDITIONS_DIR", Path(d)):
                for why, (p, reason) in refused.items():
                    with self.subTest(why), self.assertRaisesRegex(ui.UIError, reason):
                        ui.apply_patches(files, [p], rules)
                amounts = patch(old=f"n.{en};", new=fmt.replace("{n}", "n") + ";", add="amounts", rule="G2.1")
                out = ui.apply_patches(files, [amounts], rules)["app.html"]
                self.assertIn("const num = (n) => n.toFixed(2)", out)
                self.assertIn("{ 'height': 2, 'width': 30 }", ui.apply_patches(
                    files, [patch(old="{ 'height': 2, 'width': 3 }", new="{ 'height': 2, 'width': 30 }", list=True)], rules)["app.html"])
                with self.assertRaisesRegex(ui.UIError, "changes the amount format"):
                    ui.apply_patches(files, [amounts, patch(old="replace('.', ',')", new="replace('.', ';')",
                                                            **{"in": "n.toFixed(2).replace('.', ',')"})], rules)

    def test_P7_2_fixes(self):
        """P7.5: a fix of the mockup's code or markup is exactly an approved pair of design/additions/fixes.json under its
        rule; a pair not listed, listed under another rule or without its reason → refused."""
        files = {"app.html": "<template id=\"tpl-x\"><b>{{p.d}}</b></template><script>SCREENS[\"x\"] = class { v() {"
                             " return { p: { d: e[2] + '/06/2025' } }; } }</script>"}
        pair = {"old": "e[2] + '/06/2025'", "new": "String(e[2]).padStart(2, '0') + '/06/2025'"}
        rules = RULES | {"G3.1"}
        with tempfile.TemporaryDirectory() as d:
            fixes = Path(d) / "fixes.json"
            fixes.write_text(json.dumps([{**pair, "rule": "G3.1", "why": "dates as 02/06/2025"},
                                         {"old": "e[2]", "new": "e[3]", "rule": "G3.1"}]))
            with mock.patch.object(ui, "ADDITIONS_DIR", Path(d)):
                out = ui.apply_patches(files, [patch(**pair, add="fix", rule="G3.1")], rules)["app.html"]
                self.assertIn("String(e[2]).padStart(2, '0')", out)
                for why, p in {"not listed": patch(old="e[2] + '/06/2025'", new="e[2] + '/07/2025'", add="fix", rule="G3.1"),
                               "another rule": patch(**pair, add="fix", rule="P7.6"),
                               "no reason": patch(old="e[2]", new="e[3]", add="fix", rule="G3.1", **{"in": "{ d: e[2]"})}.items():
                    with self.subTest(why), self.assertRaisesRegex(ui.UIError, "exactly a pair of design/additions/fixes.json"):
                        ui.apply_patches(files, [p], rules)

    def test_P7_2_text_field(self):
        """P7.4: the text a text field shows is content; any other value attribute stays code."""
        files = {"app.html": FILES["app.html"],
                 "login.html": '<form><input id="email" type="email" value="ilyas@sync.test"><input id="p" value="ink">'
                               '<input type="checkbox" value="on"><option value="june">June</option></form>'}
        out = ui.apply_patches(files, [patch(file="login.html", old='value="ilyas@sync.test"', new='value=""', rule="F1.1"),
                                       patch(file="login.html", old='value="ink"', new='value=""', rule="F1.1")], RULES | {"F1.1"})
        self.assertIn('<input id="email" type="email" value="">', out["login.html"])
        code = "changes markup, an attribute other than content, CSS or the script's code"
        for old, new in (('value="on"', 'value="off"'), ('value="june"', 'value="july"'), ('type="email"', 'type="text"')):
            with self.assertRaisesRegex(ui.UIError, code):
                ui.apply_patches(files, [patch(file="login.html", old=old, new=new, rule="F1.1")], RULES | {"F1.1"})
        bound = {"app.html": FILES["app.html"], "login.html": '<template id="tpl-x"><input value="{{k.v}}"></template>'}
        with self.assertRaisesRegex(ui.UIError, code):
            ui.apply_patches(bound, [patch(file="login.html", old="{{k.v}}", new="x", rule="F1.1")], RULES | {"F1.1"})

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
                    ".r{border-top-left-radius:14px}", ".r{color:var(--c-nope)}", ".r{--brand:red;color:var(--brand)}",
                    ".r{color:var( --ghost)}", ".r{font-weight:bold}", ".r{color:RGB(0 128 0)}"):
            self.assertTrue(ui.check(self.APP, self.TOKENS, [("x.css", css)]), css)
        for ts in ("const a = '#18181B';", "// a comment\nconst a = '#18181B';", "const u = 'https://x.ma'; const a = '#18181B';",
                   '<svg><path fill="red" /></svg>'):
            self.assertTrue(ui.check(self.APP, self.TOKENS, [], scripts=[("x.tsx", ts)]), ts)
        self.assertEqual(ui.check(self.APP, self.TOKENS, [], scripts=[("x.tsx", "// was #18181B\nconst a = 1;")]), [])
        self.assertEqual(ui.check(self.APP, self.TOKENS, [("x.css", ".r{color:var( --c-c );background:transparent}")],
                                  scripts=[("x.tsx", '<path fill="none" stroke="currentColor" />')]), [])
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

    def test_P7_7(self):
        """the ink drawing's shaders and script in `web/src/core/signin/` equal the mockup's, text for text; its film and
        still frame in `web/public/signin/` are the mockup's, byte for byte."""
        outer = ui.mockup_text()
        ink = ui.INK.read_text(encoding="utf-8")
        media = {n: (ui.SIGNIN_MEDIA / n).read_bytes() for n in ("ink.mp4", "still.png")}
        self.assertEqual(ui.signin_problems(outer, ink, media), [])
        source = ui.ink_source(outer)
        for part in ("const inkVS=`", "inkFS=`", "outVS=`", "outFS=`", "function geometry(", "function renderer(canvas){"):
            self.assertEqual(source.count(part), 1, part)
        self.assertIn(source, ink)
        self.assertNotIn("const canvas=document.querySelector", ink)
        changed = ink.replace("float c=1.-exp(-1.93*", "float c=1.-exp(-1.9*")
        self.assertNotEqual(changed, ink)
        self.assertEqual(ui.signin_problems(outer, changed, media),
                         ["web/src/core/signin/ink.js is not the mockup's ink drawing, text for text (P9.8)"])
        self.assertTrue(ui.signin_problems(outer, None, media))
        still = dict(media, **{"still.png": media["still.png"][:-1]})
        self.assertEqual(ui.signin_problems(outer, ink, still),
                         ["web/public/signin/still.png is not the mockup's, byte for byte (P9.8)"])

    def test_tokens_match_golden(self):
        golden = ui.build_golden()
        self.assertEqual(ui.check([golden["app.html"], golden["login.html"]], ui.TOKENS.read_text(), []), [])


class Additions(unittest.TestCase):
    """G9.6: an approved addition's text reads on the card it sits on (4.5:1, normal-size text)."""

    @staticmethod
    def contrast(a, b):
        def lum(h):
            c = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
            c = [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in c]
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        hi, lo = sorted((lum(a), lum(b)), reverse=True)
        return (hi + 0.05) / (lo + 0.05)

    def test_G9_6_addition_text_contrast(self):
        import re
        files = sorted((ui.ROOT / "design" / "additions").glob("*.html"))
        self.assertTrue(files)
        for f in files:
            for colour in re.findall(r"(?<![-\w])color:#([0-9A-Fa-f]{6})", f.read_text()):
                with self.subTest(addition=f.name, colour=colour):
                    self.assertGreaterEqual(round(self.contrast(colour, "FAFAF8"), 2), 4.5)


if __name__ == "__main__":
    unittest.main()
