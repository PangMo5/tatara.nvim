# tatara.nvim

Review GitHub pull requests with native Neovim windows, source buffers and your existing editor configuration. A persistent Swift backend handles `gh`, immutable revisions, difftastic, caching and validated review writes.

Tatara keeps its review workspace and interaction flow on native Neovim buffers and windows. `tatara` opens that workspace from the current directory and uses your editor configuration; it requires Neovim. The UI is not a generic buffer list or a separate terminal renderer.

![Native Neovim review workspace](docs/images/neovim-review.png)

## Requirements

This branch targets macOS 27 for Swift Serialization. Use `main` for the general release track.

- Neovim nightly, currently 0.13+, with your preferred editor configuration.
- macOS 27+, Xcode 27.3 / Swift 6.4.4 for the backend build.
- `git`, `gh` and `difft` on PATH. Authenticate `gh` for the repository's host.

## Install

Choose an installation method. All methods use the Swift backend built from source.

**vim.pack** with PackSpec support in current Neovim nightly

```lua
vim.pack.add({
  'https://github.com/OXY2DEV/markview.nvim',
  { src = 'https://github.com/PangMo5/tatara.nvim', version = 'pangmo5/personal-macos27' },
})
```

**lazy.nvim**

```lua
{ 'PangMo5/tatara.nvim', branch = 'pangmo5/personal-macos27', cmd = 'Tatara', opts = {} }
```

Both managers build the backend on install and update. Open `:Tatara demo` to try the workspace, or run `:Tatara` from a GitHub repository to start a review.

**Terminal launcher and native start package**

```sh
git clone --branch pangmo5/personal-macos27 https://github.com/PangMo5/tatara.nvim.git
cd tatara.nvim
swift Scripts/Tatara.swift build release
swift Scripts/Tatara.swift install-local
```

Add `~/.local/share/tatara/local/bin` to PATH. The installer also makes `:Tatara` available on the next Neovim startup.

See the [installation guide](docs/INSTALL.md) for toolchain selection, updates, manual plugin loading, and `:checkhealth tatara`.

## Open a review

Open a PR from any directory by pasting its URL or specifying the repository and number.

| In a running Neovim | In the terminal |
| --- | --- |
| `:Tatara https://github.com/OWNER/REPO/pull/123` | `tatara https://github.com/OWNER/REPO/pull/123` |
| `:Tatara --repo OWNER/REPO --number 123` | `tatara --repo OWNER/REPO --number 123` |

For GitHub Enterprise Server, paste the full PR URL or add `--host HOST` to the flags. Both entry points use the account that `gh` selects for that host.

With the terminal launcher installed, run these commands from a repository.

```sh
cd /path/to/repository
# Resume a recent review or open a pull request for this checkout.
tatara
# Open a particular PR in this repository.
tatara --number 123
# Review commits and saved worktree changes before pushing.
tatara --local-base origin/main
# Review committed changes only.
tatara --local-base origin/main --no-worktree
# Synthetic data; no forge writes.
tatara --demo
# Detailed repository selector, including additional pages and forge queries.
tatara --list
tatara --issues
# Optional editor overrides; the default inherits your configuration.
tatara --language ko --files-view list --sidebar-width 40 --wrap off
```

With any installation method, `:Tatara` focuses an open review or offers to resume a recently viewed PR. On a first visit it opens the branch's PR or the repository's PR selector. Use `:Tatara resume` to return to the last PR directly, `:Tatara 123` for a specific PR, or `:Tatara list` and `:Tatara issues` for detailed selectors with search, filters, presets and pagination. Ctrl-p is the quick switcher. Startup commands wait for `VimEnter` callbacks so session restoration runs before the review tab opens.

### Local reviews

Run `:Tatara local origin/main` inside a Git checkout to compare the saved worktree against the merge base of `origin/main` and `HEAD`. The diff includes commits, staged and unstaged edits, and unignored new files. Pass any local Git revision as the base. The comparison uses locally available objects and works without a remote or GitHub authentication.

If staged and unstaged edits overlap, the snapshot shows the saved file as it exists on disk under Git's normal clean rules. Save any Neovim buffers that should be included. Tatara captures an immutable Git snapshot using a temporary index and leaves the original files, staging and branch refs intact. Use `:Tatara refresh` to capture the latest contents. Add `--no-worktree` to compare committed changes through `HEAD` only.

Use `c` on a source line or visual range and `:write` to save a local comment. `:Tatara drafts` opens the saved comments and an editable summary. Press `y` in the comments pane or use `:Tatara export clipboard` to copy Markdown for a coding agent. The export includes both commit IDs and the exact source path, side and line range, including the old path for a comment on a renamed file. `:Tatara export markdown` opens it in a buffer and `:Tatara export json` opens structured data. Tatara saves the comments locally and restores them when you reopen the same commit pair.

## Native editor behavior

