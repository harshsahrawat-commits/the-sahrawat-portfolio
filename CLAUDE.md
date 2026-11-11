# The Sahrawat Portfolio (TSP)

A private Mac app for Harsh to see and manage everything the family (Harsh, his mother and his sister) owns and owes.
Swift and SwiftUI, with the app's own private PostgreSQL on the Mac. Claude reads statements after personal details are removed.

## Memory rules (Supermemory)

- This project's conversation record lives in one Supermemory namespace: `finance_platform_main`.
- Always pass this namespace on every Supermemory call. Never change the active space. Read or write another space only when the owner asks for it in the current conversation.
- Nobody saves to Supermemory by hand. The note-taker thread records every project thread, and the Supermemory plugin records Mac sessions (its project setting is in `.claude/.supermemory-claude/config.json`).
- Every Mac (Remote Control) session's brief opens with one line naming the project and thread, for example "Finance platform, Thread 7: build the invoice screen".

## Hard rules

- Never ask for, print, log or read real passwords, API keys or tokens. The Claude API key lives in the keychain item `finance-platform-claude-key`; check it exists without reading it.
- Email passes and PDF passwords live only in the Mac keychain, typed in by Harsh inside the app. Never in the database, backups, logs, GitHub, chat, or anything sent to Claude.
- Build and test with made-up files and made-up passwords only. Never commit statements, figures, account numbers or folio numbers.
- Before anything goes to Claude, PAN, account, folio and card numbers, Aadhaar, phone numbers, emails and postal addresses are replaced on the Mac. Names, shop names and fund names go as they are (Harsh, 2026-11-11: "yes lets go with b"). UPI ids go as they are, even ones built on a phone number (Harsh, 2026-11-11: "I don't see any issue sharing UPI IDs with Claude"). Only security names or codes go out for prices, never amounts.
- Email access is read-only. Never sign in to, open or change a real mailbox.
- App wording is simple, direct and jargon-free, and follows the final look (Friendly tiles, high contrast, Bricolage Grotesque).
