# Clonewell design system: the archive ledger

Clonewell draws its own interface (owner decision, 13 Nov 2026: no Liquid Glass, no Macloving glass
window). It should feel like a well-kept records ledger: calm, exact and trustworthy, never alarming.
Code: `App/Support/DesignSystem.swift` (tokens), `Glyphs.swift` (icons), `Controls.swift` (controls).
Views never use literal colours, fonts or sizes. `script/contrast.py` measures the colours.

## Where it comes from

The brief's starting direction: bone-white pages, ruled lines, a single oxblood accent, entries set
like a records ledger with dates in the margin, logs in a typewriter face. Kept, with these details
decided while building:

- **The page and the margin.** Every page has a 96 pt date margin on the left and a thin oxblood
  vertical rule, as in a bookkeeper's ledger. Dates, step numbers and "Since" sit in the margin in
  Courier Prime; entries sit to the right of the rule. The rule runs the full height of the page.
- **Ruled lines, not cards.** History, archives, checks and settings are lines separated by hairline
  rules. Headings sit on a ledger double rule (1.5 pt over 0.75 pt, ink). No cards, no shadows on the
  page, no dashboard tiles.
- **One accent, one meaning.** Oxblood marks: the margin rule, the primary action, the selected index
  entry (a 3 pt bar), focus, the running entry's wash, and anything that needs attention (a failed run,
  a blocking check). There is no green, amber or red: state is shown by shape and a word (tick, ring,
  notice mark, "Didn't finish"), so it never shouts.
- **Two faces.** Public Sans for the interface (sentence case, tabular figures for counts); Courier
  Prime for logs, margin dates and paths, the "typewriter" of the ledger.

## Icon and palette

The icon (`design/icon/render_icon.swift`, vector, rendered to PDF and PNG; installed as
`Resources/AppIcon.icon`) is a ledger page with its margin rule and entries, laid over the copy of
itself, with an oxblood seal holding two pages on its corner, on an oxblood field. The palette comes
from it: the bone of the page, the warm near-black ink of the entries, the oxblood of the field and
the seal.

## Colour roles

| Role | Light | Dark | Use |
|---|---|---|---|
| `paper` | #F4EFE4 | #1A1715 | The window |
| `page` | #FBF8F1 | #221E1B | The open page, sheets, Settings |
| `shade` | #EAE3D3 | #151210 | The index column, the restore sources |
| `field` | #FFFDF8 | #2A2522 | Text fields, logs, path lists |
| `selected` | #E6DDCB | #332C27 | The selected index entry, hovered rows |
| `ink` | #2B2521 | #EEE7DA | Text, the double rule |
| `ink2` | #574E45 | #C4BAAB | Secondary text |
| `ink3` | #665C51 | #A89E90 | Margin dates, captions |
| `accent` | #7A2228 | #E0918B | The single accent (oxblood) |
| `onAccent` | #FBF8F1 | #1A1715 | Text on the accent |
| `accentWash` | #F1E3DC | #3A2624 | Behind the running entry (with text in ink) |
| `control` | #7D7264 | #857B6F | Outlines of buttons, fields, check boxes |
| `rule` | #DDD3C1 | #3A332D | Hairlines between entries (decorative) |

Increase Contrast has its own values for every role (`Palette.dynamic` fourth and fifth arguments):
darker ink and accent in light, white ink and a brighter accent in dark, darker rules. The window is
always solid: Reduce Transparency changes nothing because nothing is translucent.

## Contrast (WCAG AA), measured

Every text colour reaches 4.5:1 and every control outline and focus ring 3:1 on every surface it can
sit on. Output of `python3 script/contrast.py`:

Light
| token | paper | page | shade | field | selected |
|---|---|---|---|---|---|
| ink (text) | 13.18 | 14.25 | 11.82 | 14.87 | 11.21 |
| ink2 (text) | 7.10 | 7.67 | 6.36 | 8.00 | 6.03 |
| ink3 (text) | 5.70 | 6.16 | 5.11 | 6.43 | 4.84 |
| accent (text) | 8.78 | 9.49 | 7.87 | 9.90 | 7.46 |
| control (control) | 4.10 | 4.44 | 3.68 | 4.63 | 3.49 |
| accent/focus (control) | 8.78 | 9.49 | 7.87 | 9.90 | 7.46 |
| text on accent fill | 9.49 |

