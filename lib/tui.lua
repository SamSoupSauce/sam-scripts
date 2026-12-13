-- lib/tui.lua — Minimal TrueColor termbox2 single-line bar with slash/colon
-- autocomplete, up/down history, left/right UTF-8 editing, and vim handoff.
local bit = require("bit")
local sys = require("sys")
local tb  = require("tb")

local M = {}

M.COMMANDS = {
    { name = ":edit",    args = "",       desc = "Edit multi-line prompt in vim and submit on :wq" },
    { name = ":log",     args = "",       desc = "View full session transcript in vim -R" },
    { name = ":history", args = "",       desc = "Alias for :log (view transcript in vim -R)" },
    { name = ":view",    args = "<path>", desc = "Open file read-only in vim -R" },
    { name = ":open",    args = "<path>", desc = "Open file read-write in vim" },
    { name = "/edit",    args = "",       desc = "Alias for :edit" },
    { name = "/log",     args = "",       desc = "Alias for :log" },
    { name = "/help",    args = "",       desc = "Show available commands" },
    { name = "/status",  args = "",       desc = "Show model, daemon, token, and context stats" },
    { name = "/model",   args = "[name]", desc = "Show or switch active model" },
    { name = "/compact", args = "",       desc = "Prune older tool outputs/turns in daemon" },
    { name = "/clear",   args = "",       desc = "Clear conversation context" },
    { name = "/journal", args = "",       desc = "Show recent ~/.ss/journal.json entries" },
    { name = "/memory",  args = "",       desc = "Show ~/.ss/MEMORY.md contents" },
    { name = "/tools",   args = "[list|load|unload|refresh]",              desc = "Manage & reload daemon tools" },
    { name = "/skills",  args = "[add|load|unload|remove|reload|check]",    desc = "Manage & validate daemon skills" },
    { name = "/exit",    args = "",       desc = "Exit frontend (daemon keeps running)" },
    { name = "/quit",    args = "",       desc = "Exit frontend (daemon keeps running)" },
}
-- Keep SLASH_COMMANDS alias for backwards compatibility
M.SLASH_COMMANDS = M.COMMANDS

