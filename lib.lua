--- Pure helpers for git-worktree.yazi. Kept independent of Yazi globals for unit tests.

local M = {}

--- Split a byte string on NUL. Unlike line splitting, this preserves spaces in paths.
function M.split_nul(data)
    local fields, pos, len = {}, 1, #data
    while pos <= len do
        local nul = data:find("\0", pos, true)
        if not nul then
            fields[#fields + 1] = data:sub(pos)
            break
        end
        if nul > pos then
            fields[#fields + 1] = data:sub(pos, nul - 1)
        end
        pos = nul + 1
    end
    return fields
end

--- Parse `git worktree list --porcelain -z`.
function M.parse_worktrees(data)
    local list, current = {}, nil
    for _, field in ipairs(M.split_nul(data)) do
        if field:sub(1, 9) == "worktree " then
            current = { path = field:sub(10) }
            list[#list + 1] = current
        elseif current then
            local key, value = field:match("^(%S+)%s*(.*)$")
            if key == "HEAD" then
                current.head = value
            elseif key == "branch" then
                local branch = value:gsub("^refs/heads/", "")
                current.branch = branch
                current.branch_ref = value
            elseif key == "detached" then
                current.detached = true
            elseif key == "bare" then
                current.bare = true
            elseif key == "locked" then
                current.locked = true
                current.lock_reason = value ~= "" and value or nil
            elseif key == "prunable" then
                current.prunable = true
                current.prunable_reason = value ~= "" and value or nil
            end
        end
    end
    return list
end

--- Normalize a home directory for comparison with Git's forward-slash paths.
function M.normalize_home(home)
    if not home or home == "" then
        return nil
    end
    home = home:gsub("\\", "/"):gsub("/+$", "")
    if home == "" then
        return "/"
    elseif home:match('^%a:$') then
        return home .. "/"
    end
    return home
end

--- Shorten the home directory to `~` for display.
function M.display_path(path, home)
    home = M.normalize_home(home)
    if home then
        if home == "/" then
            if path == "/" then
                return "~"
            elseif path:sub(1, 1) == "/" then
                return "~" .. path
            end
        elseif home:sub(-1) == "/" then
            -- Windows drive root, for example C:/
            local drive = home:sub(1, -2)
            if path == drive or path == home then
                return "~"
            elseif path:sub(1, #drive + 1) == drive .. "/" then
                return "~" .. path:sub(#drive + 1)
            end
        elseif path == home then
            return "~"
        elseif path:sub(1, #home + 1) == home .. "/" then
            return "~" .. path:sub(#home + 1)
        end
    end
    return path
end

--- Replace control characters so a display string always fits one terminal row.
function M.sanitize(text)
    return (text:gsub("[%c]", " "))
end

--- Case-insensitive substring filter, preserving Git's worktree order.
function M.filter_items(items, query)
    local needle = (query or ""):lower()
    local view = {}
    for _, item in ipairs(items) do
        if needle == "" or item.search:find(needle, 1, true) then
            view[#view + 1] = item
        end
    end
    return view
end

--- State machine for the modal picker input stream.
--- Yazi's only persistent native input layer is the text Input layer, so the plugin
--- reads its raw value changes as a keystroke stream and interprets them here.
function M.new_picker(items)
    return {
        items = items,
        view = M.filter_items(items, ""),
        query = "",
        mode = "normal",
        cursor = 1,
        raw = "",
        pending_g = false,
    }
end

--- Accept the current filter text and return to navigation without discarding it.
function M.finish_filter(state)
    if state.mode == "filter" then
        state.mode = "normal"
        state.cursor = 1
        state.pending_g = false
    end
end

function M.selected(state)
    if #state.view == 0 then
        return nil
    end
    local cursor = math.max(1, math.min(state.cursor, #state.view))
    return state.view[cursor]
end

local function refresh(state)
    state.view = M.filter_items(state.items, state.query)
    if #state.view == 0 then
        state.cursor = 1
    else
        state.cursor = math.max(1, math.min(state.cursor, #state.view))
    end
end

local function move(state, delta)
    local count = #state.view
    if count > 0 then
        state.cursor = (state.cursor - 1 + delta) % count + 1
    end
end

--- Iterate UTF-8 code points. Plain Lua 5.1/LuaJIT lacks the utf8 library.
local function utf8_chars(text)
    return text:gmatch("[%z\1-\127\194-\244][\128-\191]*")
end

local function handle_char(state, ch)
    if state.mode == "filter" then
        state.query = state.query .. ch
        refresh(state)
        state.cursor = 1
        return "continue"
    end

    if state.pending_g then
        state.pending_g = false
        if ch == "g" then
            state.cursor = 1
            return "continue"
        end
        -- An unknown g-prefix is discarded; treat the second key normally.
    end

    if ch == "j" then
        move(state, 1)
    elseif ch == "k" then
        move(state, -1)
    elseif ch == "l" then
        return M.selected(state) and "select" or "continue"
    elseif ch == "q" then
        return "cancel"
    elseif ch == "f" then
        state.mode = "filter"
        state.cursor = 1
    elseif ch == "G" then
        state.cursor = math.max(1, #state.view)
    elseif ch == "g" then
        state.pending_g = true
    end
    return "continue"
end

--- Feed the latest raw Input value. Returns "continue", "select", or "cancel".
--- Appended characters are commands in normal mode and query text in filter mode.
function M.feed(state, value)
    local old = state.raw
    if value == old then
        return "continue"
    end

    -- Text inserted at the end: process each appended code point in order.
    if value:sub(1, #old) == old then
        state.raw = value
        local appended = value:sub(#old + 1)
        for ch in utf8_chars(appended) do
            local status = handle_char(state, ch)
            if status ~= "continue" then
                return status
            end
        end
        return "continue"
    end

    -- Backspace, Ctrl+u, or Ctrl+w removed a suffix from the raw input.
    if value == "" or old:sub(1, #value) == value then
        local removed = #old - #value
        state.raw = value
        state.pending_g = false
        -- Backspace/Ctrl+u/Ctrl+w also edit an accepted filter while navigating.
        if state.mode == "filter" or state.query ~= "" then
            if removed >= #state.query then
                state.query = ""
            else
                state.query = state.query:sub(1, #state.query - removed)
            end
            refresh(state)
            state.cursor = 1
            if state.query == "" then
                state.mode = "normal"
            end
        end
        return "continue"
    end

    -- Cursor movement followed by mid-string editing is outside the supported
    -- command stream. Resynchronize so later appended keys still work.
    state.raw = value
    state.pending_g = false
    return "continue"
end

return M