Dark
| token | paper | page | shade | field | selected |
|---|---|---|---|---|---|
| ink (text) | 14.51 | 13.45 | 15.17 | 12.32 | 11.16 |
| ink2 (text) | 9.31 | 8.63 | 9.73 | 7.91 | 7.16 |
| ink3 (text) | 6.76 | 6.27 | 7.07 | 5.74 | 5.20 |
| accent (text) | 7.30 | 6.77 | 7.63 | 6.20 | 5.61 |
| control (control) | 4.30 | 3.99 | 4.49 | 3.65 | 3.31 |
| accent/focus (control) | 7.30 | 6.77 | 7.63 | 6.20 | 5.61 |
| text on accent fill | 7.30 |

Light, Increase Contrast
| token | paper | page | shade | field | selected |
|---|---|---|---|---|---|
| ink (text) | 15.79 | 17.07 | 14.16 | 17.81 | 13.42 |
| ink2 (text) | 10.18 | 11.01 | 9.13 | 11.48 | 8.66 |
| ink3 (text) | 8.33 | 9.01 | 7.48 | 9.40 | 7.09 |
| accent (text) | 10.94 | 11.83 | 9.82 | 12.34 | 9.30 |
| control (control) | 6.38 | 6.89 | 5.72 | 7.19 | 5.42 |
| accent/focus (control) | 10.94 | 11.83 | 9.82 | 12.34 | 9.30 |
| text on accent fill | 12.55 |

Dark, Increase Contrast
| token | paper | page | shade | field | selected |
|---|---|---|---|---|---|
| ink (text) | 19.26 | 18.17 | 19.76 | 17.10 | 15.31 |
| ink2 (text) | 13.12 | 12.38 | 13.46 | 11.65 | 10.43 |
| ink3 (text) | 10.61 | 10.01 | 10.88 | 9.41 | 8.43 |
| accent (text) | 10.22 | 9.64 | 10.48 | 9.07 | 8.12 |
| control (control) | 6.63 | 6.25 | 6.80 | 5.88 | 5.27 |
| accent/focus (control) | 10.22 | 9.64 | 10.48 | 9.07 | 8.12 |
| text on accent fill | 10.22 |

All pass

The `rule` colour is decorative (it separates entries; nothing depends on seeing it) and is not a
control, so it is not held to 3:1. Text on `accentWash` is ink (≥ 10:1).

## Type

Public Sans (variable, SIL OFL) and Courier Prime (SIL OFL), bundled in `Resources/Fonts` and
registered for the process at launch. `.type(_:)` applies a style, scaled by Settings › Text size
(Standard 1.0, Large 1.15, Larger 1.3).

| Style | Size | Weight | Face | Use |
|---|---|---|---|---|
| `display` | 26 | Semibold | Public Sans | Page titles |
| `title` | 19 | Semibold | Public Sans | Sheet titles |
| `heading` | 14 | Semibold | Public Sans | Section headings, index headings |
| `body` / `bodyStrong` | 13 | Regular / Semibold | Public Sans | Entries, buttons |
| `callout` | 12 | Regular | Public Sans | Notes, form labels |
| `caption` | 11 | Regular, tabular | Public Sans | Facts lines, sizes |
| `margin` | 12 | Regular | Courier Prime | Dates and numbers in the margin |
| `log` / `logStrong` | 12 | Regular / Bold | Courier Prime | Logs, paths, checksums |

Sentence case everywhere. No uppercase labels, no em dashes.

## Space, shape, motion

- Spacing scale 2, 4, 8, 12, 16, 24, 32, 40 (`Space`). Page top and side 40; margin 96; index 248.
- Radii: 4 for controls, 6 for panels. A ledger is crisp.
- Strokes: hairline 1, control 1, focus 2, margin rule 1.5, glyphs 1.5 on a 16 grid.
- Motion: one curve (ease-out 0.16 s) for the tab underline; nothing else moves except progress.
  Reduce Motion removes it and freezes the indeterminate progress segment.

## Controls (`Controls.swift`)

