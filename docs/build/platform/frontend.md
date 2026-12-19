# Frontend: the mockup, made real

Touches: `features/shell.md`, `platform/demo-data.md`, `platform/services.md`, `PLUGINS.md`, `features/reports.md`

## P7 Identity with the mockup

- P7.1: `design/Sync.html` is the visual contract: the sign-in page and seven screens (Home, Inbox, Journal, Invoices, Bank, Reports, Close) with their moments. It is committed as received and never edited; `design/SOURCE` holds its SHA-256. GUARD: every other design file is generated from it, so the contract cannot drift.
- P7.2: Identical means the same pixels: layout, type, colours, spacing, radii, shadows, icons and motion. Content follows `docs/build/` (G0.3): amounts as G2.1, dates as G3.1, account numbers and labels from the CGNC seed, what each role may do from R.
- P7.3: `scripts/ui.py golden` takes the mockup apart (its seven screens are a base64 document inside it) into `design/golden/app.html` and `design/golden/login.html`, then applies `design/patches.json`. Running it twice gives the same files.
- P7.4: A patch replaces one exact text in one golden file and names the rule that needs it: `{"file", "in", "old", "new", "rule"}`. Without `in`, `old` occurs exactly once in the file. With `in`, `in` occurs exactly once in the file and holds `old`, and every `old` inside it is replaced; `in` itself may hold markup and is otherwise unchanged (the mockup repeats its rail in each screen). A patch changes content only (text, numbers, the sample data of the mockup's script): once applied, the file's tags and their attributes (but `title`, `aria-label`, `alt` and `placeholder`), its CSS and its script's code are unchanged; a literal of the per-screen CSS, a literal a template binds into markup other than text and those attributes (a `style`, a `class`, an SVG attribute) and a literal that reads as CSS are code. A patch whose `old` or `new` holds markup, a `style` attribute, a colour or a CSS length or time is refused before that. The additions of P7.5 name their kind (`"add"`).
- P7.5: Additions to the mockup, each a patch with its rule: the demo date badge under the avatar in the rail (G3.6) and the link from Close's TVA check to the TVA screen (F1.6, F1.7), each inserting exactly the markup of `design/additions/<kind>.html` between two tags, a file written once the owner approves its look (P7.12); a `data-mask` attribute on each element P7.9 masks, added inside one tag and nothing else; the reduced-motion fixes of P7.10, which change only `@media (prefers-reduced-motion: reduce)` rules. Nothing else is added.
- P7.6: The golden shows the `june` scenario on 29/06/2025 (C14.15): after the patches, every figure on a golden screen is what the books give for that scenario. Where the mockup's figures disagree with each other or with the books, the books win and a patch records it.
- P7.7: `design/states.json` lists every state the identity test visits: the screen, the user signed in (the role whose action it shows: Aya for an accountant's action, Ilyas for a finance manager's), the `june` checkpoint it starts from (C14.19), the clicks that reach it (elements by accessible name), and for a moment the frame times in milliseconds (first, middle, last). It holds each screen's first state, each of its moments, the Close shutter, the sign-in still frame, and the hover, focus, selected and disabled looks of each control the mockup shows. A moment whose action the rules refuse on 29/06/2025 plays on the nearest action they allow, and the golden's words follow it: the Close shutter closes May, from the checkpoint after demo step 5 (C14.12).
- P7.8: Identity test: for each state, Playwright renders the golden and the app (signed in as the state's user of `design/states.json`, P7.7, `june` loaded) at 1440×900, device scale 2, clock frozen at the frame time; the two screenshots have 0 differing pixels. Both render in the same Playwright image (I.10), so fonts and antialiasing are the same. GUARD: a difference is fixed in the app or by a patch, never by a tolerance.
- P7.9: Values that follow the real clock (G3.4: validation times, sign-in times) are masked in both screenshots with the same box: the element carrying `data-mask`, in the golden (P7.5) and in the app, wrapping that value alone. Nothing else is masked.
- P7.10: The same states with `prefers-reduced-motion: reduce`: each moment's last frame, with no movement before it. Where the mockup still moves under reduced motion (Home's `.flip`, Journal's second `.stampin` rule, the 450 ms wait before an invoice match shows), P9.7 wins: a patch stops that movement in the golden's reduced-motion rules.
- P7.11: Widths: the layout is drawn for 1440 wide; narrower, it wraps by the mockup's own flex rules and breakpoints. The sign-in page has the mockup's narrow layout at 760 px and below; identity is checked there at 390×844 and at 760×900.
- P7.12: A screen or state the mockup does not have (sign-in errors, must-change-password, signed out, not allowed, TVA, Settings, Users, Security log, Audit, Integrity, Technical logs, Jobs, the command bar, empty, loading and error states) is built only from P9's tokens and components. Once the owner approves its look, its screenshots go to `design/approved/` and it is checked like P7.8 against them.
- P7.13: Each state starts from a fresh copy of its checkpoint database, so no state sees another's actions (validating in Journal does not change the Home of another state).

## P8 Structure and data

- P8.1: `web/src/core/`: API client, session, router, rail, tokens, icons, components, formatters, sign-in. `web/src/plugins/<plugin>/`: the screens of one plugin (`inbox`, `inv`, `bank`, `tva`, `rep`, `close`, `home`, `cmd`).
- P8.2: A plugin's screens import only `web/src/core/` and their own folder, and call only core functions and the schemas C16.12 lets that plugin read; a lint rule refuses an import from another plugin's folder.
- P8.3: Every figure on screen comes from the database as it is: the UI never adds, nets or rounds amounts, counts days or works out a percentage; it formats what it gets (G2.1, G3.1). The Reports screen's month blocks come from `rep.screen_view` (F7.28). Amounts travel as strings and are typed `Amount`, which has no arithmetic. GUARD: a total made in the browser can disagree with the books.
- P8.4: Every action is one call to a database function; the database decides (G5.1). The UI may disable a button the role cannot use, and shows a refusal as F1.13; it never refuses an action the database would allow.
- P8.5: The API client sends the access token from memory (F1.2). On a 401 from an expired token it refreshes once (F1.4) and repeats the call once; any other 401 goes to the sign-in page with its reason (F1.13).
- P8.6: Routes: `/` sign-in, `/home`, `/inbox`, `/journal`, `/invoices`, `/bank`, `/tva`, `/reports`, `/close`, `/settings/<part>`, `/users`, `/security`, `/audit`, `/integrity`, `/logs`. A route of another role shows "not allowed" (F1.10).
- P8.7: Server data is cached per query and fetched again after any action that changes it; nothing from the books outlives the session in the browser.
- P8.8: Rail: for `accountant` and `finance_manager`, the mockup's seven items, then the avatar; TVA opens from Close's TVA check and from the command bar; Settings and sign out from the avatar menu (F1.6, F1.7). `auditor` and `sysadmin` rails (F1.8, F1.9) use the same rail with their own items.
- P8.9: TypeScript strict, no `any`. The argument and result types of every function the UI calls are generated by `scripts/ui.py types` from PostgREST's OpenAPI description, read as each role; never written by hand.
- P8.10: Styles live in CSS files; elements carry classes, never a `style` attribute (P1.7 has no `'unsafe-inline'`). A value only known at run time (a bar's width, a position) is passed as a CSS custom property set through `element.style.setProperty`.

## P9 Tokens, components, motion

- P9.1: `web/src/core/tokens.css` names every colour, font size, weight, width, line height, letter spacing, radius, shadow, gap and duration the golden uses (`app.html` and `login.html`). `scripts/ui.py check` fails when it holds a value the golden does not use, or misses one the golden does.
- P9.2: Component CSS uses those properties only through `var(--…)` from `tokens.css`; `scripts/ui.py check` refuses a literal value for them anywhere else in `web/src` (any colour notation, named colours included; the `font` shorthand; each corner's radius), a colour written in TypeScript, and a `var()` that names no token.
- P9.3: Screen font: Archivo variable (weights 100–900, widths 62–125 %), the woff2 file taken byte for byte from the mockup into `web/public/fonts/`, with its OFL licence; numbers in tabular figures as the mockup; monospace: the mockup's system stack. Exported PDFs keep their own fonts.
- P9.4: Icons: the mockup's inline SVGs, one component each in `web/src/core/icons/`, paths unchanged. A new icon follows their grid (24×24, stroke 1.8, round caps and joins) and is approved as P7.12.
- P9.5: Components: each part the mockup repeats is one component: rail, header (title, headline, period button, search button), card shells (raised, bordered, dark, tinted), chip, buttons (primary, ghost, action), segmented switch, row, amount, avatar. A screen composes them and never restyles them.
- P9.6: Moments: each is one component with the mockup's keyframes copied unchanged (names, durations, easings, delays), started by the same user action once the database has accepted it. A refused action plays no moment; where the mockup shakes a refused element (`nope`), the app does on a refusal.
- P9.7: Every moment under `prefers-reduced-motion: reduce` shows its end state at once, as the mockup does.
- P9.8: Sign-in: the ink drawing (its WebGL2 shaders and script) is taken from the mockup unchanged into `web/src/core/signin/`; without WebGL2 it plays the mockup's video, served from `web/public/`; with reduced motion it shows the still frame. The drawing depends on the GPU and on frame timing, so the identity test checks the still frame (P7.7) and the code itself ([P7-7]), never moving frames. The form follows F1.1.
- P9.9: Accessibility as the mockup has it: every landmark, label and accessible name it gives; a visible focus ring; every action reachable by keyboard.

## Tests

- [P7-1] `scripts/ui.py golden` run twice gives identical files; `design/Sync.html` matches `design/SOURCE`.
- [P7-2] a patch with markup or a `style` attribute, not one of P7.5 → refused; a patch that changes a colour inside an attribute without its `#`, a literal bound into a style, or a CSS rule → refused; a patch whose `old` occurs twice or not at all, or whose `in` occurs twice or does not hold `old` → refused; a patch with no rule → refused; a badge with no `design/additions/demo-badge.html`, or other markup than it → refused; a reduced-motion fix outside its rule → refused.
- [P7-3] every state of `design/states.json`: the app and the golden at 1440×900, scale 2 → 0 differing pixels.
- [P7-4] the same with reduced motion, on each moment's last frame.
- [P7-5] the sign-in page at 390×844 → 0 differing pixels.
- [P7-6] every screen in `design/approved/` → 0 differing pixels.
- [P7-7] the ink drawing's shaders and script in `web/src/core/signin/` equal the mockup's, text for text.
- [P7-8] a state that validates a draft, then the next state in the list: the second shows the checkpoint's data, not the validation.
- [P8-1] a plugin screen importing another plugin's folder → lint fails.
- [P8-2] adding two `Amount` values → type error.
- [P8-3] an expired access token → one refresh and the call repeated once; a revoked session → the sign-in page with its reason.
- [P8-4] the built app has no `style` attribute in its HTML or JavaScript output.
- [P9-1] `scripts/ui.py check` fails on a literal colour in a component (`red`, `hsl()` too), on the `font` shorthand, on a corner radius, on a colour in TypeScript after a `//` comment, on a `var()` naming no token, on a token the golden does not use, and on a value of `app.html` or `login.html` missing from `tokens.css`.
- [P9-2] the font file's SHA-256 equals that of the font embedded in the mockup.
- [P9-3] a refused validation plays no stamp and shows the database's sentence.
