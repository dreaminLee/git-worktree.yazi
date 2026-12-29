# git-worktree.yazi

Plugin for [Yazi](https://github.com/sxyazi/yazi) to switch between [Git worktrees](https://git-scm.com/docs/git-worktree) with a native floating picker.

## Dependencies

Make sure [Git](https://git-scm.com/) is installed and in your `PATH`. The plugin is tested with Yazi 26.9.1 and Git 2.98.0. No fzf or other external picker is required.

## Installation

### Using `ya pkg`

```sh
ya pkg add dreaminLee/git-worktree
```

### Manual

**Linux/macOS**

```sh
git clone https://github.com/dreaminLee/git-worktree.yazi.git ~/.config/yazi/plugins/git-worktree.yazi
```

**Windows**

```sh
git clone https://github.com/dreaminLee/git-worktree.yazi.git %AppData%\yazi\config\plugins\git-worktree.yazi
```

## Configuration

Add this to your **keymap.toml** file:

```toml
[[mgr.prepend_keymap]]
on   = [ "g", "w" ]
run  = "plugin git-worktree"
desc = "Switch Git worktree"
```

You can customize the keybinding however you like. Please refer to the [keymap.toml](https://yazi-rs.github.io/docs/configuration/keymap) documentation. No `setup()` call is needed.

## Usage

Press `g` then `w` inside any Git worktree. The picker opens in **normal mode** above the file list while Yazi stays visible underneath. `▌` marks the highlighted row and `*` marks the worktree Yazi is currently in.

### Normal mode

| Key | Action |
|---|---|
| `j` / `k` | Move down / up, wrapping at the ends |
| `gg` / `G` | Jump to the first / last worktree |
| `l` or `Enter` | Switch Yazi to the highlighted worktree |
| `q` | Quit the picker without changing directory |
| `f` | Enter filter mode |

Unknown keys are ignored, and `Esc` is a no-op in normal mode. `Ctrl+C` cancels the picker at any time.

After leaving filter mode, the list stays narrowed: `j/k/gg/G` move only through matching worktrees and `l`/`Enter` opens the highlighted match. Press `f` again to continue editing the accepted query. `Backspace` shortens the accepted filter, and `Ctrl+u` clears it and restores the full list.

### Filter mode

- Type to filter branches, paths, and status tags by a case-insensitive substring. Input is handled by one persistent native Yazi layer, so fast typing, key repeat, paste, and IME text are captured without leaking to the main UI.
- The highlight resets to the first matching row. Matches keep Git's order.
- `Enter` switches Yazi to the highlighted match. If nothing matches, the panel shows `No matching worktrees`; pressing `Enter` then closes the picker without changing directory.
- `Backspace` deletes the last character. Deleting the last remaining filter character returns to normal mode with the full list restored.
- `Ctrl+u` clears the filter and returns to normal mode.
- `Esc` accepts the current filter and returns to normal mode without discarding it. The filtered list stays visible, the cursor moves to its first match, and `j/k` can then navigate within those matches.
- `Ctrl+C` cancels and closes the picker without changing directory.
- In this mode `j`, `k`, `l`, `q`, `f`, punctuation, and Unicode are ordinary filter characters.

The picker only lists and switches worktrees; use `git worktree` or lazygit to create or remove them. Each row shows the branch and path. Detached HEADs appear as `(detached <short-sha>)`; locked worktrees whose directory still exists are tagged `[locked]`. Missing, prunable, and bare worktrees are skipped, and the target is rechecked before switching. Worktrees are queried again every time the picker opens.

## Disclaimer

**THIS PLUGIN IS FOR THE STABLE RELEASE OF YAZI, DON'T PROPOSE ANY CHANGES BASED ON PRE-RELEASES OF YAZI**

## License

[MIT](LICENSE)