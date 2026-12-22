# agentreview.nvim

Review pending Git changes across repositories and worktrees in Neovim. Pick a checkout in Snacks, read one file at a time, and send comments to the agent you choose.

![demo](demo/demo.gif)

Requires nvim >= 0.10 (`vim.system`, `getregion()`). The changed-file sidebar uses [Snacks Picker](https://github.com/folke/snacks.nvim). Without Snacks, switch files with `]f` and `[f`.

## Install

### lazy.nvim / LazyVim

Add a plugin spec, in LazyVim as `lua/plugins/agentreview.lua` with a leading `return`:

```lua
{
  "m-alekseev/agentreview.nvim",
  dependencies = { "folke/snacks.nvim" },
  cmd = { "AgentReview", "AgentReviewCommit", "AgentReviewComment", "AgentReviewSend", "AgentReviewTarget" },
  opts = {},
}
```

`cmd` loads the plugin the first time you run one of its commands. Optional keys:

```lua
keys = {
  { "<leader>rr", "<cmd>AgentReview<cr>", desc = "Agent review" },
  { "<leader>rh", "<cmd>AgentReviewCommit<cr>", desc = "Agent review commit" },
  { "<leader>rt", "<cmd>AgentReviewTarget<cr>", desc = "Agent review target" },
  { "<leader>rs", "<cmd>AgentReviewSend<cr>", desc = "Agent review send" },
},
```

### vim.pack (nvim 0.12+)

```lua
vim.pack.add({ "https://github.com/folke/snacks.nvim", "https://github.com/m-alekseev/agentreview.nvim" })
require("agentreview").setup({})
```

## Review a feature before committing

Run `:AgentReview` from the workspace root. To launch the same review from a shell, add this function to your shell configuration.

```sh
nr() { nvim -c "AgentReview $1"; }
```

For example, two agents working in parallel might leave these changes.

```text
Changes (4)
▾ repos/web
  ▾ feat/dashboard  worktree
    ▾ src
      Dashboard.vue  M
      chart.ts       A
  ▾ fix/login       worktree
    Login.vue        M
▾ services/api
  ▾ feat/dashboard  local
    handler.go       M
```

1. Run `nr`. The right pane shows one file’s diff. The winbar identifies the branch and file.
2. Press `Ctrl-w h` to focus the sidebar. Press `/` and type `dashboard` to search branch names and paths across all checkouts.
3. Press `Tab` on a branch or matching file to select its entire checkout. Select both dashboard checkouts to leave the login changes out. Press Enter on a file to open its diff.
4. Use `]f` and `[f` to move between included files. Select lines with `V` and press `c` to comment. Use `gl` to inspect the comments before sending.
5. If several agents are running, choose the recipient with `:AgentReviewTarget`. Run `:AgentReviewSend` to send the selected comments.

**Checkout selection and agent selection are independent.** Git does not record which agent made an edit. Changes from two agents sharing the same checkout appear together.

With no checkouts selected, the review includes all changes. Press `Tab` again to deselect a checkout. Deselecting the last one restores the full review. Selection affects file navigation, comment jumps, the comment list and sending. Comments on excluded checkouts survive a send. Use `R` to refresh in place. Starting another review or quitting with unsent comments prompts before discarding them. Drafts live only in this Neovim session.

## How discovery works

```text
nr
└── Current Git root, or current directory outside Git
    ├── Root checkout, if present
    └── Checkouts up to two directory levels below the root
        └── Examples: api/, repos/web/, services/payments/

Each repository → git worktree list --porcelain -z
                → live checkouts with changes in the selected comparison
                → repository / branch / files in Snacks
```

Discovery recognizes `.git` files and directories, including ignored checkouts and initialized submodules. It stops descending at each nested checkout and skips symlinks, `.git`, `.cache`, `.venv`, `venv`, `node_modules`, `vendor`, `build`, `dist` and `target`. A submodule commit change can appear alongside edits inside the submodule.

Git’s registry also finds linked worktrees outside the workspace. Independent clones elsewhere are outside the scan. Pending mode omits missing, duplicate and clean checkouts. Feature mode also checks clean worktrees for committed changes. Branches show `local` for the main checkout or `worktree` for a linked checkout. Detached checkouts show a short commit ID. File markers are `A` added, `M` modified, `D` deleted and `R` renamed.

## Review modes and refresh

These keys work in the diff and the Snacks list. The review stays open even when there are no pending edits.

| Key | Action |
| --- | --- |
| `U` | Toggle eligible untracked files, marked `?`. The header counts hidden new files. |
| `R` | Rescan repositories and worktrees, preserving selections, filters, drafts and the current file where possible. |
| `B` | Toggle between pending edits and the complete feature diff. |
| `gB` | Choose a base for the focused checkout and enter feature mode. Choose Automatic to reset. |

Plain `nr` compares each checkout to its own `HEAD`. Set `show_untracked = false` to start with tracked edits only. While hidden, new files are counted without generating their diffs. `U` always respects Git ignores and the configured exclusions. The legacy `untracked_excludes = { "*" }` starts with untracked files hidden and lets `U` reveal them. Replace the wildcard with explicit patterns for files that must stay hidden.

Feature mode compares the working tree with the merge base of `HEAD` and the selected branch. This includes committed, staged and unstaged changes together. The default comes from each repository’s local `origin/HEAD`. No fetch occurs, so the comparison uses the references already on disk. Check the displayed base and use `gB` for stacked branches. If the base is unavailable or has no common ancestor, the checkout shows a warning and keeps its pending edits.

For a single checkout, use `nr HEAD~3` or `nr origin/master` to compare a revision to the working tree. Use `:AgentReviewCommit HEAD` for one commit. These explicit comparisons support `R` and stay in the current repository. The workspace controls `U`, `B` and `gB` apply to plain `nr`.

### Drafts after a refresh

Comments follow unchanged files, unique matching diff snippets and Git-detected renames within the same checkout. Ambiguous or missing matches appear under **Outdated comments**. Inspect them with Enter in the sidebar or `gl`. To reattach one, select the replacement lines in the diff, press `gc` and choose the draft. The inspection dialog also offers deletion.

Sending skips outdated and hidden comments and keeps them in memory. A failed Git scan leaves the previous review intact.

## Sidebar keys

The sidebar opens automatically for workspaces and multi-file reviews. Toggle it with `<leader>e` in either pane.

| Key | Action |
| --- | --- |
| `j` / `k` | Move down / up |
| `l` / Enter | Toggle a folder or open a file |
| `h` | Collapse the current folder or its parent |
| `/` | Search across branches and paths |
| `Tab` | Toggle a checkout from its branch or any of its files |
| `q` | Hide the sidebar |

## Config

```lua
require("agentreview").setup({
  transport = "herdr",
  send_mode = "submit",
  prompt_template = "Review comments are in {path}",
  clear_on_send = true,
  show_untracked = false,
  untracked_excludes = {
    ".venv/", "venv/", "node_modules/", "dist/", "build/", "target/",
    ".cache/", ".env", ".env.*", "*.key", "*.pem",
  },
  export_retention_days = 7,
  export_max_files = 100,
})
```

- `transport`: `"herdr"`, `"clipboard"`, or a transport table (see below).
- `send_mode` (herdr only): `"submit"` uses `herdr agent prompt`; `"paste"` uses `herdr pane send-text` (no Enter).
- `prompt_template`: one-line prompt sent to the agent; `{path}` is the review file.
- `show_untracked` controls initial visibility. The example hides new files. The plugin default shows them.
- `untracked_excludes`: optional Git exclude patterns for untracked files in each repo, e.g. `{ ".venv/", "*.key" }`. Tracked changes always remain visible.
- `clear_on_send`: drop only the sent comments after a successful send.

## Export lifetime

After a recipient is selected, each send writes a unique Markdown file under `vim.fn.stdpath("cache") .. "/agentreview/exports/"`. The plugin creates the directory on the first send. It creates private files so concurrent reviews can be read independently. The prompt contains the absolute path. The recipient needs access to that filesystem.

Opening a review or sending feedback removes expired plugin exports. The default lifetime is seven days. Without another invocation, the files remain on disk. At the default limit of 100 recent exports, sending stops and drafts stay available. Review old exports or raise `export_max_files`. Both settings take positive integers.

A blocked or explicitly undelivered send removes its new export. An uncertain delivery keeps the file until expiry. Cleanup skips symlinks, subdirectories, unrelated files, old `.git/agent-review.md` files and legacy cache paths.

## Commands

| Command | Action |
| --- | --- |
| `:AgentReview [base]` | Open the diff: without `base`, everything not committed yet (working tree vs `HEAD`, plus visible untracked files); with `base`, everything after `base` (commits made since, staged and unstaged edits; untracked files are not included) |
| `:AgentReviewCommit [rev]` | Open only the changes of one commit (like `git show`); without `rev`, pick from the last 50 commits. Merge commits diff against the first parent |
| `:'<,'>AgentReviewComment` | Comment on the selected lines |
| `:AgentReviewSend` | Export included comments to the private cache and send the prompt via the transport |
| `:AgentReviewTarget` | Re-open the target picker |

## Keymaps (review buffer)

| Key | Action |
| --- | --- |
| `<leader>e` | toggle the changed-file tree |
| `]h` / `[h` | next / previous hunk in this file |
| `]f` / `[f` | next / previous file |
| `c` (visual) | comment on the selection (`V` linewise, `v` characterwise) |
| `c` (on a comment) | edit comment |
| `dc` | delete comment |
| `]r` / `[r` | next / previous comment |
| `gl` | list comments, including outdated drafts, in quickfix |
| `gc` (visual) | reattach an outdated draft to the selection |

In the comment input: `<CR>` saves, `<Esc>` cancels, `<S-CR>` inserts a newline.

A selection must stay inside one file.

Comment line numbers are side-aware: new-file numbers for added and context lines, old-file numbers for removed lines.

## Targets

Workspace reviews export the absolute file path and branch for each comment. The target is chosen per Neovim session and workspace root. A transport can mark candidates as `preferred`; the first preferred candidate (or the only candidate) is used without asking. Otherwise `vim.ui.select` opens. `:AgentReviewTarget` always opens the picker, and the choice is kept in memory. If the saved target is gone, the default is chosen again.

The herdr transport lists all agents, those whose `cwd` or `foreground_cwd` is inside the workspace root first. Labels read `<cwd> · <name or session title> [status] <pane id>`.

## Highlight groups

All link to built-in groups by default and can be overridden.

| Group | Default link | Used for |
| --- | --- | --- |
| `AgentReviewAdd` | `Added` | gutter bar on added lines |
| `AgentReviewDel` | `Removed` | gutter bar on removed lines |
| `AgentReviewAddWord` | `DiffAdd` | changed words on the added line of a changed pair |
| `AgentReviewDelWord` | `DiffDelete` | changed words on the removed line of a changed pair |
| `AgentReviewComment` | `DiagnosticInfo` | comment text above a block |
| `AgentReviewRange` | `Visual` | commented range |

## Transport interface

```lua
{
  name = "mine",
  list_targets = function(ctx) end, -- ctx = { repo_root }; returns { { id, label, status } }, status: idle|working|blocked|unknown
  resolve = function(id) end,       -- target table, or nil if gone
  send = function(target, text) end, -- returns ok, err; err.code == "blocked" keeps comments
}
```

## Verified facts (nvim 0.12.6, herdr 0.9.5)

- herdr prints a JSON envelope: `{"id", "result"}` on success, `{"error": {"code", "message"}, "id"}` with exit 1 on failure.
- `agent list` → `result.agents`, `agent get` → `result.agent`; fields used: `pane_id`, `terminal_id`, `agent`, `display_agent`, `name`, `terminal_title_stripped`, `agent_status` (`idle|working|blocked|done|unknown`), `cwd`, `foreground_cwd`.
- `herdr agent prompt --help` documents `agent_blocked` for a blocked agent. The error JSON for it and a successful `agent prompt` were not exercised (unverified).
- Whether `terminal_id` survives moving a pane across workspaces is unverified; the herdr transport re-resolves by `terminal_id` when the pane id is stale.

## Tests

```sh
nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/ {minimal_init='tests/minimal_init.lua'}"
```

Requires plenary.nvim and snacks.nvim under `~/.local/share/nvim/lazy/`.

## Regenerate the demo

```sh
vhs demo/demo.tape
```

Requires [vhs](https://github.com/charmbracelet/vhs). `demo/setup.sh` builds a scratch repo in `/tmp/agentreview-demo`, and `demo/init.lua` is a minimal config using the clipboard transport. Set `DEMO_EXTRA=/path/to/file.lua` to load a colorscheme setup file into the demo.
