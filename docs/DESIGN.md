---
purpose: How The Sahrawat Portfolio (TSP) looks and reads, and the principles behind it
read_when: Before building or changing a screen or its wording
kind: living
verified: 2026-12-26 at 662a4a4
---

# Design principles: The Sahrawat Portfolio

The look is called Friendly tiles, in high contrast. These are the app's own screens, so the cyanotype look in the
working rules does not apply to them.

## The feel

Bold, friendly and easy to read at a glance. Someone who is not a finance person should know what each number means
without asking.

## Principles

1. **Every number carries a plain label.** No figure stands alone, and no word needs a finance dictionary. (Harsh,
   14 December 2026; `CLAUDE.md`, "Hard rules".)
2. **Doubt is shown.** An unsure figure wears the "not sure" badge, and a price shows its "as of" date.
3. **Contrast before decoration.** Text is near-black on white, lime or coral, or white on navy or black.
4. **Colour never speaks alone.** Up is a triangle on lime, down is a triangle on coral, and a warning has its "!".
5. **It works narrow too.** Every screen is checked at full and narrow width, for Everyone and for one person (the skill
   `verify`).

## Fixed things

| What | Value | Where it is held |
|---|---|---|
| Colours | ink `#0A0A0A`, white, navy `#14246B`, lime `#C6F432`, coral `#FF6B57`; greys `#3A3A3A`, `#D4D4D4`, `#EDEDED` | `Sources/TSPApp/Theme/Theme.swift` |
| Font | Bricolage Grotesque, 400 to 800, digits of even width | the same file |
| Tiles | 2 px ink border, 20 px corners, 5 px hard shadow | the same file, `tile` |
| Cards inside tiles | 16 px corners, 3 px shadow | the same file, `card` |
| Icons | 24 px line icons with round ends | the same file, `Icons` |
| Badges, buttons, headers, empty screens | use these before making a new one | `Sources/TSPApp/Components/Components.swift` |

Amounts are written the Indian way: ₹1,50,000 in full, ₹12.5 L and ₹1.2 Cr in short (`Money.short`). US shares are in
dollars, or in rupees when the Settings switch "Show US amounts in rupees" is on.

## Never

- A colour that is not in the table.
- A number without a label, or a guess shown as a fact.
- Jargon or a raw error message on a screen.
