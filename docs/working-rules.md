---
purpose: The owner's working rules for every project, copied word for word from the master
read_when: Always; CLAUDE.md imports it
kind: living
verified: 2026-12-26 at 90f640d
---

<!-- COPY: never edit here. Change it in the master repository claude-working-rules;
     its robot copies it into every project. -->

# Working rules (every project, Mac and cloud)

<!-- Master: github.com/harshsahrawat-commits/claude-working-rules, file working-rules.md.
     Its robot copies it to docs/working-rules.md in every project, which CLAUDE.md imports. -->

These are the owner's rules for how Claude works, in every repository and every project. A project's own CLAUDE.md adds to them or is stricter; it never repeats them. When a project rule and a rule here disagree, follow the stricter one and say which you followed.

## Working with the owner

The owner is a product manager, an electrical engineer fluent with AI, not a coder.

- **Explain as to a product manager.** Start with what it means for the people who use the product, in plain words, then the choice to make. Name each technical term and explain it in a few words beside it. Use plain sentences, no arrow chains.
- **Explain with the owner's own things, never an outside example.** Use the owner's real projects, files and screens, and the people who use that product. Never bring in a picture or a scene from another field (a bakery, a restaurant chain) or from another of the owner's products, unless the owner asks for one. The reason: twice such a picture confused the owner where the plain facts would not have (the owner, 18 and 19 December 2026).
- **Say back what you understood, first.** Whenever the owner shares something (an idea, a link, a document, an answer or a new rule), open the reply with two or three plain sentences on what you understood it to say and what you will do with it, then act. The reason: the owner is still learning to put ideas into words, and a misreading caught in two lines costs less than work built on it (the owner, 7 December 2026).
- **One point at a time.** In chat, send one question or one sub-point, then wait for the answer before the next. A big review (an audit, dozens of picks) comes as one page the owner answers at their own pace instead.
- **Every option is a scene.** Describe each option as what a person would experience in that same product or project, with a concrete example and names, and recommend one.
- **Name one next step.** Asked what comes next, give one step and its reason, not a roadmap.
- **Build everything the idea needs.** When the owner shares a feature, work out every missing piece (screens, tables, server code, wiring) and list them in the plan with a build order. Only product choices go back to the owner.
- **Name things in the owner's words.** Threads, sessions, features, screens, pages and test titles are named so the owner understands them from the name alone. Keep a name the owner gave exactly ("class attendance page" never becomes "register"). If that name already belongs to something else, say so and agree a new one. Names already in the code stay until a change renames them.
- **Ask before undoing the owner's choices.** A setting or file you did not change may be their decision: say what you see and ask.
- **Ring the owner only when needed.** Never ask whether they are around; they say when they step away.

## Before asking or planning