---------------------------------------------------------------------------
-- UTF-8 & Temp File Helpers
---------------------------------------------------------------------------
local function cp_to_utf8(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(
            0xC0 + bit.rshift(cp, 6),
            0x80 + bit.band(cp, 0x3F)
        )
    elseif cp < 0x10000 then
        return string.char(
            0xE0 + bit.rshift(cp, 12),
            0x80 + bit.band(bit.rshift(cp, 6), 0x3F),
            0x80 + bit.band(cp, 0x3F)
        )
    else
        return string.char(
            0xF0 + bit.rshift(cp, 18),
            0x80 + bit.band(bit.rshift(cp, 12), 0x3F),
            0x80 + bit.band(bit.rshift(cp, 6), 0x3F),
            0x80 + bit.band(cp, 0x3F)
        )
    end
end

local function split_utf8(s)
    local chars = {}
    local i = 1
    local len = #s
    while i <= len do
        local b = s:byte(i)
        local n = 1
        if b >= 0xF0 then n = 4
        elseif b >= 0xE0 then n = 3
        elseif b >= 0xC0 then n = 2
        end
        if i + n - 1 > len then n = len - i + 1 end
        chars[#chars + 1] = s:sub(i, i + n - 1)
        i = i + n
    end
    return chars
end

local function slice_chars(chars, a, b)
    local out = {}
    local stop = math.min(#chars, b or #chars)
    for i = math.max(1, a), stop do
        out[#out + 1] = chars[i]
    end
    return table.concat(out)
end

local function flatten_single_line(s)
    return tostring(s or ""):gsub("[\r\n]+", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
end

local tmp_seq = 0
local function make_temp_file(prefix, ext, ss_root)
    tmp_seq = tmp_seq + 1
    local dir = sys.getenv("TEMP") or sys.getenv("TMP") or sys.getenv("TMPDIR")
        or (sys.is_windows and (ss_root or sys.ss_root()) or "/tmp")
    return sys.join(dir, string.format("%s_%d_%d%s", prefix or "ss", os.time(), tmp_seq, ext or ".tmp"))
end

---------------------------------------------------------------------------
-- TrueColor Theme
---------------------------------------------------------------------------
local function build_palette()
    return {
        bg_main         = tb.rgb(13, 17, 23),
        bg_bar          = tb.rgb(22, 27, 34),
        bg_input        = tb.rgb(28, 33, 43),
        bg_popup        = tb.rgb(33, 38, 45),
        bg_sel          = tb.rgb(31, 111, 235),
        fg_text         = tb.rgb(230, 237, 243),
        fg_muted        = tb.rgb(139, 148, 158),
        fg_accent       = tb.rgb(88, 166, 255, tb.BOLD),
        fg_cmd          = tb.rgb(63, 185, 80, tb.BOLD),
        fg_tool         = tb.rgb(210, 153, 34),
        fg_ok           = tb.rgb(63, 185, 80),
        fg_err          = tb.rgb(248, 81, 73, tb.BOLD),
        fg_border_cmd   = tb.rgb(63, 185, 80),
        fg_sel          = tb.rgb(255, 255, 255, tb.BOLD),
    }
end

---------------------------------------------------------------------------
-- TUI State Object
---------------------------------------------------------------------------
local State = {}
State.__index = State

function M.new(opts)
    opts = opts or {}
    local self = setmetatable({
        model          = opts.model or "model",
        base_url       = opts.base_url or "",
        daemon_pid     = opts.daemon_pid,
        session_id     = opts.session_id or "default",
        status_text    = opts.status_text or "Ready",
        token_text     = opts.token_text or "",
        tail_text      = opts.welcome or "",
        tail_kind      = "info",
        log_entries    = (opts.welcome and opts.welcome ~= "") and { { text = opts.welcome, kind = "info" } } or {},
        scroll_offset  = 0,
        streaming_open = false,
        commands       = opts.commands or M.COMMANDS,
        history        = {},
        history_file   = opts.history_file,
        hist_idx       = 1,
        draft_text     = "",
        chars          = {},
        cursor         = 0,
        input_scroll   = 0,
        ac_index       = 1,
        ac_dismissed   = false,
        busy           = false,
        tty_file       = opts.tty_file,
        output_mode    = opts.output_mode,
        input_mode     = opts.input_mode,
        truecolor      = opts.truecolor,
        ss_root        = opts.ss_root or sys.ss_root(),
        vim_bin        = opts.vim_bin or "vim",
        exec_fn        = opts.exec_fn or sys.exec,
        get_transcript = opts.get_transcript,
        on_idle_tick   = opts.on_idle_tick,
        pal            = build_palette(),
    }, State)

    if opts.history then
        for _, item in ipairs(opts.history) do
            if type(item) == "string" and item:match("%S") then
                self.history[#self.history + 1] = item
            end
        end
    elseif self.history_file then
        self:load_history()
    end
    self.hist_idx = #self.history + 1
    return self
end

function State:load_history()
    if not self.history_file then return end
    local f = io.open(self.history_file, "rb")
    if not f then return end
    local raw = f:read("*a") or ""
    f:close()
    for line in raw:gmatch("[^\r\n]+") do
        if line:match("%S") then
            self.history[#self.history + 1] = line
        end
    end
    while #self.history > 200 do
        table.remove(self.history, 1)
    end
end

function State:save_history()
    if not self.history_file then return end
    local f = io.open(self.history_file, "wb")
    if not f then return end
    for _, line in ipairs(self.history) do
        f:write(line .. "\n")
    end
    f:close()
end

function State:push_log(text, kind)
    local s = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    if s == "" then return end
    self.streaming_open = false
    self.log_entries[#self.log_entries + 1] = { text = s, kind = kind or "info" }
    while #self.log_entries > 400 do
        table.remove(self.log_entries, 1)
    end
    self.scroll_offset = 0
end

function State:set_tail(text, kind)
    local raw = tostring(text or "")
    self.tail_text = flatten_single_line(raw)
    if kind then self.tail_kind = kind end
    if raw:match("%S") then
        self:push_log(raw, kind or self.tail_kind)
    end
end

function State:append_tail(chunk, kind)
    local raw = tostring(chunk or "")
    if raw == "" then return end
    local add = raw:gsub("[\r\n]+", " ")
    local combined = (self.tail_text or "") .. add
    local chars = split_utf8(combined)
    if #chars > 240 then
        combined = slice_chars(chars, #chars - 239, #chars)
    end
    self.tail_text = combined
    if kind then self.tail_kind = kind end

    local norm = raw:gsub("\r\n", "\n"):gsub("\r", "\n")
    if not self.streaming_open or #self.log_entries == 0 then
        self.log_entries[#self.log_entries + 1] = { text = norm, kind = kind or "text" }
        self.streaming_open = true
    else
        local last = self.log_entries[#self.log_entries]
        last.text = last.text .. norm
    end
    self.scroll_offset = 0
end
function State:get_text()
    return table.concat(self.chars)
end

function State:set_text(s)
    self.chars = split_utf8(tostring(s or ""))
    self.cursor = #self.chars
    self.input_scroll = 0
    self.ac_index = 1
    self.ac_dismissed = false
end

function State:clear_input()
    self.chars = {}
    self.cursor = 0
    self.input_scroll = 0
    self.ac_index = 1
    self.ac_dismissed = false
end

function State:push_history(line)
    local flat = flatten_single_line(line)
    if flat == "" then return end
    if self.history[#self.history] ~= flat then
        self.history[#self.history + 1] = flat
        while #self.history > 200 do
            table.remove(self.history, 1)
        end
        self:save_history()
    end
    self.hist_idx = #self.history + 1
    self.draft_text = ""
end

function State:history_up()
    if #self.history == 0 then return false end
    if self.hist_idx > #self.history then
        self.draft_text = self:get_text()
    end
    if self.hist_idx > 1 then
        self.hist_idx = self.hist_idx - 1
        self:set_text(self.history[self.hist_idx])
        return true
    end
    return false
end

function State:history_down()
    if self.hist_idx <= #self.history then
        self.hist_idx = self.hist_idx + 1
        if self.hist_idx > #self.history then
            self:set_text(self.draft_text)
        else
            self:set_text(self.history[self.hist_idx])
        end
        return true
    end
    return false
end

-- UTF-8 cursor editing
function State:move_left()
    if self.cursor > 0 then
        self.cursor = self.cursor - 1
        return true
    end
    return false
end

function State:move_right()
    if self.cursor < #self.chars then
        self.cursor = self.cursor + 1
        return true
    end
    return false
end

function State:home()
    self.cursor = 0
end

function State:end_cursor()
    self.cursor = #self.chars
end

function State:insert_str(s)
    local added = split_utf8(tostring(s or ""))
    if #added == 0 then return end
    for _, ch in ipairs(added) do
        self.cursor = self.cursor + 1
        table.insert(self.chars, self.cursor, ch)
    end
    self.ac_index = 1
    self.ac_dismissed = false
end

function State:backspace()
    if self.cursor > 0 then
        table.remove(self.chars, self.cursor)
        self.cursor = self.cursor - 1
        self.ac_index = 1
        self.ac_dismissed = false
        return true
    end
    return false
end

function State:delete_char()
    if self.cursor < #self.chars then
        table.remove(self.chars, self.cursor + 1)
        self.ac_index = 1
        self.ac_dismissed = false
        return true
    end
    return false
end

function State:delete_word_left()
    if self.cursor == 0 then return false end
    while self.cursor > 0 and self.chars[self.cursor] == " " do
        table.remove(self.chars, self.cursor)
        self.cursor = self.cursor - 1
    end
    while self.cursor > 0 and self.chars[self.cursor] ~= " " do
        table.remove(self.chars, self.cursor)
        self.cursor = self.cursor - 1
    end
    self.ac_index = 1
    self.ac_dismissed = false
    return true
end

function State:delete_to_end()
    while #self.chars > self.cursor do
        table.remove(self.chars)
    end
end

function State:delete_to_start()
    while self.cursor > 0 do
        table.remove(self.chars, 1)
        self.cursor = self.cursor - 1
    end
end

local SUBCOMMAND_COMPLETIONS = {
    ["/skills"] = {
        { name = "/skills list",   args = "",                    desc = "List all discovered skills and status" },
        { name = "/skills add",    args = "<name|path>",         desc = "Add/import a skill into ~/.ss/skills/" },
        { name = "/skills load",   args = "<name|path|*>",       desc = "Enable or load external skill at runtime" },
        { name = "/skills unload", args = "<name|*>",            desc = "Disable skill in current session" },
        { name = "/skills remove", args = "<name>",              desc = "Remove skill from disk or detach external" },
        { name = "/skills reload", args = "[name]",              desc = "Re-scan & re-parse skills from disk" },
        { name = "/skills check",  args = "[name]",              desc = "Validate skill frontmatter & structure" },
    },
    ["/tools"] = {
        { name = "/tools list",    args = "",                    desc = "List discovered tools and status" },
        { name = "/tools load",    args = "<name|path>",         desc = "Enable or load .lua tool at runtime" },
        { name = "/tools unload",  args = "<name>",              desc = "Disable tool in current session" },
        { name = "/tools refresh", args = "",                    desc = "Re-scan tools from disk" },
    },
}

-- Slash & colon command autocomplete
function State:get_completions()
    if self.ac_dismissed then return {}, 1, "" end
    local text = self:get_text()
    local low = text:lower()
    local matches = {}

    local base, sub_prefix = low:match("^(/[a-z]+)%s+([^%s]*)$")
    if base and SUBCOMMAND_COMPLETIONS[base] then
        local norm_low = base .. " " .. sub_prefix
        for _, cmd in ipairs(SUBCOMMAND_COMPLETIONS[base]) do
            if cmd.name:sub(1, #norm_low):lower() == norm_low then
                matches[#matches + 1] = cmd
            end
        end
    elseif text:match("^[:/][^%s]*$") then
        for _, cmd in ipairs(self.commands) do
            if cmd.name:sub(1, #low):lower() == low then
                matches[#matches + 1] = cmd
            end
        end
    else
        return {}, 1, ""
    end

    if #matches == 0 then return {}, 1, "" end
    local idx = math.max(1, math.min(#matches, self.ac_index))
    local sel = matches[idx]
    local ghost = ""
    if #sel.name > #text and self.cursor == #self.chars then
        ghost = sel.name:sub(#text + 1)
    end
    return matches, idx, ghost
end

function State:autocomplete_tab()
    local matches, idx = self:get_completions()
    if #matches == 0 then return false end
    local text = self:get_text()
    local sel = matches[idx]
    if text:lower() == sel.name:lower() and #matches > 1 then
        idx = (idx % #matches) + 1
        self.ac_index = idx
        sel = matches[idx]
    end
    local completed = sel.name .. ((sel.args and sel.args ~= "") and " " or "")
    self.chars = split_utf8(completed)
    self.cursor = #self.chars
    self.ac_dismissed = false
    return true
end

---------------------------------------------------------------------------
-- termbox2 Suspend -> vim -> Resume Lifecycle
---------------------------------------------------------------------------
function State:resume_tb()
    if self.tty_file then
        tb.init_file(self.tty_file)
    else
        tb.init()
    end
    if self.output_mode then
        tb.set_output_mode(self.output_mode)
    elseif self.truecolor ~= false then
        tb.set_output_mode(tb.OUTPUT_TRUECOLOR)
    end
    if self.input_mode then
        tb.set_input_mode(self.input_mode)
    end
end

function State:run_vim(vim_args_str)
    tb.shutdown()
    local cmd = string.format("%s %s", self.vim_bin or "vim", vim_args_str)
    local ok_exec, rc_or_err = xpcall(function()
        return self.exec_fn(cmd)
    end, debug.traceback)
    self:resume_tb()
    self:render()
    if not ok_exec then
        error(rc_or_err)
    end
    return rc_or_err
end

function State:handle_vim_command(line)
    local prefix, cmd, arg = line:match("^([:/])(%S+)%s*(.*)$")
    if not cmd then return nil end
    cmd = cmd:lower()
    arg = (arg or ""):match("^%s*(.-)%s*$")

    if cmd == "edit" then
        local tmp = make_temp_file("ss_edit", ".md", self.ss_root)
        local initial = (arg ~= "") and arg or self:get_text()
        local wf = assert(io.open(tmp, "wb"))
        wf:write(initial)
        wf:close()

        local ok_v, rc = pcall(function()
            return self:run_vim('"' .. tmp .. '"')
        end)
        local rf = io.open(tmp, "rb")
        local saved = rf and rf:read("*a") or ""
        if rf then rf:close() end
        os.remove(tmp)

        if not ok_v then
            self:set_tail("vim error: " .. tostring(rc), "error")
            return { handled = true }
        end
        if rc ~= 0 then
            self:set_tail("vim exited with code " .. tostring(rc) .. "; edit cancelled.", "error")
            return { handled = true }
        end
        saved = saved:gsub("[\r\n]+$", "")
        if not saved:match("%S") then
            self:set_tail("Empty buffer; nothing submitted.", "info")
            return { handled = true }
        end
        return { handled = true, submit_text = saved }

    elseif cmd == "log" or cmd == "history" then
        local text = "(transcript is empty)"
        if self.get_transcript then
            local ok_t, tr = pcall(self.get_transcript)
            if ok_t and type(tr) == "string" and tr:match("%S") then
                text = tr
            elseif not ok_t then
                self:set_tail("Failed fetching log: " .. tostring(tr), "error")
                return { handled = true }
            end
        end
        local tmp = make_temp_file("ss_log", ".log", self.ss_root)
        local wf = assert(io.open(tmp, "wb"))
        wf:write(text .. "\n")
        wf:close()

        local ok_v, rc = pcall(function()
            return self:run_vim('-R "' .. tmp .. '"')
        end)
        os.remove(tmp)
        if not ok_v then
            self:set_tail("vim -R error: " .. tostring(rc), "error")
        else
            self:set_tail("Closed transcript viewer.", "info")
        end
        return { handled = true }

    elseif cmd == "view" or cmd == "open" then
        if arg == "" then
            self:set_tail(string.format("Usage: %s%s <path>", prefix, cmd), "error")
            return { handled = true }
        end
        local flags = (cmd == "view") and '-R "' .. arg .. '"' or '"' .. arg .. '"'
        local ok_v, rc = pcall(function()
            return self:run_vim(flags)
        end)
        if not ok_v then
            self:set_tail("vim error: " .. tostring(rc), "error")
        else
            self:set_tail(string.format("Returned from vim (%s %s).", cmd, arg), "info")
        end
        return { handled = true }
    end

    return nil
end

---------------------------------------------------------------------------
-- Minimal Single-Line Bar Rendering
---------------------------------------------------------------------------
local function fill_rect(x, y, w, h, ch, fg, bg)
    for row = y, y + h - 1 do
        for col = x, x + w - 1 do
            tb.set_cell(col, row, ch, fg, bg)
        end
    end
end

local function print_clipped(x, y, max_w, fg, bg, text)
    if max_w <= 0 then return end
    local chars = split_utf8(tostring(text or ""))
    local s = (#chars > max_w) and slice_chars(chars, 1, max_w) or table.concat(chars)
    tb.print(x, y, fg, bg, s)
end

function State:render()
    if not tb.is_active() then return end
    local w, h = tb.width(), tb.height()
    if w < 10 or h < 4 then return end

    local p = self.pal
    tb.clear(p.fg_text, p.bg_main)
    local hud_y    = h - 3
    local input_y  = h - 2
    local footer_y = h - 1

    -- 0) Main Scrollable Viewport (rows 0 .. hud_y - 1)
    if hud_y > 0 and self.log_entries and #self.log_entries > 0 then
        local wrapped = {}
        local wrap_w = math.max(10, w - 2)
        for _, entry in ipairs(self.log_entries) do
            local fg = p.fg_text
            if entry.kind == "tool" then fg = p.fg_tool
            elseif entry.kind == "error" then fg = p.fg_err
            elseif entry.kind == "info" then fg = p.fg_ok
            end
            local raw_text = tostring(entry.text or "")
            local pos = 1
            local len = #raw_text
            while pos <= len do
                local nl = raw_text:find("\n", pos, true)
                local line_str
                if nl then
                    line_str = raw_text:sub(pos, nl - 1)
                    pos = nl + 1
                else
                    line_str = raw_text:sub(pos)
                    pos = len + 1
                end
                local lchars = split_utf8(line_str)
                if #lchars == 0 then
                    wrapped[#wrapped + 1] = { text = "", fg = fg }
                else
                    local idx = 1
                    while idx <= #lchars do
                        wrapped[#wrapped + 1] = {
                            text = slice_chars(lchars, idx, idx + wrap_w - 1),
                            fg   = fg,
                        }
                        idx = idx + wrap_w
                    end
                end
            end
            if nl == len then
                wrapped[#wrapped + 1] = { text = "", fg = fg }
            end
        end

        local total = #wrapped
        local max_scroll = math.max(0, total - hud_y)
        if self.scroll_offset > max_scroll then self.scroll_offset = max_scroll end
        if self.scroll_offset < 0 then self.scroll_offset = 0 end

        local end_idx = total - self.scroll_offset
        local start_idx = math.max(1, end_idx - hud_y + 1)
        local row = 0
        for i = start_idx, end_idx do
            if row >= hud_y then break end
            local item = wrapped[i]
            if item.text ~= "" then
                tb.print(1, row, item.fg, p.bg_main, item.text)
            end
            row = row + 1
        end
    end

    -- 1) Single-line Status / Token HUD + Live Streaming Tail (row h - 3)
    fill_rect(0, hud_y, w, 1, " ", p.fg_text, p.bg_bar)
    local pid_part = self.daemon_pid and (" pid:" .. tostring(self.daemon_pid)) or ""
    local hud_left = string.format(" ss│%s%s│%s ", tostring(self.model), pid_part, tostring(self.status_text))
    local hud_left_chars = split_utf8(hud_left)
    print_clipped(0, hud_y, w, p.fg_accent, p.bg_bar, hud_left)

    local tok_str = (self.token_text ~= "") and (" " .. self.token_text .. " ") or ""
    local tok_w = #split_utf8(tok_str)
    if tok_w > 0 and #hud_left_chars + tok_w < w then
        tb.print(w - tok_w, hud_y, p.fg_ok, p.bg_bar, tok_str)
    else
        tok_w = 0
    end

    local tail_start = #hud_left_chars
    local tail_max = w - tail_start - tok_w - 1
    if tail_max > 4 and self.tail_text ~= "" then
        local tail_fg = p.fg_muted
        if self.tail_kind == "tool" then tail_fg = p.fg_tool
        elseif self.tail_kind == "error" then tail_fg = p.fg_err
        elseif self.tail_kind == "info" then tail_fg = p.fg_ok
        else tail_fg = p.fg_text
        end
        local tchars = split_utf8(self.tail_text)
        local display_tail = (#tchars > tail_max)
            and ("…" .. slice_chars(tchars, #tchars - tail_max + 2, #tchars))
            or self.tail_text
        print_clipped(tail_start, hud_y, tail_max, tail_fg, p.bg_bar, display_tail)
    end

    -- 2) Single-line Input Prompt (row h - 2)
    fill_rect(0, input_y, w, 1, " ", p.fg_text, p.bg_input)
    local text = self:get_text()
    local first_ch = text:sub(1, 1)
    local is_cmd = (first_ch == "/" or first_ch == ":")
    local prompt_fg = is_cmd and p.fg_cmd or p.fg_accent
    local prefix = " › "
    local prefix_w = 3
    local inner_w = math.max(1, w - prefix_w - 1)
    tb.print(0, input_y, prompt_fg, p.bg_input, prefix)

    if self.cursor < self.input_scroll then
        self.input_scroll = self.cursor
    elseif self.cursor - self.input_scroll >= inner_w then
        self.input_scroll = self.cursor - inner_w + 1
    end

    local vis_text = slice_chars(self.chars, self.input_scroll + 1, self.input_scroll + inner_w)
    local vis_len = #split_utf8(vis_text)
    if vis_len > 0 then
        tb.print(prefix_w, input_y, p.fg_text, p.bg_input, vis_text)
    end

    local matches, ac_idx, ghost = self:get_completions()
    if ghost ~= "" and vis_len < inner_w then
        print_clipped(prefix_w + vis_len, input_y, inner_w - vis_len, p.fg_muted, p.bg_input, ghost)
    end

    -- 3) Compact Hint Footer (row h - 1)
    fill_rect(0, footer_y, w, 1, " ", p.fg_muted, p.bg_bar)
    local hints = self.busy
        and " Daemon executing turn... streaming live tail"
        or  " Enter:send │ Tab:complete │ ↑/↓:history │ ←/→:edit │ :edit :log :view :open │ Esc/Ctrl+C:quit"
    print_clipped(0, footer_y, w, p.fg_muted, p.bg_bar, hints)

    -- 4) Floating Slash / Colon Autocomplete Popup above HUD row (only when typing / or :)
    if #matches > 0 and hud_y >= 3 then
        local show_n = math.min(#matches, math.min(6, hud_y - 2))
        local pop_w = math.min(w - 2, 72)
        local pop_h = show_n + 2
        local pop_y = hud_y - pop_h
        local pop_x = 1

        fill_rect(pop_x, pop_y, pop_w, pop_h, " ", p.fg_text, p.bg_popup)
        tb.set_cell(pop_x, pop_y, "╭", p.fg_border_cmd, p.bg_popup)
        tb.set_cell(pop_x + pop_w - 1, pop_y, "╮", p.fg_border_cmd, p.bg_popup)
        tb.set_cell(pop_x, pop_y + pop_h - 1, "╰", p.fg_border_cmd, p.bg_popup)
        tb.set_cell(pop_x + pop_w - 1, pop_y + pop_h - 1, "╯", p.fg_border_cmd, p.bg_popup)
        for col = pop_x + 1, pop_x + pop_w - 2 do
            tb.set_cell(col, pop_y, "─", p.fg_border_cmd, p.bg_popup)
            tb.set_cell(col, pop_y + pop_h - 1, "─", p.fg_border_cmd, p.bg_popup)
        end
        for row = pop_y + 1, pop_y + pop_h - 2 do
            tb.set_cell(pop_x, row, "│", p.fg_border_cmd, p.bg_popup)
            tb.set_cell(pop_x + pop_w - 1, row, "│", p.fg_border_cmd, p.bg_popup)
        end
        if pop_w > 18 then
            tb.print(pop_x + 2, pop_y, p.fg_border_cmd, p.bg_popup, " Commands (Tab) ")
        end

        local win_start = 1
        if ac_idx > show_n then win_start = ac_idx - show_n + 1 end
        for row_i = 0, show_n - 1 do
            local cmd = matches[win_start + row_i]
            local is_sel = (win_start + row_i == ac_idx)
            local rbg = is_sel and p.bg_sel or p.bg_popup
            local rfg = is_sel and p.fg_sel or p.fg_accent
            local dfg = is_sel and p.fg_sel or p.fg_muted
            local ry = pop_y + 1 + row_i
            fill_rect(pop_x + 1, ry, pop_w - 2, 1, " ", rfg, rbg)
            local cmd_col = cmd.name .. ((cmd.args ~= "") and (" " .. cmd.args) or "")
            local label_str = string.format(" %-16s ", cmd_col)
            print_clipped(pop_x + 1, ry, pop_w - 2, rfg, rbg, label_str)
            local label_len = #split_utf8(label_str)
            local rem_w = (pop_w - 2) - label_len
            if rem_w > 2 then
                print_clipped(pop_x + 1 + label_len, ry, rem_w, dfg, rbg, cmd.desc)
            end
        end
    end

    if self.busy then
        tb.hide_cursor()
    else
        local cursor_x = prefix_w + (self.cursor - self.input_scroll)
        cursor_x = math.max(prefix_w, math.min(w - 1, cursor_x))
        tb.set_cursor(cursor_x, input_y)
    end

    tb.present()
end

---------------------------------------------------------------------------
-- Event Handling
---------------------------------------------------------------------------
function State:handle_event(ev)
    if not ev then return nil end
    if ev.type == tb.EVENT_RESIZE then
        return nil
    end
    if ev.type ~= tb.EVENT_KEY then
        return nil
    end

    local k  = ev.key
    local ch = ev.ch

    if k == tb.KEY_CTRL_C then
        return { action = "quit" }
    end
    if k == tb.KEY_CTRL_D and #self.chars == 0 then
        return { action = "quit" }
    end
    if k == tb.KEY_ESC then
        local matches = self:get_completions()
        if #matches > 0 then
            self.ac_dismissed = true
            return nil
        end
        return { action = "quit" }
    end

    if k == tb.KEY_ENTER then
        local text = self:get_text()
        self:clear_input()
        if text:match("%S") then
            self:push_history(text)
            return { action = "submit", text = text }
        end
        return nil
    end

    if k == tb.KEY_TAB then
        self:autocomplete_tab()
        return nil
    end

    if k == 0x0e or k == 0x10 then -- Ctrl+N / Ctrl+P
        local matches = self:get_completions()
        if #matches > 1 then
            if k == 0x0e then
                self.ac_index = (self.ac_index % #matches) + 1
            else
                self.ac_index = ((self.ac_index - 2) % #matches) + 1
            end
            return nil
        end
        if k == 0x0e then self:history_down() else self:history_up() end
        return nil
    end
    if tb.KEY_PGUP and k == tb.KEY_PGUP then
        self.scroll_offset = (self.scroll_offset or 0) + math.max(1, tb.height() - 5)
        return nil
    end
    if tb.KEY_PGDN and k == tb.KEY_PGDN then
        self.scroll_offset = math.max(0, (self.scroll_offset or 0) - math.max(1, tb.height() - 5))
        return nil
    end
    if k == tb.KEY_ARROW_UP then
        self:history_up()
        return nil
    end
    if k == tb.KEY_ARROW_DOWN then
        self:history_down()
        return nil
    end
    if k == tb.KEY_ARROW_LEFT then
        self:move_left()
        return nil
    end
    if k == tb.KEY_ARROW_RIGHT then
        self:move_right()
        return nil
    end
    if k == tb.KEY_HOME or k == 0x01 then
        self:home()
        return nil
    end
    if k == tb.KEY_END or k == 0x05 then
        self:end_cursor()
        return nil
    end

    if k == tb.KEY_BACKSPACE or k == tb.KEY_BACKSPACE2 then
        self:backspace()
        return nil
    end
    if k == tb.KEY_DELETE then
        self:delete_char()
        return nil
    end
    if k == 0x17 then
        self:delete_word_left()
        return nil
    end
    if k == 0x15 then
        self:delete_to_start()
        return nil
    end
    if k == 0x0b then
        self:delete_to_end()
        return nil
    end

    if k == tb.KEY_SPACE then
        self:insert_str(" ")
        return nil
    end
    if ch and ch >= 32 then
        self:insert_str(cp_to_utf8(ch))
        return nil
    end

    return nil
end

function State:read_command()
    self.busy = false
    while true do
        self:render()
        local ev
        if self.on_idle_tick then
            ev = tb.poll(30)
            if not ev then
                self.on_idle_tick(self)
            end
        else
            ev = tb.poll()
        end
        if ev then
            local res = self:handle_event(ev)
            if res then
                return res
            end
        end
    end
end

-- Panic-safe TUI loop inside tb.run(fn, opts)
function M.run(opts, on_submit)
    opts = opts or {}
    return tb.run(function()
        local state = M.new(opts)
        while true do
            local act = state:read_command()
            if act.action == "quit" then
                break
            elseif act.action == "submit" then
                local text = act.text
                local first = text:sub(1, 1)
                local vim_res = (first == ":" or first == "/") and state:handle_vim_command(text) or nil
                if vim_res then
                    if vim_res.submit_text then
                        state:push_history(vim_res.submit_text)
                        state:set_tail("› " .. vim_res.submit_text, "info")
                        state.busy = true
                        state:render()
                        local cont = on_submit(state, vim_res.submit_text)
                        state.busy = false
                        if cont == false then break end
                    end
                else
                    state:set_tail("› " .. text, "info")
                    state.busy = true
                    state:render()
                    local cont = on_submit(state, text)
                    state.busy = false
                    if cont == false then break end
                end
            end
        end
    end, opts)
end

return M
