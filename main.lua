--- git-worktree.yazi: switch between Git worktrees with a native floating picker.
--- Tested with Yazi 26.9.1. Requires git; no external fuzzy finder is needed.

local lib = require(".lib")

local M = {}
local BRANCH_COLUMNS = 24
local INPUT_DEBOUNCE = 0.02

local function notify(level, content)
    ya.notify {
        title = "Worktree",
        content = content,
        timeout = 5,
        level = level,
    }
end

local get_cwd = ya.sync(function()
    return tostring(cx.active.current.cwd)
end)

--- Run a Git command in cwd. Returns stdout, error message, and a failure kind.
local function git(cwd, args)
    local output, err = Command("git")
        :cwd(cwd)
        :arg(args)
        :stdout(Command.PIPED)
        :stderr(Command.PIPED)
        :output()
    if not output then
        return nil, "Cannot run git: " .. tostring(err), "spawn"
    elseif not output.status.success then
        local detail = (output.stderr or ""):gsub("%s+$", "")
        return nil, detail ~= "" and detail or ("git exited with status " .. tostring(output.status.code)), "exit"
    end
    return output.stdout, nil, "ok"
end

local function sanitize(text)
    return (text:gsub("[%c]", " "))
end

local function home_dir()
    local home = os.getenv("HOME")
    if not home or home == "" then
        home = os.getenv("USERPROFILE")
    end
    return home
end

--- A worktree is usable only if its directory is still reachable. Git omits the
--- "prunable" attribute for locked worktrees whose directories were deleted.
local function usable(path)
    local cha = fs.cha(Url(path))
    return cha ~= nil and cha.is_dir == true
end

local function fit_width(text, limit)
    if ui.width(text) <= limit then
        return text
    end
    return ui.truncate(text, { max = math.max(0, limit) })
end

--- Build display/search fields for one usable worktree.
local function make_item(wt, root, home)
    local branch
    if wt.branch then
        branch = wt.branch
    elseif wt.detached then
        branch = "(detached " .. (wt.head or "unknown"):sub(1, 7) .. ")"
    else
        branch = "(unknown)"
    end
    if wt.locked then
        branch = branch .. " [locked]"
    end

    local current = wt.path == root
    local shortened = lib.display_path(wt.path, home)
    local path_text = sanitize(shortened)
    local branch_text = sanitize(branch)

    -- Pad and truncate by terminal display width, not byte length, so branches
    -- containing CJK or other wide characters keep the path column aligned.
    local branch_fit = fit_width(branch_text, BRANCH_COLUMNS)
    local pad = math.max(0, BRANCH_COLUMNS - ui.width(branch_fit))
    local branch_col = branch_fit .. string.rep(" ", pad)
    local marker = current and "* " or "  "

    return {
        path = wt.path,
        label = marker .. branch_col .. "  " .. path_text,
        branch_col = branch_col,
        path_text = path_text,
        current = current,
        search = sanitize(branch .. " " .. shortened .. (wt.locked and " locked" or "")):lower(),
    }
end

