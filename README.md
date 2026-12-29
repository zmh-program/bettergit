![Better Git on macOS with projects, pull requests, a code diff and a file outline](.github/assets/banner.png)

**Better Git** is a Mac app for reading code changes. It folds away the lines that only look different, so you read the ones that changed something.

It works from the Git repositories you already have. Open any pull request without checking out a branch or touching your working tree. Better Git only reads. You comment, approve and merge on GitHub, and a right-click opens a file, worktree or project in your editor.

## Read only what changed

![1. Smart Reading. Four line-wrapping changes fold into one row above lines 385–388 of index.ts](.github/assets/smart-reading.png)

A formatter can bury a small edit in red and green. **Smart Reading** folds lines that hold the same code in a new layout into one row, and the toolbar counts what is left to read. In the file above, 46 of 70 changed lines fold. In a Prettier commit with 3,488 changed lines of production code, 1,241 fold and 25 files need no reading at all.

| Kind | By default |
| --- | --- |
| **Formatting** | New spacing folds. New line breaks fold in TypeScript, JavaScript and JSON. |
| **Imports** | Names reordered inside a TypeScript or JavaScript import fold. Reordered imports stay open. |
| **Blank lines** | Three or more added or removed in a row fold. |
| **Moved code** | Both places stay open, each with a link to the other. |

When in doubt, it leaves the code open. Lines with JSX tags, lines that moved under a new `if`, and lines with a review comment or an Agent note all stay in view. Search and copy still include everything that is folded.

Click a row or press **I** to open it, and press **D** for the exact diff. The glasses in the toolbar set each kind to Off, Safe or All. Formatting is compared in Swift, TypeScript, JavaScript, Java, Kotlin, Go and JSON. All of this happens on your Mac, without Agent.

## Read one feature across repositories

![2. Across Repos. A pull request from alice-ios and one from alice-monorepo on one page](.github/assets/across-repos.png)

The inbox lists the open pull requests of all your projects. ⌘-click the ones that belong together, such as an app and its API, and read them as one page. Each PR is a chapter with its own description. They share one file list and one count of lines to read, and **⇧J** and **⇧K** move between them.

This also works for commits, branches and worktrees within a project.

## Let Agent explain the rest

![3. Agent. A note below six lines of code explains what they do, and bells mark the files that matter](.github/assets/agent.png)