- Files, the PR overview and the two diff sides are real Neovim windows. Use your normal window navigation; Tatara installs no global navigation mappings.
- Closing a review's content split restores it with the same buffer and view. Resize the splits with Neovim's window commands or use `:Tatara close` to close the review.
- Ordinary buffer navigation keeps unrelated buffers out of review panes. Native jumps within the reviewed sources and projections still work.
- Difftastic owns structural alignment and changed-token emphasis by default. Native extmarks, virtual filler and folds display that alignment in immutable file buffers; the line-diff engine does not replace it. Set `diff = { engine = 'native' }` to explicitly choose Neovim's diff engine.
- The root opens a combined structural diff. Narrow file views show both source sides in a unified projection. Every source row retains its immutable path, side and line for comments; Enter opens the corresponding ordinary file buffer for your configured LSP. Projections are derived review views and are not attached to a language server as fictitious files.
- The PR summary stays above Files, with semantic colors for status, branches, directories and change counts. Moving the Files cursor previews that file or directory without moving focus; Enter opens the true source buffer. Paths stick in the content winbar. Switch Overview/Diff/Discussion/Checks with `g[` / `g]`, clickable headings, or `<LocalLeader>1` / `2` / `3` / `4`.
- The head source uses a real, detached immutable worktree path. Existing FileType, BufRead, LspAttach, Tree-sitter and diagnostic configuration continue to work normally. Base sources use their own immutable worktree paths too; neither revision starts a Tatara-owned language server.
- Diff previews abbreviate very long lines with an ellipsis. Press Enter to open the complete source line. Files with very long lines initially open without wrapping, and `gw` can toggle wrapping in the source view.
- Native `/`, `n`/`N`, motions, folds and jumplist behavior remain Neovim's responsibility in source buffers. Files `/` opens a path picker, and `g/` searches immutable PR contents.
- With MiniPick already configured, Files `/` uses its existing layout, mappings and preview UI with asynchronous FFF ranking and exact Unicode match highlights. Other editors use their standard UI provider; a custom `picker` can implement the same cancellable query contract. Content search offers plain text, regex and fuzzy modes.
- In MiniPick content search, Ctrl-q retains matches in the review's location list. Use `:lnext`, `:lprev` and `:lolder` to navigate matches and prior searches.
- Initial source focus goes to the first changed line; exact content-search targets take priority.
- Tatara starts no LSP servers, changes no LSP capabilities and does not configure diagnostics. Define and enable your servers normally with `vim.lsp.config` / `vim.lsp.enable`. Semantic features still depend on your server's build metadata and indexing.
- Xcode workspace/scheme selection and BSP configuration remain user-owned. Use an explicit asynchronous `prepare(context, done)` hook for build-system setup before buffers open. `User TataraWorkspaceReady` also exposes the checkout identity for observers. No project-authored setup is executed automatically.

## Review workflow

Select a file and press Enter. Source-buffer `c` opens a Markdown editing buffer near the source anchor; visual `c` selects a range. `:write` saves directly to the pending review and returns to source. `<LocalLeader>p` or `:Tatara post_comment` previews a single published comment without including unrelated drafts. Insert-mode completion keys remain native; Ctrl-s is a save shortcut only in Normal mode.

`R` opens the review workspace directly: summary, visible Comment/Approve/Request changes choices, and pending comments. Select the review event with g1/g2/g3 or the header controls, navigate ordinary windows with Ctrl-w, and write the summary to preview. Enter edits a pending comment, d removes it and o opens its source. Preview/Back retains text and event selection. Published writes require an explicit confirmation of the concrete preview.

Comments are read before mutation actions. Drafts and previews are bound to the reviewed immutable head. Refreshing to another revision invalidates old write previews. Changing the active `gh` account invalidates confirmation. Network writes are never retried automatically.

`:Tatara drafts` (`gP`) focuses pending comments inside review completion. Switching PRs retains drafts for the same reviewed revision. `gc` opens the contextual thread reader: r replies, e edits, d previews deletion, a chooses a reaction and s resolves/reopens when freshly permitted. The reader also supports copying and permalinks. Space toggles a file's reviewed marker. `:Tatara checks` and `:Tatara discussion` show the other review sections.

Saved inline comments, review summaries and file/hunk progress are restored when reopening the same account, repository, PR, merge base and head. `:write` is the save boundary; unfinished composer text stays in memory until you save it. Older revisions remain separate and are never silently reanchored. `:Tatara saved_reviews` shows saved revisions and offers explicit removal.

Use `]h` / `[h` for forge hunks and `]f` / `[f` for files. `gH` marks the current hunk reviewed; Space marks a file. `<LocalLeader>h` hides reviewed files. `<LocalLeader>f` opens include/exclude Neovim regex filters, shared by the tree, continuous diff and search results.

`gs` in Normal or Visual mode opens a suggestion prefilled from immutable new-side source. `<LocalLeader>C` or `:Tatara file_comment` composes a file-level comment with its own single-comment preview; it is not added to a batched inline review. `:Tatara export` and `:Tatara export json` open ordinary writable buffers, so native `:write PATH` saves the export. `:Tatara export clipboard` copies Markdown through the user's clipboard provider. Exporting does not publish anything.

Composer bodies remain available when reopening the same composer during the review session.

Default mappings are buffer-local and configurable; existing user buffer mappings take precedence. Set an action to `false` to disable it. Native LSP mappings such as `gd`, `gr` and `K` are not replaced.

Use `:checkhealth tatara` to inspect runtime dependencies. Set `materialize = false` in `open()` for an explicit source-only view without native file-backed LSP attachment.

See [workspace design and Neovim adaptations](docs/NEOVIM_UX.md), [capability inventory and acceptance limits](docs/NEOVIM_PARITY.md), [configuration and extension points](docs/EXTENDING.md), [the backend protocol](docs/PROTOCOL.md), and [development](CONTRIBUTING.md).

## Support development

If you find tatara.nvim useful, you can support its development with a coffee.

<a href="https://buymeacoffee.com/pangmo5"><img src="https://pangmo5.dev/buy-me-a-coffee.png" alt="Support development on Buy Me a Coffee" width="144"></a>
