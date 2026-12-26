---
purpose: What The Sahrawat Portfolio (TSP) is for and the principles that settle a product choice
read_when: Before planning or changing what the app does
kind: living
verified: 2026-12-26 at 662a4a4
---

# Product principles: The Sahrawat Portfolio

## Who it is for

Harsh, on his own Mac. He looks after what his family (himself, his mother and his sister) owns and owes, and wants it
in one place: to see it, manage it and grow it. He is the only person who uses the app.

## What it must do well

- Show what the family owns and owes, for everyone together and for each person.
- Read statements and money emails, so that figures are not typed by hand.
- Say what needs him: a renewal, a figure that doesn't add up, a row it can't place.
- Answer questions about the family's own figures, and bring news about what they hold or are watching.

## Principles

1. **Easy before clever.** When a cleverer rule and a clearer screen pull apart, the clearer screen wins. A bank row TSP
   can't place waits in Needs you until Harsh picks what it was. (Harsh, 14 December 2026; `CLAUDE.md`, "Hard rules".)
2. **Ask, never guess quietly.** A statement whose sums don't add up is read again by the stronger model. If it still
   doesn't add up it is marked "not sure" and waits for Harsh. (`Sources/TSPCore/Reading/ModelMix.swift`.)
3. **Every rupee counts once.** Money moved between family members is a transfer, neither spending nor income, and each
   item has an owner, so the three people's totals add up to the family's. (`Tests/TSPCoreTests/JourneyTests.swift`.)
4. **Every change to the family's records can be undone.** Each one is in History with an Undo. Deleting a chat or one of
   the assistant's notes is final. (Harsh, 15 November 2026; `CLAUDE.md`, "Hard rules", and
   `Sources/TSPCore/Database/Schema.swift`, which lists the tables History covers.)
5. **The assistant explains, the family decides.** It sets out the figures and the points for and against. It cannot
   place an order or move money, and a delete waits for a pressed Yes.
   (`Sources/TSPCore/Agent/AssistantInstructions.swift`.)
6. **On the Mac first.** Records stay there. What leaves is listed in `CLAUDE.md`, "Hard rules", and nothing joins that
   list without Harsh.

## What it is not

- Not a trading app: it never buys, sells or pays.
- Not a phone app or a website: it is a Mac app with its own database.
- Not a mail app: it reads money emails and never changes a mailbox.

## Read more

- `README.md`: how each part works. `docs/DESIGN.md`: how it looks and reads. `docs/SECURITY.md`: what it protects.
- Product decisions are kept as decision cards (`CLAUDE.md`, "Memory rules").
