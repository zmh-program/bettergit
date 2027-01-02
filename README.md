![Better Git on macOS with projects, pull requests, a code diff and a file outline](.github/assets/banner.png)

**Better Git** is a native GitHub reader for macOS and iPhone. Go straight to the diff and read each review comment beside the lines it discusses.

[Build for macOS](#macos) · [Build for iPhone](#iphone)

![1. macOS and iPhone. A TypeScript signature change on Mac and a review comment beneath the code on iPhone](.github/assets/macos-iphone.png)

**On iPhone**, open a PR from your inbox or paste its GitHub link into search. Tap the comment button to jump to the next open thread. Pinch to resize the code. Tap the checkmark to mark the file as viewed and jump to the next unread file.

**On macOS**, read a PR from local Git without switching branches. In the example above, the exported function `getMemoryDateKey` now takes an object. Which callers still pass a string? **Semantic Diff** lists the places to check.

<details>
<summary>Find a change and read offline on iPhone</summary>

Enter `owner/repository#123` in search to open a PR. Use **Outline** to jump to a file, comment or commit. Hold the comment button and choose **All Comments** to browse the discussion.

Better Git saves the diffs and comments you open on this iPhone. When you’re signed in, **Download Inbox for Offline** can preload up to ten unread PRs as the inbox updates.

</details>

<details>
<summary>Read a dependency update or migration on macOS</summary>

Open `pnpm-lock.yaml` to see which packages changed version. In a SQL migration, dropped columns and type changes come first. Press **M** to switch between the summary and the source.

</details>

## Read one feature across repositories

![2. Across Repos. A pull request from alice-ios and one from alice-monorepo on one page](.github/assets/across-repos.png)

When a feature spans an app and its API, **⌘-click** both PRs in the Mac inbox. Each keeps its own description. You get one file list and one count of lines to read. Move between PRs with **⇧J** and **⇧K**.

Open a single PR and press **R** to mark it **Reviewed** on your Mac. After the next push, choose **Since Your Review** to see what changed. Marking a PR never approves it on GitHub.

<details>
<summary>More ways to read on Mac</summary>

- Step through a PR’s commits with **{** and **}** or combine adjacent commits into one diff.
- Read several commits, branches or worktrees from one project together. Right-click a file, worktree or project to open it in your editor.
- Swipe between two versions of an image. Read PDFs, Word and Markdown files with their changes marked.
- Press **⌘K** to open a project, PR or file, or paste a commit SHA.

</details>

## Let Agent explain the rest

![3. Agent. A note below six lines of code explains what they do, and bells mark the files that matter](.github/assets/agent.png)

On macOS, press **G** on a PR or commit. [Agent](#agent-setup) suggests where to start and explains tricky passages in the diff. Better Git checks each quote against the changed lines before showing a note.

If one file starts a task and another cancels it, press **L** to follow a link between them and **L** again to return. **A** and **⇧A** move between notes.

<details>
<summary>Explain a selection or translate a discussion</summary>

For a closer look, select a passage or open a file on its own and press **⌥⌘E** (up to 32 KB). In a diff with nothing selected, Agent explains the current file’s changes, using an excerpt for a long diff. You can also read translations of PR descriptions and comments alongside the originals.

</details>

## See where the space goes

![4. Worktrees and Stats. Disk space of 29 worktrees by category, and a change counted by production code, tests, migrations, docs and lockfiles](.github/assets/worktrees-stats.png)

Find the worktree taking up space and see how much belongs to dependencies, builds, bundles and caches. Open it to read uncommitted edits or compare its commits with the base branch.

**Production** counts additions and deletions without tests, migrations, generated files, lockfiles or docs. Add any category back, or press **X** to hide excluded files.

## Open a better reader

![5. Open a better reader. A Dock with the icons of Codex, Claude Code, Antigravity and Better Git, which is the largest](.github/assets/open-a-better-reader.png)

Ask **Codex**, **Claude Code** or **Antigravity** to open a GitHub link in Better Git. The `bgit` command opens the PR, commit or file from your Mac’s repositories. Text previews show up to 50,000 lines or 2 MiB per file.

<details>
<summary>Make Better Git the default reader for agent requests</summary>

1. [Install](#macos) the `bgit` command.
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

The link can point to your current repository or any project you have added to Better Git. Links you click yourself, and other pages such as issues, still open in your browser.

</details>

<details>
<summary>Open from the terminal</summary>

```sh
bgit 'https://github.com/owner/repo/pull/42'  # a PR, commit or file link
bgit .                                        # this repository
bgit pr 42 43                                 # pull requests, one after another
bgit commit HEAD~1 HEAD                       # commits
bgit worktree                                 # uncommitted changes in this worktree
bgit file README.md --ref main                # a file at any revision
```

`bgit -C /path/to/repo pr 42` opens a PR from another repository.

</details>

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

## Start with the source files

![6. Code First. The source folder opens in front of folded tests, yarn.lock and node_modules.](.github/assets/code-first.png)

Open a mixed PR on Mac and the source comes first. Better Git automatically folds tests, lockfiles and generated code, including tracked files in `node_modules/`. Click any file header to read the full diff.

## Install

Clone the repository once for either app.

```sh
git clone https://github.com/zmh-program/bettergit.git
cd bettergit
```

### macOS

You need macOS 15 or later, Git and a Swift 6.2 toolchain. From the [cloned repository](#install), run the build script.

```sh
./build.sh --install-cli
open "./Better Git.app"
```

Drag a repository into the sidebar to add it. Pull requests need a GitHub remote and the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`.

`--install-cli` links `bettergit` and `bgit` into `~/.local/bin`. Make sure that directory is on your `PATH`. Leave out the flag to build only the app.

### iPhone

Use Xcode with the iOS 26 SDK or later. From the [cloned repository](#install), open the included project.

```sh
open 'iOS/Better Git.xcodeproj'
```

Select the **Better Git** scheme and run it on an iPhone or simulator with iOS 26 or later. For a physical device, select your team under **Signing & Capabilities** and choose a unique bundle identifier.

Choose **Continue Without an Account** to read public repositories. For private repositories, sign in with a read-only personal access token or choose **Use Your Own GitHub App**.

### Agent setup

Agent is optional. On macOS, open **Settings** with **⌘,** and choose **DeepSeek**, **Codex** or **Claude Code**. Better Git remembers the model, reasoning effort and instructions for each one. All three share the same output language. Choose **Original** to keep the source language and turn off translation.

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

<details>
<summary>Mac keyboard shortcuts</summary>

| Key | Action | Key | Action |
| --- | --- | --- | --- |
| **J** **K** | Next or previous file | **⇧J** **⇧K** | Next or previous chapter |
| **N** **P** | Next or previous change | **C** **⇧C** | Next or previous comment |
| **]** **[** | Next or previous list item | **}** **{** | Next or previous commit |
| **V** | Mark viewed and continue | **E** | Combined or each commit |
| **S** | Side by side | **M** | Switch between preview and source |
| **X** | Hide files not counted | **F** | Focus on code |
| **G** | Start or stop a guide | **T** | Changes or conversation |
| **A** **⇧A** | Next or previous Agent note | **L** | Jump between linked notes |
| **⌥⌘E** | Explain selection or file | **⌥⌘T** | Show or hide description translation |
| **/** | Find in changes | **O** | Open on GitHub |
| **⌘K** | Go to anything | **⌥⌘C** | Copy with path and lines |
| **R** | Mark as Reviewed | **?** | Show keyboard shortcuts |

</details>

## What leaves your device

**On macOS**, Better Git reads history, files and diffs from local Git with hooks and filters turned off. PR details and discussions come from GitHub through `gh`. Missing commits go into a separate cache.

**On iPhone**, Better Git requests code and discussions directly from GitHub. The app stores your token in Keychain. Each device manages its own reading history and cache. Older cached content may be removed to make room.

Better Git is read-only on GitHub. Open GitHub to comment, approve or merge.

When you ask [Agent](#agent-setup) for a guide, explanation or translation, the selected provider receives your instructions and the relevant text and code. This can use your CLI account quota or API credits. Automatic guides send PR details and code excerpts to DeepSeek and use API credits. External MCP clients use their own provider and permissions. Check that you can share the code before enabling a review.

## License

The source code is available under the [MIT License](LICENSE). The app icon and README images are excluded.