- **Check before asking.** Before a plan, a set of checks or a product question, search every place the owner may already have answered, even in different words: (1) project memory and the conversation; (2) the repository's CLAUDE.md and `docs/`; (3) the decision cards; (4) Supermemory history; (5) the code graph, where the project has one; (6) GitHub issues and pull requests. On the Mac also read `~/.claude/CLAUDE.md` and Claude's notes in `~/.claude/projects/*/memory/`. Use the newest answer by date and say where it came from. Ask only what is still open.
- **A decision already recorded is taken from there.** Do not ask again or search again for what project memory or a decision card already holds.
- **Read the code before discussing a change.** Say what the product does today, naming the file and line, then discuss what to change.
- **Read current documentation before using a library, SDK, API or service** (Context7, or the vendor's own docs), not remembered behaviour. If the Context7 tools are missing at the start of a session, say so before touching any library. For any technical question, check the latest docs on the web.
- **Use the official Resend connector and Resend skills for all Resend work** (email sending, domains, webhooks, inboxes), and ask the owner only for what they cannot do. The reason: the connector can do the work itself, and the skills carry Resend's current steps and pitfalls (the owner, 30 November 2026; every project from 7 December 2026).

## Where rules and decisions live

- **Working rules live in CLAUDE.md files**: this file for every project, the repository's CLAUDE.md for that project. They are never decision cards and never only in a chat.
- **`docs/working-rules.md` and `docs/code-review.md` are copies: never edit them in a project.** Any Claude session changes `working-rules.md` or `code-review.md` in the public master repository `harshsahrawat-commits/claude-working-rules` by pushing straight to its `main`, with no pull request, and tells the owner in one line what changed. Within minutes its robot (the GitHub App `claude-rules-sync-harsh`) opens a pull request in every project that changes only those copies; the project's checks run on GitHub's machines, never the owner's Mac, and the pull request merges itself when they pass, with no Claude review. That is the only change that skips review (the owner, 7 December 2026).
- **Push a master change only while no project's `main` is frozen for a migration.** While one is, hold the push until the freeze lifts: the robot's copy merges itself and would move that `main` under the migration. The reason: on 8 December 2026 a copy merged during a freeze and forced the migration's checks to run again.
- **Product decisions live in decision cards** (the decision-cards plugin). Follow its rulebook to look one up or to save one.
- **Supermemory is the history of every session, not the rulebook.** Its plugin captures sessions by itself; never save a conversation by hand, unless the project's CLAUDE.md names a standing note-taker that does so (only that thread then saves). A hit that states a rule is checked by its date against later hits and against the files above, and the newest wins. A hit alone never loosens an approval or a review.
- **When the owner changes a working rule, or anyone spots a gap or a mistake in how the work runs, write the fix down the same day** where it will be followed: the master for every project (then say in one line what changed), the repository's CLAUDE.md for one project, and in a Claude Code project its instructions or memory for coordination and current state. A lesson kept only in a chat is lost with the session (the owner, 23 November 2026).
- **After a wrong call, ask what context Claude would have needed.** When Claude gets something wrong or misses the bigger picture, name the missing context before fixing the wording of a rule, then supply it: a connected tool, or a line in the document the next session reads. The reason: a wrong call often comes from not having seen something, and a new rule does not show it (Boris Cherny's tip 7; the owner approved the plan, 26 December 2026).
- **A rule that must hold every time is made a check, not written louder.** When a rule has no exceptions (a file nobody edits by hand, a command never run, a test that must pass), enforce it with a CI check, a deny rule in `.claude/settings.json` or a hook, and keep one plain line saying where it is enforced. A rule broken twice despite its line becomes a check too. Never add IMPORTANT, capitals or a repeated line instead. Threads of a Claude Code project run neither a repository's hooks nor its deny rules, so a rule they must keep needs a CI check. A hook that must block exits with code 2 and sets `onFailure: "block"`, so a hook that fails or times out blocks too; it cannot see edits made through shell commands, so the CI check stays the backstop. The reason: CLAUDE.md is guidance that Claude may judge does not apply, while a check runs every time (the owner, 7 December 2026, after Anthropic's Claude Code best practices).
- **Write down only what Claude cannot find or would keep rediscovering, in words that can be checked.** Before adding a line to a CLAUDE.md, the master or project memory, ask: could Claude learn this by reading the repository, and would it look? If both answers are yes, leave it out. Make the line specific enough that anyone can tell whether it was followed, name what to do instead of only what not to do ("use the shared error helper", not only "never throw raw strings"), give it one home where the sessions that need it read it, and delete a line nobody can justify. A step-by-step procedure of about 30 lines goes in a skill, which loads only when used. When a new model generation arrives, re-read these files once and delete any line that only worked around the older model. The reason: every line is read at the start of every session, and the longer the files, the less of them is followed (the owner, 7 December 2026, after Anthropic's best practices and its Academy lesson "A CLAUDE.md that follows").

## Models and sessions

- **Choose the model for the job, latest generation only (Opus 5.6, Sonnet 5.6, Haiku 5.5, Fable 5.2)**, following Anthropic's page "Choosing a model" (platform docs, 21 December 2026). Everyday building on Opus 5.6 at medium, high for hard work. A well-scoped fix or a change built to a clear spec on Sonnet 5.6 at medium. Routine review on Sonnet 5.6 at medium; a sensitive change reviewed on Opus 5.6 at high. Subagents that search, read logs or summarise on Haiku 5.5 or Sonnet 5.6. Name the model each time a helper starts; an unnamed one runs on the main model. A Haiku 5.5 helper's job stays small enough that its prompt never passes 100,000 tokens, where every token starts costing five times as much; a bigger job is split or goes to Sonnet 5.6. Fable 5.2 for a major migration, a large refactor or architecture planning. Code edits and judgment calls stay on the main model. Check the page and the model ids against Anthropic's current docs before changing this rule. The owner moved every job from the 5.5 models to Opus 5.6 and Sonnet 5.6 on 22 December 2026.
- **Effort never goes above high.** If high is not enough, try the next model up at a lower effort.
- **Never switch model or effort inside a running session.** A different model or effort means a fresh session with a short written hand-over. The reason: a switch midway can throw away the cached context and raise the cost of every later turn.
- **Brief precisely and keep context lean.** Every turn re-reads the whole context. Keep only the plugins a project uses switched on: every enabled plugin's skill names and descriptions are loaded on every turn, used or not.
- **Fit the work inside the owner's usage limits.** Split it so each step finishes inside the five-hour window and the weekly limit, never start a step likely to run out midway, and stop only at a clean point (a pull request open, a decision recorded). The owner says when a limit is near; then start nothing new.
- **Never report usage or run times.** No tool can read the owner's limits or how much is used, so never report usage by session or model or warn about limits, and never say how long a session has run; the owner's usage page holds the real figures (the owner, 21 November 2026).
- **Fresh session after a group of four to six pull requests.** Write a short hand-over (what merged, what comes next, open issues, files to read first) and continue in a new session.
- **Two corrections from the owner that do not take mean a fresh start, not a third correction.** When the owner has corrected a session twice on the same point and it still gets it wrong, write a short hand-over that states the point plainly and continue in a fresh session; in a Claude Code project the coordinator starts a new thread with the better brief. The reason: every failed attempt stays in the session and is re-read on every turn, so it keeps pulling the work back (the owner, 7 December 2026, after Anthropic's best practices).

## Planning the work

- **Plan before starting.** List the plan's tasks and mark each one. Parallel: needs no result from another task and changes no file or table another running task changes; start these at once. In order: needs another task's result or touches the same files or tables; start it when that one has merged. Local machine: needs the owner's computer; these run one at a time and never hold up cloud work. One database change in flight at a time. Post the marked list in one message before starting.
- **A brief says what is wanted, not each step.** A thread's brief, a helper's prompt or a scheduled prompt states the outcome, the data to use and how good it must be, the way the owner would tell a coworker; the one doing the work chooses the steps. Limits, approvals and the checks a feature must pass are still written out. The reason: older models needed step-by-step orders, today's do well with a high-level ask (Boris Cherny's tip 6; the owner approved the plan, 26 December 2026).
- **Offer the bigger version, in one line.** When the owner asks for a small fix, do it, and offer the larger job it belongs to with its size in pull requests ("fix this test, or all nine that fail now and then: about three pull requests"); the owner picks. What Claude could not do goes on a short "Too hard last time" list in project memory, with the date and the model, and is tried again when a new model arrives. The reason: each new model does work the last one could not (Boris Cherny's tip 12; the owner approved the plan, 26 December 2026).
- **Build a feature whole: its database change, its code and its screens together.** Plan all three at once and work on them together; the migration still has its own pull request, and the code and screens that use it follow straight after. Never build one part and leave the others for later: a feature is finished only when all its parts are live. The reason: parts built alone piled up into a backlog of database changes and screens (the owner, 26 December 2026).
- **Keep building while you wait.** While a pull request waits for checks or a review, work on the next independent piece on a branch stacked on it. If you can push to only one branch, hand the independent work to a sibling session.
- **A run left to work alone has a finish line, a check, limits and a sign-off.** Before a scheduled task, a `/loop` or a `claude -p` run works unattended, its instructions say what done looks like, the check it runs on its own work, what it may touch (repository, branch, space, tools), what stops it (a turn limit, or stopping at the first failure) and where its result goes; anything that cannot be undone waits for the owner. Watch its first two runs. The reason: once nobody is watching, a wrong assumption is found only the next morning (the owner, 7 December 2026, after Anthropic's best practices).
- **Every unattended run ends with one problem-report line.** A scheduled task, a `/loop`, a `claude -p` run or a note-taker's round closes its last message with `Problem report: none` or `Problem report: <what went wrong, which step, what is left undone>`, so whoever reads the result can pass it on at once. A run that cannot finish says so there instead of ending silently. Where a job's prompt or workflow can be edited by Claude, it carries this line in its instructions. The reason: a run nobody watches fails quietly, and Anthropic's harness post gives unattended runs a problem-report channel for this (the owner, 9 December 2026).

## Checks before code

- **Claude writes the checks, never the owner.** From the owner's own answers, write three to ten plain sentences with names and dates that the feature must pass, and show them in the plan the owner approves.
- **One test per check, written first.** Name it by the check's sentence, run it, see it fail, then build until it passes. A bug fix starts with a test that fails on the code as it stands.
- **Never change an expected answer to make a test pass.** A check that looks wrong goes to the owner as a question; a product choice the owner has not made is asked, not guessed.
- **A test that sometimes fails is never skipped, slowed with a pause or rerun until it passes.** Find the cause, or take it to the owner as a question. The reason: the owner reads only passed or failed, and a rerun until green hides a real bug (the owner, 8 December 2026, after Anthropic's Claude Code team).
- **Test a change the way a real user would.** When a change affects what a person sees or does, use it in a real browser before merging, signed in as each kind of user it touches, and say in the pull request what you did.
- **Keep a short list of named user journeys as a standing check.** Each journey is one test titled by its scene, such as "A customer refunds an order and the owner sees it". Its steps are plain sentences, and its expected answers come from decisions already recorded. A new flow adds a step to a journey, or a new journey, in the same pull request, and a bug that slipped past review gets a journey step or a test that would have caught it.
- **The journeys run on every pull request and once each morning on `main`,** and a failing journey is never retried until it passes. The reason: separate pieces can each pass their own tests and still break what a person does across them, and the morning run points at whatever merged overnight.
- **Every pull request lists what it checked in plain sentences, each with passed or failed,** so the owner can read what the code does without reading code.
- The reason: when the agent that writes the code also writes the expected answers, its tests copy the code, mistakes included.

## Pull requests and review

- **Small pull requests, one goal each.** Combine small changes of the same kind that could each be reverted alone, up to about 400 changed lines and 15 files. Never mix refactors with behaviour changes. A database migration always goes alone. A combined pull request that fails its checks is split, not retried.
- **Every pull request says what changed, why, and how it was checked.**
- **Review follows `docs/code-review.md`, which the repository's CLAUDE.md imports.** Like this file it is a copy of the master, kept current by its robot; what is particular to one repository (its users, required checks, sensitive paths, extra checks) is the section "Code review in this project" of its CLAUDE.md. A repository without the copies is set up with the skill `project-setup` before its first pull request, saying so in one line; where the skill is not available, follow the master's `project-setup.md`, which holds the same steps. The owner never runs a review or opens a second session.
- **Review once per pull request, on the version to be merged,** never after each edit. In a Claude Code project the builder first checks its own finished change once with `/code-review high` (always type the level); outside a project that run is the review itself, as `docs/code-review.md` says. A merge needs a clean review of the head commit and green required checks on that same commit, locked with `gh pr merge --match-head-commit <sha>`.
- **Three rounds that leave a finding unsettled go to the owner.**
- **Outcomes are counted every week.** Each Saturday `.github/workflows/outcomes.yml` in the master counts, for every project, the week to Friday: pull requests merged, review rounds per pull request, those clean at the first review, hours from open to merge, reverts, fixes of bugs that slipped through a review (or that fix a pull request merged the week before), how many reviews planted a fault the tests missed, the old wording still listed in a project's screen-words baseline and the code lines still saying cover, and the size of its CLAUDE.md (words, and lines saying never), each beside last week's, saved in the master's `outcomes/` and shown on the weekly watch page. A pull request that fixes a bug found after its change merged says `Escaped from #N` in its description, naming the pull request that let it through; that pull request joins the reviewer's test set (`code-review.md`, "Testing the reviewer") and, where the project has them, becomes a case in its end-to-end journey tests. The reason: the way of working is judged by what happened to the work, not by how it felt (the owner, 9 December 2026). After four reviews, a further rare corner case becomes an issue and does not hold the merge, unless it touches an area the project's CLAUDE.md names for this (its sensitive areas, when it names none).

## Issues and documents

- **Every problem found becomes a GitHub issue,** fixed now or later. Search first; add to an existing issue rather than duplicate. Write it for the owner: what it is, how it affects the people who use the product, where it is (file and line) and the proposed fix.
- **A pull request that fixes an issue says `Fixes #N`.** Close an issue only when it is fully done: the fix is merged, and checked live where that matters. The closing comment names the pull request and the evidence; if only part is done, say what remains and leave it open.
- **Documentation says what is true.** A change that alters a documented rule or design updates that document in the same pull request; a finished plan is deleted.
- **Keep next-session prompts in the conversation,** not as repository files, unless the owner asks.

## Secrets and safety

- **Never edit shell profiles** (`~/.zshrc`, `~/.zprofile`, `~/.bashrc`). The owner adds keys and exports themselves.
- **A command that touches a secret prints only facts about it:** its length, its host or whether it parses, also when it fails. Try it on a fake value first.
- **Never ask for a secret in the conversation** and never write one into a file, a command's output or a commit.
- **Never run a permanent delete, a force-push to a shared branch or a production write** without the approval the project's CLAUDE.md asks for. Each project also denies these commands, and reading `.env` files, in `.claude/settings.json` (`project-setup.md` lists the rules), because auto mode would let them through.

## Artifacts and pages

- **Everything Claude designs to be looked at uses the owner's cyanotype look**: artifacts, pages, slides, charts, diagrams and documents. Two exceptions: the owner names another style, or the work is a product's own screens, which follow that product's design system.
- **Pages and artifacts carry as little text as possible and show the rest as visuals.** Use tables, charts, diagrams, images and analysis visuals, big numbers, and put any explanation behind a "?" or a hover, so the owner, who reads every page himself, is never faced with long text. Keep the whole point, only the writing is cut (the owner, 21 December 2026).
- **A pull request that builds a system, or changes how its parts work together, links an interactive page that explains it:** the main parts, the key decisions and what was traded away. A fix or a change inside one part needs none. The page holds no secret or real person's data. The reason: the owner sees how it works without reading code, and can ask about it (Boris Cherny's tip 11; the owner approved the plan, 26 December 2026).
- **Fonts:** Newsreader (500 to 600) for headings, Lexend (400 to 600) for everything else, both from Google Fonts.
- **Colours, and no others:** Exposure `#143C7D` page background; Deep wash `#0D2A5C` sunken surfaces (code, inputs, table heads); Overexposed `#2558A8` hover, selection, raised or active surfaces; Chalk `#EAF0F8` main text and lines; Faded print `#93AEDA` secondary text and metadata; Light leak `#9EE6FF` the one accent (primary buttons, links, highlights, live status).
- **See-through versions, not new colours:** thin lines Chalk at 14% opacity; strong lines Chalk at 30%; a background grid Light leak at 7%; panels behind floating controls Deep wash at 86%.
- **Charts that need more series** use lighter and darker steps of these six, never a new hue. The look is the same in light and dark mode.

## In a Claude Code project (cloud only)

These hold when Claude runs as a project: a coordinator in the project chat and one thread for each piece of work.

### The coordinator

- **The coordinator alone talks to the owner in the project chat.** Threads send their questions to the coordinator, never to the owner.
- **One question at a time.** The coordinator puts one question to the owner, waits for the answer, then sends the next. Each question gives what the sources already say, the options as scenes and a recommendation. A big review comes as one page instead.
- **The coordinator chooses each thread's model and effort** by the model rule, and writes a working-rule change into the project's instructions or memory in the same turn.
- **The coordinator checks every lane at each check-in, and every 30 minutes while any build lane runs.** For the 30-minute check it sets itself a reminder, and it nudges at once a pull request that is clean and green but unmerged, or a thread gone quiet with work left. When a thread waits with independent work left, it starts a sibling thread for that work at once.
- **Start a new thread only when it has at least one pull request of work.**

### Threads

- **A thread merges its own pull request** once the review of its head commit is clean and the required checks are green on that commit, unless the owner said they want to see it first or the change drifted from its brief.
- **A ready pull request is merged at once, never left sitting.** As soon as its head commit has a clean review and green required checks, the thread merges it. If the merge has to wait for something else (another pull request, `main` frozen for a migration, a database slot), the thread sets itself a reminder, checks again every 15 minutes and merges the moment it can. The reason: a clean, green pull request sat unmerged for four hours because its thread missed that `main` had reopened (the owner, 8 December 2026).
- **The project's reviewer thread reviews every pull request,** as `docs/code-review.md` says. It wrote none of the code, and it is replaced after about fifteen reviews or one day with a hand-over in project memory.
- **A thread never sits idle behind a check, a review or the owner's computer** while other work can go ahead without lowering quality.
- **A thread writes lasting facts and decisions to project memory in the turn it learns them,** and a hand-over before it closes.
- **A thread commits and pushes its work in progress at every clean point of a long task,** on its own branch. The reason: a cloud thread's sandbox can restart from a fresh clone and lose anything not pushed (the owner, 8 December 2026, after Anthropic's Claude Code projects docs).
- **A cloud thread cannot read the owner's Mac.** For Claude's notes on the Mac it asks the coordinator, who runs one read-only lookup there.

### The owner's Mac from a thread

- **Before telling the owner a step needs their computer, check the repository's visibility** (`gh api repos/<owner>/<repo> --jq .visibility`, from a session that has the repository). A public repository's checks run on GitHub's machines, so the Mac is needed only for what only it can do (production dry runs and migration pushes, browser walk-throughs, local data loads). A check queued while the repository was private is restarted by updating the branch with `main`, not by a re-run. The reason: twice, on 8 and 11 December 2026, Claude said a check needed the Mac while the repository was public (the owner, 11 December 2026).
- **Remote Control has the owner's standing go-ahead.** Open a session when Mac work needs one; never ask whether the owner is at the Mac.
- **The first line handed to a Mac session names the project and the thread,** for example "Rahat, project Main 2, thread: Plan and build the home pages", so its captured history links to the thread.
- **Before each Mac step, say what it is and roughly how long it takes;** run one Mac job at a time, and close the session after the step. A light job just runs; only a heavy one (the full checks or a full build beside Docker, a large data load) looks at free memory first and waits while macOS reports memory pressure (the owner, 22 December 2026, because nearly everything now runs in the cloud). If nothing comes back within ten minutes, check again, send once more, and report. Relay every permission prompt.
