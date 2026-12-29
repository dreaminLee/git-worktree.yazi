--- Unit tests for pure helpers. Run with: luajit tests/test_lib.lua

local script = arg and arg[0] or "tests/test_lib.lua"
local dir = script:match("^(.*)[/\\]") or "."
local lib = dofile(dir .. "/../lib.lua")

local passed = 0
local function eq(actual, expected, label)
    if actual ~= expected then
        error(string.format("%s: expected %q, got %q", label, tostring(expected), tostring(actual)), 2)
    end
end
local function list_eq(actual, expected, label)
    eq(#actual, #expected, label .. " length")
    for i = 1, #expected do
        eq(actual[i], expected[i], label .. "[" .. i .. "]")
    end
end
local function test(name, fn)
    fn()
    passed = passed + 1
    print("ok " .. passed .. " - " .. name)
end

test("split_nul keeps empty-free fields and embedded spaces", function()
    list_eq(lib.split_nul("alpha\0beta gamma\0\0delta"), { "alpha", "beta gamma", "delta" }, "fields")
    list_eq(lib.split_nul(""), {}, "empty")
    list_eq(lib.split_nul("a\0"), { "a" }, "trailing NUL")
    list_eq(lib.split_nul("line1\nline2\0tabbed\there\0"), { "line1\nline2", "tabbed\there" }, "control chars")
end)

test("parse_worktrees parses normal, detached, locked, prunable, bare, and Unicode records", function()
    local data = table.concat({
        "worktree /tmp/main repo",
        "HEAD 1111111111111111111111111111111111111111",
        "branch refs/heads/main",
        "",
        "worktree /tmp/detached",
        "HEAD 2222222222222222222222222222222222222222",
        "detached",
        "",
        "worktree /tmp/locked-missing",
        "HEAD 3333333333333333333333333333333333333333",
        "branch refs/heads/release/v1",
        "locked demo reason",
        "",
        "worktree /tmp/prunable",
        "HEAD 4444444444444444444444444444444444444444",
        "branch refs/heads/old",
        "prunable gitdir file points to non-existent location",
        "",
        "worktree /tmp/功能 测试",
        "HEAD 5555555555555555555555555555555555555555",
        "branch refs/heads/功能/测试",
        "",
        "worktree /tmp/bare.git",
        "HEAD 6666666666666666666666666666666666666666",
        "bare",
        "",
    }, "\0")

    local list = lib.parse_worktrees(data)
    eq(#list, 6, "record count")
    eq(list[1].path, "/tmp/main repo", "main path with space")
    eq(list[1].branch, "main", "main branch")
    eq(list[1].branch_ref, "refs/heads/main", "main full ref")
    eq(list[2].detached, true, "detached flag")
    eq(list[2].head:sub(1, 4), "2222", "detached head")
    eq(list[3].branch, "release/v1", "locked branch")
    eq(list[3].locked, true, "locked flag")
    eq(list[3].lock_reason, "demo reason", "lock reason")
    eq(list[3].prunable, nil, "locked record has no prunable flag")
    eq(list[4].prunable, true, "prunable flag")
    eq(list[4].prunable_reason, "gitdir file points to non-existent location", "prunable reason")
    eq(list[5].path, "/tmp/功能 测试", "Unicode path")
    eq(list[5].branch, "功能/测试", "Unicode branch")
    eq(list[6].bare, true, "bare flag")
end)

test("normalize_home handles POSIX, trailing slashes, and Windows paths", function()
    eq(lib.normalize_home(nil), nil, "nil")
    eq(lib.normalize_home(""), nil, "empty")
    eq(lib.normalize_home("/Users/alice/"), "/Users/alice", "macOS trailing slash")
    eq(lib.normalize_home("/"), "/", "POSIX root")
    eq(lib.normalize_home("C:\\Users\\Alice\\"), "C:/Users/Alice", "Windows profile")
    eq(lib.normalize_home("C:\\"), "C:/", "Windows drive root")
end)

test("display_path shortens HOME and USERPROFILE paths only at directory boundaries", function()
    eq(lib.display_path("/Users/alice/projects/demo", "/Users/alice"), "~/projects/demo", "POSIX subdir")
    eq(lib.display_path("/Users/alice", "/Users/alice/"), "~", "exact home")
    eq(lib.display_path("/Users/alice2/foo", "/Users/alice"), "/Users/alice2/foo", "prefix boundary")
    eq(lib.display_path("/tmp/feature-wt", nil), "/tmp/feature-wt", "no home")
    eq(lib.display_path("C:/Users/Alice/repo/wt", "C:\\Users\\Alice"), "~/repo/wt", "Windows profile")
    eq(lib.display_path("C:/repo/wt", "C:\\"), "~/repo/wt", "Windows drive root")
    eq(lib.display_path("/etc/hosts", "/"), "~/etc/hosts", "POSIX root home")
end)

test("sanitize replaces only control characters and preserves UTF-8", function()
    eq(lib.sanitize("a\tb\nc\0d"), "a b c d", "control characters")
    eq(lib.sanitize("功能/测试 demo"), "功能/测试 demo", "Unicode untouched")
end)

test("filter_items is a case-insensitive literal substring filter preserving order", function()
    local items = {
        { path = "/repo/main", search = "main /repo/main" },
        { path = "/repo/feature-dark", search = "feature/dark-mode /repo/feature-dark" },
        { path = "/repo/release", search = "release/v1 [locked] /repo/release locked" },
        { path = "/repo/a.b", search = "fix/a.b /repo/a.b" },
    }
    local function paths(q)
        local out, view = {}, lib.filter_items(items, q)
        for i = 1, #view do out[i] = view[i].path end
        return out
    end
    list_eq(paths(""), { "/repo/main", "/repo/feature-dark", "/repo/release", "/repo/a.b" }, "empty query")
    list_eq(paths("DARK"), { "/repo/feature-dark" }, "case-insensitive")
    list_eq(paths("locked"), { "/repo/release" }, "status tag")
    list_eq(paths("repo"), { "/repo/main", "/repo/feature-dark", "/repo/release", "/repo/a.b" }, "shared path substring")
    list_eq(paths("a.b"), { "/repo/a.b" }, "dot is literal")
    list_eq(paths("no-match"), {}, "no match")
end)


local function modal_items()
    return {
        { path = "/repo/main", search = "main /repo/main" },
        { path = "/repo/dark", search = "feature/dark /repo/dark" },
        { path = "/repo/release", search = "release/v1 [locked] /repo/release locked" },
        { path = "/repo/unicode", search = "功能/测试 /repo/unicode" },
    }
end

test("normal mode: j/k move with wrapping, G is last, gg is first", function()
    local p = lib.new_picker(modal_items())
    eq(p.mode, "normal", "initial mode")
    eq(lib.selected(p).path, "/repo/main", "initial selection")
    eq(lib.feed(p, "j"), "continue", "j")
    eq(lib.selected(p).path, "/repo/dark", "j moves down")
    lib.feed(p, "jj")
    eq(lib.selected(p).path, "/repo/release", "another j moves down")
    lib.feed(p, "jjjk")
    eq(lib.selected(p).path, "/repo/release", "k moves up")
    lib.feed(p, "jjjkG")
    eq(lib.selected(p).path, "/repo/unicode", "G jumps to last")
    lib.feed(p, "jjjkGg")
    eq(lib.selected(p).path, "/repo/unicode", "single g is pending")
    lib.feed(p, "jjjkGgg")
    eq(lib.selected(p).path, "/repo/main", "gg jumps to first")
    lib.feed(p, "jjjkGggk")
    eq(lib.selected(p).path, "/repo/unicode", "k wraps from first to last")
end)

test("normal mode: l selects, q cancels, unknown keys are ignored, later keys in a batch are consumed", function()
    local p = lib.new_picker(modal_items())
    eq(lib.feed(p, "zJh?"), "continue", "unknown commands ignored")
    eq(lib.selected(p).path, "/repo/main", "cursor unchanged")
    eq(lib.feed(p, "zJh?jl"), "select", "l selects after j")
    eq(lib.selected(p).path, "/repo/dark", "selected second item")
    local c = lib.new_picker(modal_items())
    eq(lib.feed(c, "jjqjjj"), "cancel", "q cancels immediately")
    eq(c.raw, "jjqjjj", "remaining trailing characters stay captured in raw Input value")
end)

test("filter mode: f enters, batch text filters, j/k/l/q are query characters", function()
    local p = lib.new_picker(modal_items())
    eq(lib.feed(p, "flocked"), "continue", "f then batch text")
    eq(p.mode, "filter", "filter mode")
    eq(p.query, "locked", "query text")
    eq(#p.view, 1, "one match")
    eq(lib.selected(p).path, "/repo/release", "release highlighted")

    local q = lib.new_picker(modal_items())
    eq(lib.feed(q, "fjklq"), "continue", "command letters are text in filter mode")
    eq(q.mode, "filter", "still filtering")
    eq(q.query, "jklq", "full query")
    eq(#q.view, 0, "no matches")
    eq(lib.selected(q), nil, "nothing selected with no matches")
end)

test("filter mode: UTF-8 Backspace removes whole code points and empty query returns to normal", function()
    local p = lib.new_picker(modal_items())
    lib.feed(p, "f功能")
    eq(p.query, "功能", "Unicode query")
    eq(lib.selected(p).path, "/repo/unicode", "Unicode match")
    lib.feed(p, "f功")
    eq(p.query, "功", "Backspace removes only the last code point")
    eq(p.mode, "filter", "still filter mode with text left")
    lib.feed(p, "f")
    eq(p.query, "", "query empty")
    eq(p.mode, "normal", "empty query returns to normal mode")
    eq(#p.view, 4, "all items visible again")
    eq(p.cursor, 1, "cursor reset")
    lib.feed(p, "fj")
    eq(p.mode, "normal", "historic raw command bytes do not change mode")
    eq(lib.selected(p).path, "/repo/dark", "j works after returning to normal")
end)

test("filter mode: Ctrl+u clearing the raw Input value clears the query and restores normal mode", function()
    local p = lib.new_picker(modal_items())
    lib.feed(p, "fdark")
    eq(#p.view, 1, "filtered")
    lib.feed(p, "")
    eq(p.raw, "", "raw cleared")
    eq(p.query, "", "query cleared")
    eq(p.mode, "normal", "normal restored")
    eq(#p.view, 4, "unfiltered")
    eq(lib.selected(p).path, "/repo/main", "cursor reset to first")
end)


test("accepting a filter keeps the query and filtered view for normal-mode navigation", function()
    local p = lib.new_picker({
        { path = "/repo/apple", search = "feature/apple /repo/apple" },
        { path = "/repo/apricot", search = "feature/apricot /repo/apricot" },
        { path = "/repo/bug", search = "fix/bug /repo/bug" },
    })
    lib.feed(p, "fap")
    eq(p.mode, "filter", "typing")
    eq(p.query, "ap", "query")
    eq(#p.view, 2, "two matches")
    eq(lib.selected(p).path, "/repo/apple", "first match highlighted")
    lib.finish_filter(p)
    eq(p.mode, "normal", "back to normal")
    eq(p.query, "ap", "query kept")
    eq(#p.view, 2, "filtered view kept")
    eq(lib.selected(p).path, "/repo/apple", "first match still highlighted")
    lib.feed(p, "fapj")
    eq(p.mode, "normal", "j navigates rather than typing in normal mode")
    eq(lib.selected(p).path, "/repo/apricot", "j moves within filtered matches")
    lib.feed(p, "fapjk")
    eq(lib.selected(p).path, "/repo/apple", "k moves back")
    lib.feed(p, "fapjkG")
    eq(lib.selected(p).path, "/repo/apricot", "G goes to last match, not last item overall")
    lib.feed(p, "fapjkGgg")
    eq(lib.selected(p).path, "/repo/apple", "gg goes to first match")
    eq(lib.feed(p, "fapjkGggl"), "select", "l selects current match")
    eq(lib.selected(p).path, "/repo/apple", "first match selected")
end)

test("re-entering filter mode edits the accepted query; Ctrl+u still clears everything", function()
    local p = lib.new_picker(modal_items())
    lib.feed(p, "flocked")
    eq(#p.view, 1, "filtered to locked")
    lib.finish_filter(p)
    lib.feed(p, "flockedf")
    eq(p.mode, "filter", "f resumes editing from normal with applied filter")
    eq(p.query, "locked", "existing query retained for editing")
    lib.feed(p, "flockedfs")
    eq(p.query, "lockeds", "new characters append to accepted query")
    eq(#p.view, 0, "no match for over-narrow query")
    lib.feed(p, "")
    eq(p.mode, "normal", "Ctrl+u returns normal")
    eq(p.query, "", "query cleared")
    eq(#p.view, 4, "all items restored")
    eq(p.cursor, 1, "cursor reset")
end)


test("an accepted filter can be shortened with Backspace or cleared with Ctrl+u from normal mode", function()
    local p = lib.new_picker({
        { path = "/repo/apple", search = "feature/apple /repo/apple" },
        { path = "/repo/apricot", search = "feature/apricot /repo/apricot" },
        { path = "/repo/bug", search = "fix/bug /repo/bug" },
    })
    lib.feed(p, "fap")
    lib.finish_filter(p)
    eq(p.mode, "normal", "normal with accepted filter")
    lib.feed(p, "fa")
    eq(p.mode, "normal", "Backspace keeps normal mode")
    eq(p.query, "a", "Backspace shortened the accepted query")
    eq(#p.view, 2, "view refreshed for shorter query")
    eq(p.cursor, 1, "cursor reset after query edit")
    lib.feed(p, "f")
    eq(p.query, "", "removing the final character clears the query")
    eq(#p.view, 3, "full list restored")
    lib.feed(p, "fj")
    eq(lib.selected(p).path, "/repo/apricot", "normal navigation works after clearing")

    local q = lib.new_picker({
        { path = "/repo/apple", search = "feature/apple /repo/apple" },
        { path = "/repo/apricot", search = "feature/apricot /repo/apricot" },
        { path = "/repo/bug", search = "fix/bug /repo/bug" },
    })
    lib.feed(q, "fap")
    lib.finish_filter(q)
    lib.feed(q, "")
    eq(q.mode, "normal", "Ctrl+u returns normal")
    eq(q.query, "", "Ctrl+u clears an accepted query")
    eq(#q.view, 3, "Ctrl+u restores full list")
end)

print(string.format("\n%d tests passed", passed))