--- Draw the floating panel. Returns widgets appended after Yazi's own UI.
local function draw_picker(area, picker)
    -- Degrade to nothing when there is not enough room for a usable panel.
    if area.w < 16 or area.h < 7 then
        return {}
    end

    local margin = area.w >= 20 and 2 or 0
    local max_w = area.w - margin * 2
    local w = math.min(116, math.floor(area.w * 0.74))
    local preferred = math.min(64, max_w)
    if w < preferred then
        w = preferred
    end
    if w > max_w then
        w = max_w
    end

    local total = #picker.items
    local matched = #picker.view
    local max_rows = math.max(1, math.min(24, area.h - 10))
    local rows = math.max(1, math.min(matched, max_rows))
    local h = rows + 6
    if h > area.h then
        h = area.h
    end
    local x = math.max(0, math.floor((area.w - w) / 2))
    local y = math.max(0, math.floor((area.h - h) / 2))
    if x + w > area.w then
        w = area.w - x
    end
    if y + h > area.h then
        h = area.h - y
    end

    local rect = ui.Rect { x = x, y = y, w = w, h = h }
    local inner_x = x + 2
    local inner_w = math.max(1, w - 4)
    local elements = {
        ui.Clear(rect),
        ui.Border(ui.Edge.ALL):area(rect):type(ui.Border.ROUNDED):style(ui.Style():fg("blue")),
    }

    local function add(line, row)
        elements[#elements + 1] = line:area(ui.Rect { x = inner_x, y = y + row, w = inner_w, h = 1 })
    end

    local title = "Git worktrees"
    local title_w = ui.width(title)
    local total_text = string.format("%d worktree%s", total, total == 1 and "" or "s")
    local total_w = ui.width(total_text)
    if inner_w >= title_w + total_w + 1 then
        add(ui.Line {
            ui.Span(title):style(th.pick.active),
            ui.Span(string.rep(" ", inner_w - title_w - total_w)),
            ui.Span(total_text):style(ui.Style():dim()),
        }, 1)
    else
        add(ui.Line(ui.truncate(title, { max = inner_w })):style(th.pick.active), 1)
    end

    -- Filter line: the real editor lives in Yazi's persistent Input layer, whose
    -- prompt is positioned at zero width. This is its visible representation.
    local prefix = "Filter  "
    local prefix_w = ui.width(prefix)
    local counter = string.format("%d / %d", matched, total)
    local counter_w = ui.width(counter)
    local show_counter = inner_w >= prefix_w + counter_w + 2
    local avail = inner_w - prefix_w
    if show_counter then
        avail = avail - counter_w - 1
    end
    avail = math.max(0, avail)

    local spans = { ui.Span(prefix):fg("blue"):bold() }
    local used = prefix_w
    if avail > 0 then
        local shown, style
        if picker.mode == "filter" and picker.query ~= "" then
            local cursor = "▌"
            local cursor_w = ui.width(cursor)
            local max_text = math.max(0, avail - cursor_w)
            local text = sanitize(picker.query)
            if max_text == 0 then
                shown = ""
            elseif ui.width(text) > max_text then
                shown = ui.truncate(text, { max = max_text })
            else
                shown = text
            end
            shown = shown .. cursor
            style = th.pick.active
        elseif picker.mode == "filter" then
            local cursor = "▌"
            local max_text = math.max(0, avail - ui.width(cursor))
            shown = (max_text > 0 and ui.truncate("type to filter…", { max = max_text }) or "") .. cursor
            style = ui.Style():dim()
        elseif picker.query ~= "" then
            -- Filter accepted with Esc: the query stays applied while navigating.
            shown = ui.truncate(sanitize(picker.query), { max = avail })
            style = ui.Style():fg("cyan"):bold()
        else
            shown = ui.truncate("press f to filter", { max = avail })
            style = ui.Style():dim()
        end
        if shown ~= "" then
            spans[#spans + 1] = ui.Span(shown):style(style)
            used = used + ui.width(shown)
        end
    end
    if show_counter then
        local gap = inner_w - used - counter_w
        if gap > 0 then
            spans[#spans + 1] = ui.Span(string.rep(" ", gap))
        end
        spans[#spans + 1] = ui.Span(counter):style(ui.Style():dim())
    end
    add(ui.Line(spans), 2)

    -- Matches keep Git's order. The cursor selects a visible match; Enter or l opens it.
    local list_y = 4
    if matched == 0 then
        add(ui.Line(ui.truncate("No matching worktrees", { max = inner_w })):style(ui.Style():dim()), list_y)
    else
        local cursor = math.max(1, math.min(picker.cursor or 1, matched))
        local offset = 1
        if matched > rows then
            offset = math.max(1, math.min(cursor - rows + 1, matched - rows + 1))
        end
        for r = 1, rows do
            local index = offset + r - 1
            local item = picker.view[index]
            if not item then
                break
            end
            local row_rect = ui.Rect { x = inner_x, y = y + list_y + r - 1, w = inner_w, h = 1 }
            if index == cursor then
                elements[#elements + 1] = ui.Line { ui.Span("▌ " .. item.label) }
                    :area(row_rect)
                    :style(th.pick.active)
            else
                local marker_style = item.current and ui.Style():fg("green"):bold() or ui.Style()
                local branch_style = item.current and ui.Style():fg("cyan"):bold() or ui.Style():fg("cyan")
                elements[#elements + 1] = ui.Line {
                    ui.Span("  "),
                    ui.Span(item.current and "* " or "  "):style(marker_style),
                    ui.Span(item.branch_col):style(branch_style),
                    ui.Span("  " .. item.path_text):style(ui.Style():dim()),
                }:area(row_rect):style(th.pick.inactive)
            end
        end
    end

    local help
    if picker.mode == "filter" then
        help = "Type to filter   Enter switch   Ctrl+u clear   Ctrl+C cancel"
    else
        help = "j/k move   gg/G top/bottom   l/Enter switch   q quit   f filter"
    end
    add(ui.Line(ui.truncate(help, { max = inner_w })):style(ui.Style():dim()), rows + 4)
    return elements
end

--- Install one shared Root.redraw wrapper. It reads the active picker and renderer
--- from Root itself, so reloading the plugin replaces the renderer instead of stacking
--- another wrapper on every reload.
local function install_hook()
    if rawget(Root, "_git_worktree_redraw") then
        return
    end
    local redraw = Root.redraw
    local function hooked(self)
        local elements = redraw(self)
        rawset(Root, "_git_worktree_tick", (rawget(Root, "_git_worktree_tick") or 0) + 1)
        local picker = rawget(Root, "_git_worktree_picker")
        local renderer = rawget(Root, "_git_worktree_render")
        if picker and renderer then
            local widgets = renderer(self._area, picker)
            for i = 1, #widgets do
                elements[#elements + 1] = widgets[i]
            end
        end
        return elements
    end
    rawset(Root, "_git_worktree_redraw", hooked)
    Root.redraw = hooked
end

local show_picker = ya.sync(function(state, picker)
    state.picker = picker
    install_hook()
    rawset(Root, "_git_worktree_render", draw_picker)
    rawset(Root, "_git_worktree_picker", picker)
    ui.render()
end)

local hide_picker = ya.sync(function(state)
    state.picker = nil
    rawset(Root, "_git_worktree_picker", nil)
    ui.render()
end)
local next_session = ya.sync(function(state)
    state.session = (state.session or 0) + 1
    return state.session
end)

local read_tick = ya.sync(function()
    return rawget(Root, "_git_worktree_tick") or 0
end)

local watch_mode = ya.sync(function(state, session)
    local picker = state.picker
    if not picker or picker.session ~= session then
        return "gone"
    end
    return picker.mode
end)

local escape_to_normal = ya.sync(function(state, session)
    local picker = state.picker
    if not picker or picker.session ~= session or picker.mode ~= "filter" then
        return
    end
    -- Escape only ends filter editing. Keep the query, filtered view, and
    -- highlighted match so j/k can move through the matching worktrees.
    picker.mode = "normal"
    picker.cursor = 1
    state.escape_requested = session
    rawset(Root, "_git_worktree_picker", picker)
    ui.render()
end)

local consume_escape = ya.sync(function(state, session)
    if state.escape_requested == session then
        state.escape_requested = nil
        return true
    end
    return false
end)

--- Esc is consumed by the native Input layer: it switches that editor from
--- Insert to Normal without changing its value or emitting a callback event.
--- While the picker is active and the UI is quiet, probe the native editor:
--- input:insert is a no-op in Insert mode, but in Normal mode it restores
--- Insert at the end and requests a redraw. A redraw tick right after the
--- probe therefore means Esc was pressed. In filter mode that returns the
--- picker to normal mode; in normal mode it only restores the hidden editor.
local function watch_for_escape(session)
    local last, stable = read_tick(), 0
    while true do
        ya.sleep(0.006)
        local mode = watch_mode(session)
        if mode == "gone" then
            break
        elseif mode ~= "filter" and mode ~= "normal" then
            last, stable = read_tick(), 0
        else
            local tick = read_tick()
            if tick ~= last then
                -- Our own redraw or another UI update is still in flight.
                last, stable = tick, 0
            else
                stable = stable + 1
                if stable >= 8 then
                    -- The UI has been quiet for several polls; now the probe redraw
                    -- can only come from Input being in its native Normal mode.
                    local before = tick
                    local ok, _ = pcall(function() return ya.exec("input:insert", { append = true }) end)
                    local after = read_tick()
                    if ok and after > before and mode == "filter" then
                        escape_to_normal(session)
                    end
                    last, stable = read_tick(), 0
                end
            end
        end
    end
end

local start_escape_watch = ya.sync(function(_, session)
    ya.async(watch_for_escape, session)
end)

function M:entry()
    local cwd = get_cwd()

    local root, root_err, root_kind = git(cwd, { "rev-parse", "--show-toplevel" })
    if not root then
        if root_kind == "exit" then
            -- Do not match localized Git error text: any failed rev-parse here
            -- means the current directory is not inside a usable worktree.
            notify("warn", "Not inside a Git working tree.")
        else
            notify("error", root_err)
        end
        return
    end
    root = root:gsub("[\r\n]+$", "")

    local porcelain, list_err = git(cwd, { "worktree", "list", "--porcelain", "-z" })
    if not porcelain then
        notify("error", list_err)
        return
    end

    local home = home_dir()
    local items = {}
    for _, wt in ipairs(lib.parse_worktrees(porcelain)) do
        -- A bare repository, a prunable worktree, or a locked worktree whose
        -- directory has been deleted has no directory to enter.
        if not wt.bare and not wt.prunable and usable(wt.path) then
            items[#items + 1] = make_item(wt, root, home)
        end
    end
    if #items == 0 then
        notify("warn", "No worktrees available to switch to.")
        return
    end

    local picker = lib.new_picker(items)
    local session = next_session()
    picker.session = session
    show_picker(picker)

    -- One persistent native input layer for the whole lifetime of the picker.
    -- Its prompt is positioned at zero width so only our floating panel is visible.
    -- This handles rapid input, key repeat, paste, and IME text without gaps.
    local input = ya.input {
        pos = { "top-left", x = 0, y = 0, w = 0 },
        value = "",
        realtime = true,
        debounce = INPUT_DEBOUNCE,
    }

    start_escape_watch(session)


    local target, problem, manual_close = nil, nil, false
    local function choose()
        local chosen = lib.selected(picker)
        if not chosen then
            return
        elseif usable(chosen.path) then
            target = chosen.path
        else
            problem = "Selected worktree is no longer available."
        end
    end

    while true do
        local value, event = input:recv()
        if value == nil then
            break
        elseif event == 3 then
            -- Normal mode: j/k move, gg/G jump, l selects, q quits, f starts filtering.
            -- Filter mode: characters edit the query; Backspace/Ctrl+u shrink it.
            if consume_escape(session) then
                lib.finish_filter(picker)
            end
            local status = lib.feed(picker, value)
            if status == "select" then
                choose()
                manual_close = true
                break
            elseif status == "cancel" then
                manual_close = true
                break
            end
            show_picker(picker)
        elseif event == 1 then
            if consume_escape(session) then
                lib.finish_filter(picker)
            end
            local status = lib.feed(picker, value)
            if status == "select" then
                choose()
            elseif status ~= "cancel" then
                choose()
            end
            break
        elseif event == 0 or event == 2 then
            break
        end
    end
    if manual_close then
        ya.emit("input:close", {})
    end
    hide_picker()

    if target then
        ya.emit("cd", { target, raw = true })
    elseif problem then
        notify("warn", problem)
    end
end

return M