Open a PR or commit and press **G**. [Agent](#agent-setup) suggests which files to read first and explains the tricky parts right in the diff. Notes appear as Agent reads. Better Git checks each quote against the changed lines before showing it.

Press **A** or **⇧A** to move between notes. Agent can also link related changes across files. If one file starts a task and another cancels it, press **L** to follow the link between them and **L** again to return.

For a closer look, select a passage or open a file on its own and press **⌥⌘E** (up to 32 KB). In a diff with nothing selected, Agent explains the current file’s changes, using an excerpt for a long diff. You can also read translations of PR descriptions and comments alongside the originals.

## See what worktrees and changes are made of

![4. Worktrees and Stats. Disk space of 29 worktrees by category, and a change counted by production code, tests, migrations, docs and lockfiles](.github/assets/worktrees-stats.png)

**Worktrees** shows the uncommitted changes in each one and the disk space it takes, split into dependencies, build output, bundles, caches and everything else. Open one to read its uncommitted changes or its commits since the base branch.

**Production** counts a change without tests, migrations, generated files, lockfiles and docs. Check any of them to add it back, or press **X** to hide the files that are not counted.

## Open a better reader

![5. Open a better reader. A Dock with the icons of Codex, Claude Code, Antigravity and Better Git, which is the largest](.github/assets/open-a-better-reader.png)

Better Git reads files, commits and diffs directly from the repositories on your Mac. It can show up to 50,000 lines and 2 MB on one page. When a PR needs commits you don't have, Better Git fetches them into a separate cache.

Ask Codex, Claude Code or Antigravity to open a GitHub link and the PR, commit or file appears in Better Git. To make Better Git the default reader for those requests, add one rule.

1. [Install](#install) the `bgit` command.
2. Add the rule to the file your tool reads in every project. Create the file if you don't have it.

   ```md
   Open GitHub pull request, commit and file links with `bgit '<url>'`.
   ```

   | Tool | File |
   | --- | --- |
   | [Codex](https://developers.openai.com/codex/guides/agents-md) | `~/.codex/AGENTS.md` |
   | [Claude Code](https://code.claude.com/docs/en/memory) | `~/.claude/CLAUDE.md` |
   | [Antigravity](https://antigravity.google/docs/rules) | `~/.gemini/GEMINI.md` |

3. Start a new session and ask the tool to open a link, such as `https://github.com/owner/repo/pull/42`. Depending on your settings, it may ask before it runs `bgit`.

The link can point to the repository you are working in or to any project you have added to Better Git. Links you click yourself, and other pages such as issues, still open in your browser.

The same commands work in a terminal.

```sh
bgit 'https://github.com/owner/repo/pull/42'  # a PR, commit or file link
bgit .                                        # this repository
bgit pr 42 43                                 # pull requests, one after another
bgit commit HEAD~1 HEAD                       # commits
bgit worktree                                 # uncommitted changes in this worktree
bgit file README.md --ref main                # a file at any revision
```

`bgit -C /path/to/repo pr 42` opens a PR from another repository.

<details>
<summary>Let an external agent leave notes in the diff</summary>

In Antigravity or another MCP client, add one of these commands as a local stdio server. Replace the path and revision with your own. Each server reads one fixed comparison. Reconnect to pick up a new revision.

```sh
bgit -C /path/to/repo mcp pr 42
bgit -C /path/to/repo mcp pr 42 --commit SHA
bgit -C /path/to/repo mcp commit HEAD
```

> Trace what happens when an upload is cancelled and retried. Annotate the lines that control the retry, link them to the cancellation path, and open the review in Better Git.

The agent can read the diff and surrounding code, prioritize files, link notes, translate the PR description and write a guide. The `open_review` tool brings up the same comparison in Better Git. These tools save notes locally and never post to GitHub.

</details>

## Also in the app

- Step through the commits of a PR with **{** and **}**, or combine adjacent ones into one diff.
- Swipe between two versions of an image. Read PDFs, Word and Markdown files with their changes marked.
- Press **⌘K** to open any project, PR or file, or paste a commit SHA.

## Install

You need macOS 15 or later, Git and a Swift 6.2 toolchain.

```sh
git clone https://github.com/zmh-program/bettergit.git
cd bettergit
./build.sh --install-cli
open "./Better Git.app"
```

Drag a repository into the sidebar to add it. Pull requests need a GitHub remote and the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`.

`--install-cli` links `bettergit` and `bgit` into `~/.local/bin`. Make sure that directory is on your `PATH`. Leave out the flag to build only the app.

### Agent setup

Agent is optional. Open **Settings** with **⌘,** and choose **DeepSeek**, **Codex** or **Claude Code**. Better Git remembers the model, reasoning effort and instructions for each one. All three share the same output language. Choose **Original** to keep the source language and turn off translation.

For **Codex** or **Claude Code**, install the corresponding CLI and sign in from your terminal. Leave the model blank to use the CLI default. Codex also reads your global `~/.codex/AGENTS.md`.

<details>
<summary>Set up Agent with a DeepSeek API key</summary>

Install Node.js 24.9.0 or later. Better Git looks for Node in `/opt/homebrew/bin`, `/usr/local/bin` and `~/.local/bin`. Its read-only integration requires the exact package version below.

```sh
npm install -g --prefix "$HOME/.local" @deepseek-ai/dsh@0.2.2-rc.1
DSH_HOME="$HOME/.dsh" "$HOME/.local/bin/dsh" web
```

In the local web app, open **Settings → Models → DeepSeek**, enter your API key and click **Apply**. Stop the server with **Ctrl+C**. Open a PR in Better Git and press **G** to request a guide.

</details>

<details>
<summary>Prepare PR guides in advance</summary>

Run `bgit warm` in the repository to prepare a guide without opening a window. Use `--agent` to load that agent’s saved settings, including your instructions. The app reuses the guide when the PR revision, language and settings match.

```sh
bgit warm pr 42 --agent codex
bgit warm pr 42 --agent claude --effort high
bgit warm pr 42 --language en
```

The last command uses the default DeepSeek Flash settings. To prepare guides in the background while Better Git is running, enable **Prepare PR guides automatically** in Project Settings. This is off by default. Automatic guides always use DeepSeek Flash and appear with the default DeepSeek settings selected.

</details>

Better Git saves completed reviews and each external MCP update on your Mac. You can revisit cached notes offline for 90 days after the last update. If the PR’s base or head changes, Better Git keeps the old notes off the new diff.

## Keys

| Key | Action | Key | Action |
| --- | --- | --- | --- |
| **D** | Smart Reading or exact diff | **I** | Open or fold the next group |
| **J** **K** | Next or previous file | **⇧J** **⇧K** | Next or previous chapter |
| **N** **P** | Next or previous change | **C** **⇧C** | Next or previous comment |
| **]** **[** | Next or previous list item | **}** **{** | Next or previous commit |
| **V** | Mark viewed and continue | **E** | Combined or each commit |
| **S** | Side by side | **M** | Rendered or source |
| **X** | Hide files not counted | **F** | Focus on code |
| **G** | Start or stop a guide | **T** | Changes or conversation |
| **A** **⇧A** | Next or previous Agent note | **L** | Jump between linked notes |
| **⌥⌘E** | Explain selection or file | **⌥⌘T** | Show or hide description translation |
| **/** | Find in changes | **O** | Open on GitHub |
| **⌘K** | Go to anything | **⌥⌘C** | Copy with path and lines |

Press **?** in the app to see them all.

## What leaves your Mac

History, files and diffs are read from local Git, with hooks and filters turned off. Discussions and PR details come from GitHub through `gh`. Commits you don't have yet go into a separate cache, and PRs you have opened stay readable offline.

When you ask [Agent](#agent-setup) for a guide, explanation or translation, the selected provider receives your instructions and the relevant text and code. This can use your CLI account quota or API credits. Automatic guides send PR details and code excerpts to DeepSeek and use API credits. External MCP clients use their own provider and permissions. Check that you can share the code before enabling a review.

## License

The source code is available under the [MIT License](LICENSE). The app icon and README images are excluded.
