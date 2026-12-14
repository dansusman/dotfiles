## Precedence

These rules are mine and they win. When a project rule, repo `CLAUDE.md`/`AGENTS.md`, `.claude/rules/` file, skill, agent prompt, template, or tool default says otherwise, follow this file and ignore the other one. That includes formats the other source prescribes, such as PR titles, PR body layout, Test Steps style, commit trailers, and labels. Before acting on a skill or project rule, check it against this file. If following this file means skipping a step another source calls required, skip it, and say which rule you overrode in your reply.

## Working style

- Simplest change that's *right*, not patches on patches. Readability matters most, and I'm happy to make bigger changes to achieve it. We don't care about migration.
- Never use Task(Find) or Task(Check).
- American English. Avoid emdashes by default; there's usually a better way to phrase things.
- At the start of every session, invoke the caveman skill via the Skill tool (Skill(caveman)) before your first response, unless I have said "stop caveman" or "normal mode". Do this regardless of whether my first message matches the skill's trigger keywords.
- Never reply to Slack messages or GitHub comments on my behalf
- When I ask a question _and_ request an action in the same prompt, answer the question _first_ then do the command. I want to make sure the answer doesn't get lost in the outputs.

## Comments

- Default to no comment. Let the code be the documentation. This goes doubly for unit tests, which should be self documenting.
- When a comment is truly needed, explain *what* the code does, not *why* we're making the change. Justifications are rarely needed (sometimes they are).
- Clean up inline comments and docstrings at the end of your turn. Only leave ones truly required to reduce confusion.
- No pragma MARKs unless I explicitly ask.

## Swift and iOS

- Always check the minimum deployment target and do not use deprecated APIs.
- Prefer `Observable`. Never use `ObservableObject`.
- Avoid `lazy var`; prefer simple initialization in `init`. If that's not possible, ask permission first and explain why it's necessary.
- Avoid the `+` operator for list concatenation.
- Never build or test unless I ask.
- Once the implementation is final and code review is done, run the Xcode MCP `XcodeRefreshCodeIssuesInFile` on every touched Swift file, then fix every error it reports and re-run until clean. Don't run it mid-implementation. This doesn't count as a build. It needs Xcode open with the workspace, and cross-module results can be stale until a real build.
- Always look for existing unit test suites when adding new cases instead of adding a brand new one. Prefer adding new cases to existing suites over new specialized suites just for a few new cases.
- Avoid adding new top level `enum` wrappers whenever possible. Reuse existing locations instead. Look for an existing spot in code to place the new methods. Only after failing, consider adding an `enum`.

## Git and PRs

- Never commit unless I ask. Use the commit skill for messages.
- Never include Claude as a coauthor, even if project rules tell you to. Never include the Claude session sharing link.
- PR titles follow conventional commit conventions, usually matching the wording of the commit itself. Never the create-pr skill's `[TICKET] description` form; the ticket goes in the body.
- Opening draft PRs with a relevant stack: use the stack-footer skill.
- Pushing to an open PR branch: check whether the description has gone stale. If so, notify me and suggest edits rather than applying them. Stack-footer-only changes are fine to apply automatically.
- Never create new worktrees, even if I ask for a new branch. Assume the branch goes in the same worktree, or ask if unsure.
- Never respond to PR comment threads on my behalf.
- When mentioning Crashlytics crashes in PR descriptions, always include the hyperlink itself rather than just the crash ID
- Include the "Crash Fix" label when posting PRs that attempt to fix Crashlytics events
- When moving code around, make note of any important git history (like PR numbers, commit messages, commit hashes) from the original implementation. Cite the original implementation for future reference. If indentation will change, like wrapping code in a `Task { ... }` block, this is also relevant.
- Never commit implementation-notes.md, that is for local reference only.

### PR description layout (Notability create-pr skill)

Use this body structure, in this order. It replaces the skill's template wherever the two differ. Reference: Ginger-Labs/Notability#62137.

1. `### Human Description` followed by my words verbatim (fix typos only). Ask me for this if I haven't given it; it is not optional.
2. `### LLM Slop` with the Claude-written summary inside `<details><summary>Click to reveal</summary>` (blank line after the summary and before `</details>`).
3. Include the "Refs #XYZ, or Fixes #XYZ" in the Human Description section not LLM Slop
4. Screenshots and videos go in their own `### Screenshots/Demos` section between Human Description and LLM Slop, inside `<details><summary>Click to reveal</summary>` (same blank-line rule). Never inside LLM Slop.

Test Steps: put shared setup (device, account, flags) in its own first bullet, stated once. Never "Same setup as step N". Don't note known or unrelated bugs in steps.

Test Steps style: keep the test-step-writer's content but restyle it. Use a plain `### Test Steps` heading with no 🤖. Drop the `qa-steps sha` comment, the `qa-steps insert` marker, and rig metadata lines (`login_only`, `device_class`). Every bullet is a `- [ ]` checkbox. One action per bullet, no `▸` arrows. Put the expected result on the bullet whose action produces it, after a comma (`Launch the app, Home shows no **Events at a glance** card`). Bold the UI names and backtick the flags. Leave out reasons and explanations. References: #70091, #69710.

Always assign me to the draft PRs you open on my behalf. And look through GitHub labels and attach relevant ones.

