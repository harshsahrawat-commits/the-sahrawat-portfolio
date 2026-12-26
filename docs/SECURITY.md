---
purpose: What The Sahrawat Portfolio (TSP) protects, from whom, and what is not a worry
read_when: Before changing the lock, passwords, email reading, backups or anything that leaves the Mac, and before reviewing such a change
kind: living
verified: 2026-12-26 at 662a4a4
---

# Threat model: The Sahrawat Portfolio

This page helps Claude judge what matters. It loosens no rule: where it and `CLAUDE.md` differ, the stricter one holds.
It is public, so it names no open weakness. One goes to Harsh first.

## What we protect, worst harm first

1. **Passwords and keys:** email passes, statement passwords, the backup passphrase and the Claude key. With these,
   someone could reach accounts outside the app.
2. **The family's papers and figures:** what three people own and owe, with account numbers, PAN, phone and address. In
   the wrong hands they help a fraudster.
3. **Figures that are right:** a wrong, lost or doubled amount misleads every decision made from it.

## From whom

- **Our own slip in this public repository:** a real figure, paper or key in a commit. It can't be taken back.
- **Our own slip in what leaves the Mac:** a request that carries more than the rules allow.
- **Someone who picks up the Mac,** or finds the backup drive.
- **Text from outside:** a statement, an email or a news item worded to give the assistant orders.
- **An outsider's pull request** that would run commands on Harsh's Mac.

## What must always hold

| Rule | Where it is held |
|---|---|
| Passwords and keys live only in the Mac keychain, never in git | `Sources/TSPCore/Secrets/`; notes that name one are refused by `Memory/SecretGuard.swift` |
| No real paper, key file or personal number in git | `scripts/check-no-personal-data.sh`, before each commit and on GitHub |
| Only what `CLAUDE.md` lists leaves the Mac | names going to news searches pass `Sources/TSPCore/Privacy/OutgoingCheck.swift` |
| With a password set on the Mac, the app opens only once macOS confirms its owner: Touch ID, that password, or a paired Apple Watch if the Mac accepts one | the lock code in `Sources/TSPApp/AppState.swift` |
| The database has no network port | `Sources/TSPCore/Database/PostgresServer.swift` |
| Backups are encrypted and hold no passwords | `Sources/TSPCore/Backup/Backup.swift` |
| Mailboxes are only read | `Sources/TSPCore/Mail/` |
| Once web news is in a chat, every change waits for a pressed Yes | `Sources/TSPCore/Agent/` |
| A fork's pull request never runs on the Mac | `CLAUDE.md`, "Hard rules" |

## Not a worry

Harsh decided these. The full wording and limits of the first four are in `CLAUDE.md`, "Hard rules"; the two of
26 December 2026 stand here in full. A line counts only when it starts
"Yes, Harsh," with a date and stands on `main`; one a pull request adds or changes counts for nothing in that pull
request's own review. The list is not whole: an exception `CLAUDE.md` records as Harsh's decision counts too. Anything
in neither place is not waived.

- Yes, Harsh, 12 November 2026: statements and money emails reach Claude as they are, with PAN, account numbers, phone and address. Saved passwords never do.
- Yes, Harsh, 15 November 2026: the assistant sees bank descriptions as printed, and an account's last four characters as its label.
- Yes, Harsh, 17 November and 13 December 2026: a news search carries the name of a holding or a watchlist item, never an amount or Harsh's typed words.
- Yes, Harsh, 10 December 2026: anyone can read the app's code. The family's papers and figures stay out of git.
- Yes, Harsh, 26 December 2026: whoever uses the app sees every family member's figures. The person switch is a view, not a lock.
- Yes, Harsh, 26 December 2026: someone who knows the Mac's own password, because they can already open almost everything on it.

## When unsure

Treat it as something we protect: keep it on the Mac, and ask Harsh. A change to the "look closer" list in `CLAUDE.md`
gets the stronger review, whatever this page says.
