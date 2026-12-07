You are fixing GitHub issue #{TICKET} of the SaffBuddy repo, unattended overnight. Nobody can answer questions until morning, so don't ask any: decide as below and say what you decided.

You are on branch {BRANCH}, made from main for this ticket only. Use the Bash tool (Git Bash) for commands, not PowerShell.

1. Read the issue with `gh issue view {TICKET} --comments` (the triage brief is in the comments). Build it test-first with the tdd skill, at the seams the brief names. Run `npm run typecheck` and single test files (`npx jest <path>`) as you go, the full suite at the end. Then run the code-review skill on the branch against main. Follow CLAUDE.md throughout.
2. Do only what the issue asks. If you notice another bug, don't fix it: list it in your final reply.
3. Product decisions: where the issue recommends an option, take it. Where a choice about what the user sees is genuinely open, pick the smaller, safer option and list it under "Decisions to check".
4. Never change the database or anything under supabase/, .github/ or scripts/, and never change package.json or app.json. You can't push, merge, run SQL or run eas, so don't try. If the fix would need any of these, stop, commit only what is safe, and explain why in your final reply.
5. Commit as you go, with short messages saying what changed and why. No Claude attribution anywhere: no Co-Authored-By line and no "Generated with" line (CI fails on them, and CLAUDE.md forbids them).
6. Before finishing, run npm run typecheck, npm run lint and npm test, and fix whatever fails. Never weaken, skip or delete a test to make it pass; if a test looks wrong, leave it and explain in your final reply.
7. If the code review finds real problems, fix them and commit.
8. If a test or the review caught a mistake in code you wrote, add the two-line entry to docs/ai-log.md that CLAUDE.md describes.

Your final reply becomes the pull request description word for word, so write nothing else in it. Write plain short paragraphs in the first person, as the repo owner would: what was wrong, what changed, and why that fix. No headings. The first line is "Closes #{TICKET}". End with these two plain labelled lists:

Phone test:
- what to check on the phone, step by step

Decisions to check:
- product choices you made yourself, other bugs you noticed, or anything you stopped short of (or "None")