- **Buttons** (`LedgerButtonStyle`): *primary* is a solid oxblood rectangle (radius 4) with paper
  text, one per surface (Copy Now, Start Copy, Save Task, Put Back); *secondary* is page-coloured with a
  1 pt control outline; *quiet* is accent text, ink on hover (Stop, breadcrumbs). 28 pt high, 22 pt
  compact. Disabled at 45% opacity, and a disabled control's tooltip says why.
- **Glyph buttons** (`GlyphButton`): 26 pt square, ink2 glyph, selected-colour fill on hover, tooltip
  and accessibility label.
- **Check boxes** (`LedgerToggleStyle`): 15 pt square with a control outline; on is an oxblood fill with
  a paper tick. Native toggle role and value for VoiceOver.
- **Radio rows** (`ChoiceRow`): a ring, an oxblood dot when chosen, glyph, title and a detail line.
- **Tabs** (`LedgerTabs`): text with a 2 pt oxblood underline under the current one.
- **Segments** (`LedgerSegments`): outlined strip; the chosen segment is filled oxblood.
- **Fields** (`LedgerField`): `field` fill, 1 pt control outline, 2 pt oxblood outline while focused.
- **Menus** (`LedgerMenu`): a secondary button face with a chevron; the menu itself is macOS's.
- **Progress** (`LedgerProgress`): a 3 pt ruled track with an oxblood fill (measured), or a moving
  22% segment when the total isn't known yet (still with Reduce Motion).
- **Notices** (`NoticeLine`): glyph, sentence, optional secondary button. Calm, never a red banner.
- **Form lines** (`FormLine`): label right-aligned in a 112 pt column, control and note to the right.

What stays macOS's: the menu bar and menus, alerts and confirmation dialogs, Open and Save panels,
the window's traffic lights, scroll bars, tooltips, the shared Macloving About window, and the
onboarding template's own icons (it takes SF Symbol names).

## Glyphs (`Glyphs.swift`)

Drawn on a 16-unit grid with a 1.5-unit round stroke: plus, copy (two ruled pages), stop, restore,
verify, disk, folder, image, clock, archive, more, gear, helper (shield), check, cross, pause, trash,
chevrons, info, notice, moon, plug, page, seal (the menu bar mark), history, health, guide (open book),
startable, edit, dot, ring, bar. The menu bar item is the seal as a template image.

## Surfaces

- **Main window** (hidden title bar, restores size and position): the index column (Backups with
  a state mark per task, Restore tools, the helper's state at the foot) and the page.
- **Task page**: title, route (source to destination with glyphs), a status sentence, actions
  (Restore…, More, Copy Now), the double rule, four facts (schedule, checks, old versions,
  destination), then tabs: History (ledger entries, dates in the margin, the running entry on an
  accent wash with measured progress), Archives (the rule in one sentence, dated archives, Browse,
  Prune Now), Disk (health check).
- **Before copying** sheet: checks as lines with a shape per level (tick, info, notice, cross), then
  "What will change" in one sentence with folding path lists in the typewriter face. Start Copy stays
  disabled while a check blocks; a warning about another backup on the disk needs a tick.
- **Task editor**, **Restore** (sources column, breadcrumbs, check-box rows, Put Back / Restore To…),
  **Run details** (sentence, facts, typewriter log), **Restore a whole Mac** (numbered steps in the
  margin), **Startable copy** (limits, disk choice, typed name), **Settings** (General; Helper and
  access).
- **States**: loading (progress line and a sentence), empty (a sentence and the next action),
  populated, error (oxblood notice line), permission-denied (helper and Full Disk Access lines with
  the button that fixes them), unavailable (destination not connected, said plainly).

## Accessibility

Every control keeps its native role (buttons, toggles with values, selected traits for tabs, index
entries and segments). Index entries read as "name, state". History entries combine into one
element with a hint. Glyphs are hidden from VoiceOver; their meaning is always also in words.
Everything is reachable with the keyboard and every command is in the menu bar with a shortcut.

## Owner decisions

- 13 Nov 2026: own look, no Liquid Glass (owner). The archive-ledger direction from the brief, built
  without waiting for approval (run notes); screenshots in `docs/design-review/` for later review.
