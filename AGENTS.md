# AGENTS.md

Guidance for coding agents and contributors working on `git-worktree.yazi`.

## Project overview

`git-worktree.yazi` is a plugin for the [Yazi](https://github.com/sxyazi/yazi) terminal file manager. It opens a native floating panel listing the current Git repository's worktrees and switches Yazi to the selected worktree without leaving the TUI.

- Runtime language: Lua embedded in Yazi.
- Runtime dependencies: a stable Yazi release with `ya` package manager support (tested on 26.9.1) and Git. No fzf, Node, Python, or other external picker is used at runtime.
- Repository license: MIT. Keep the copyright notice in `LICENSE`.
- User-facing UI text, warnings, comments, and documentation are English.

## Repository layout

```text
main.lua            Yazi runtime integration: Git calls, availability checks, item formatting, floating UI, native input, Escape watchdog
lib.lua             pure Lua helpers: NUL record parsing, path formatting, filtering, modal input state machine
tests/test_lib.lua  dependency-free unit tests for lib.lua
README.md           concise user documentation and installation instructions
LICENSE             MIT license
```

There is no build step and no package manifest. `main.lua` loads `lib.lua` through Yazi's relative module loader (`require(".lib")`).

## Development and testing

Pure Lua unit tests:

```sh
luajit tests/test_lib.lua
```

Any Lua 5.1+ interpreter works; LuaJIT is what is usually available on macOS. All 14 tests should pass. Compile-check runtime files with:

```sh
luajit -e "assert(loadfile('main.lua')); assert(loadfile('lib.lua')); assert(loadfile('tests/test_lib.lua')); print('syntax OK')"
```

For manual testing in Yazi, point `~/.config/yazi/plugins/git-worktree.yazi` at this checkout, ensure the `g w` keymap from README is configured, and restart Yazi after changing Lua files. Use a disposable Git repository under `/tmp` with several linked worktrees. Do not run destructive picker tests in a real working repository.

When changing `main.lua`, a unit-test pass alone is not sufficient. Also test in a real Yazi process (tmux/a PTY is fine) that the picker renders and the affected interaction works end to end.

## Architecture and invariants

### Keep pure logic separate

- Put parsing, filtering, path normalization, and modal state transitions in `lib.lua`. It must not access Yazi globals (`ya`, `ui`, `Root`, `fs`, etc.) so it can run under plain LuaJIT.
- Keep `main.lua` focused on Yazi integration: subprocesses, `fs.cha`, sync/async boundaries, rendering, and input plumbing.
- `tests/test_lib.lua` feeds raw Input values as cumulative snapshots. For example, after raw `fap`, the next raw value might be `fapj`, not just `j`.

### Why input uses one persistent `ya.input(realtime)` layer

Do not replace this with `ya.which()` repeated for every key. `ya.which()` closes after each matched chord; reopening it leaves a gap where fast input, key repeat, paste, or IME text leaks to Yazi's main UI and can trigger unintended actions. Yazi 26.9.1's `km` is read-only and its native Pick actor is not available to Lua plugins.

The plugin therefore opens exactly one hidden native Input layer (`w = 0`, `realtime = true`, `debounce = 0.02`) for the picker's entire lifetime. `lib.feed(picker, value)` interprets changes to the cumulative raw Input value as a keystroke stream:

- Appended characters are commands in normal mode and query text in filter mode.
- Backspace / Ctrl+u / Ctrl+w appear as suffix removal from the raw value and edit the logical query, including an already accepted filter.
- Non-prefix edits are deliberately resynchronized without guessing; supported commands are documented in README.
- Never clear or reopen the native Input layer between keys. The raw buffer is allowed to grow; `picker.raw` tracks the last observed value.

### Modal semantics

| Mode | Input | Behavior |
|---|---|---|
| normal | `j` / `k` | next / previous visible worktree, wrapping |
| normal | `gg` / `G` | first / last visible worktree |
| normal | `l` or `Enter` | switch to highlighted worktree |
| normal | `q` | quit picker without changing directory |
| normal | `f` | enter filter mode; cursor resets to first match |
| filter | printable text / Unicode | append to case-insensitive substring query |
| filter | `Backspace` / `Ctrl+u` | remove last code point / clear query and return to normal |
| filter | `Enter` | switch to the highlighted (first) match |
| filter | `Esc` | accept filter and return to normal, preserving query and results |
| both | `Ctrl+C` | cancel and close picker |

Important details:

- `Esc` in filter mode must **not** clear the filter. It returns to normal mode with the narrowed list intact; `j/k/gg/G` then navigate only matching rows. This is implemented by `lib.finish_filter` and the main-state `escape_to_normal` callback. Preserve this behavior unless requirements explicitly change.
- In normal mode with an accepted filter, `f` resumes editing the existing query; `Backspace` shortens the accepted query and `Ctrl+u` clears it and restores all rows.
- `j`, `k`, `l`, `q`, `f`, punctuation, and Unicode are ordinary query characters while editing in filter mode.
- There is no arrow/Tab selection in filter mode: the native Input layer consumes those keys without emitting text events. Selection navigation happens in normal mode, including over an accepted filter.
- Unknown normal-mode commands are ignored. Do not let raw characters reach Yazi's main UI.

### Escape detection watchdog

Yazi's native Input layer consumes `Esc` itself: on the first press it silently changes its own mode from Insert to Normal without changing its value or emitting an Input callback event. `main.lua` handles this without leaking keys:

1. `Root.redraw` increments `Root._git_worktree_tick`.
2. After the UI has been quiet for several polls, a background task started through `ya.sync` + `ya.async` probes `ya.exec("input:insert", { append = true })`.
3. In Insert mode that action is a no-op. In native Normal mode it restores Insert at the end of the raw buffer and requests a redraw; the tick increase reveals that `Esc` was pressed.
4. In filter mode the watchdog switches the main-state picker to normal mode while retaining query/view. The controller catches up through `consume_escape` / `lib.finish_filter` on the next event. In normal mode the probe only restores the hidden editor; `Esc` is otherwise a no-op.
5. `input:insert` uses `append = true` because native `Esc` moves its cursor one cell left. Restoring at the end keeps subsequent typing append-only for the raw stream parser.

Do not remove the stability wait, the awaited `ya.exec`, or `append = true` without re-testing fast typing followed immediately by `Esc`. `ya.async` must be started from the sync context (`start_escape_watch`), not directly from the isolated async entry.

### Rendering

- `install_hook` wraps `Root.redraw` once. State and renderer are stored on `Root` (`_git_worktree_redraw`, `_git_worktree_render`, `_git_worktree_picker`, `_git_worktree_tick`) so plugin reloads replace the renderer instead of stacking wrappers.
- The panel widgets are appended after Yazi's own elements: `ui.Clear`, rounded `ui.Border`, `ui.Line`/`ui.Span`. Do not call `ui.hide()`; Yazi remains visible underneath.
- Popup geometry is responsive: width is bounded to the terminal, height shows as many rows as fit (max 24), and the cursor keeps itself visible while scrolling. If the terminal is smaller than 16 columns or 7 rows, return no overlay widgets rather than an out-of-bounds rectangle.
- Keep right-aligned counts inside `inner_w = w - 4`. Earlier `w - 2` widths overwrote the right border.
- Branch columns are padded/truncated to exactly 24 terminal display cells with `ui.width` / `ui.truncate`, never byte-based `string.format` widths. Tests include CJK and long Unicode branches.
- Colors use Yazi theme values such as `th.pick.active` and `th.pick.inactive`; an accepted filter is shown in cyan without an editing cursor.

### Worktree discovery and safety

- Read worktrees with `git worktree list --porcelain -z`; parse NUL-delimited fields so spaces, tabs, and Unicode paths survive.
- Skip records marked `bare` or `prunable`.
- Also check `fs.cha(Url(path)).is_dir`. Git does not emit `prunable` for a **locked** worktree whose directory was deleted.
- Re-check the selected directory immediately before `ya.emit("cd", ...)`; if it disappeared while the picker was open, notify the user and leave the current directory unchanged.
- `rev-parse` failure is classified by exit status, not by matching localized English Git error text.
- Display `HOME`, falling back to `USERPROFILE` on Windows, and normalize backslashes only for display. Do not use the real local path as test data.

## Coding conventions

- Use four-space indentation and double-quoted strings, matching the existing Lua style.
- Keep pure code Lua 5.1/LuaJIT-compatible: no `goto`, no dependence on the `utf8` standard library. `lib.lua` contains a small UTF-8 gmatch iterator for code points.
- Keep all user-facing text English. Notifications currently include `Not inside a Git working tree.`, `No worktrees available to switch to.`, and `Selected worktree is no longer available.`
- Add or update a unit test in `tests/test_lib.lua` for every new pure behavior. UI/integration changes should still be checked in real Yazi as described above.
- Do not reintroduce fzf or another runtime dependency; the native overlay is a project goal.
- Update `README.md` when keys, modes, installation, or limitations change. Keep it concise and in the style of `lazygit.yazi`'s README: Dependencies, Installation (`ya pkg` then manual), Configuration, Usage, Disclaimer, License.
- README is user-facing only. Do not add migration bundles, machine-specific symlinks, absolute home paths, or maintainer-local setup notes.

## Git and privacy hygiene

- Use Conventional Commits (`feat:`, `fix:`, `docs:`, `chore:`, `test:` etc.).
- Repository-local Git identity is intentionally set to:

  ```text
  dreaminLee <28221801+dreaminLee@users.noreply.github.com>
  ```

  Keep using the GitHub noreply address. Do not commit with a personal mailbox or expose credentials.
- Never track tokens, API keys, private keys, real device/host names, local user names, or the maintainer's real home path. Test fixtures must use synthetic values such as `/repo`, `/tmp/...`, `/Users/alice`, `C:/Users/Alice`, and `example.invalid`.
- The public GitHub handle `dreaminLee` and repository URL in README, remote config, and LICENSE are intentional.
- Upstream: `origin` is `https://github.com/dreaminLee/git-worktree.yazi.git`, branch `main`. Do not force-push or rewrite published history unless explicitly asked.
