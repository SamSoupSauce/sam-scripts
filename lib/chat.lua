local ffi      = require("ffi")
local sys      = require("sys")
local json     = require("json")
local argparse = require("argparse")
local net      = require("net")

local M = {}

if os.getenv("SS_IN_DAEMON") == "1" then
  error("Recursive 'ss chat' invocation blocked inside daemon shell_exec; use the 'lua_eval' tool instead.")
end

---------------------------------------------------------------------------
-- OS Detection, Temp Files, & File Helpers
---------------------------------------------------------------------------
local function detect_os()
    local raw = ffi.os:lower()
    if raw == "windows" then
        return "windows"
    elseif raw == "linux" then
        if sys.is_dir("/data/data/com.termux") or sys.getenv("ANDROID_ROOT") then
            return "android"
        end
        return "linux"
    elseif raw == "osx" then
        return "osx"
    end
    return raw
end

local tmp_seq = 0
local function make_temp_file(prefix, ss_root)
    tmp_seq = tmp_seq + 1
    local dir = sys.getenv("TEMP") or sys.getenv("TMP") or sys.getenv("TMPDIR")
        or (sys.is_windows and ss_root or "/tmp")
    local name = string.format("%s_%d_%d.tmp", prefix or "ss_chat", os.time(), tmp_seq)
    return sys.join(dir, name)
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function write_file(path, content)
    local parent = path:match("^(.*)[/\\][^/\\]+$")
    if parent and parent ~= "" then
        sys.mkdir_p(parent)
    end
    local f, err = io.open(path, "wb")
    if not f then return false, err end
    f:write(content)
    f:close()
    return true
end

local function utc_iso()
    return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

local function clamp_sentences(text, max_sentences, max_chars)
    local s = tostring(text or ""):gsub("%s+", " "):match("^%s*(.-)%s*$")
    if s == "" then return "" end
    local out = {}
    local count = 0
    for seg in s:gmatch("[^%.%!%?]+[%.%!%?]?") do
        local trimmed = seg:match("^%s*(.-)%s*$")
        if trimmed ~= "" then
            out[#out + 1] = trimmed
            count = count + 1
            if count >= (max_sentences or 3) then break end
        end
    end
    local joined = table.concat(out, " ")
    local limit = max_chars or 360
    if #joined > limit then
        joined = joined:sub(1, limit - 3) .. "..."
    end
    return joined
end

local function parse_frontmatter(text)
    local ok_yaml, yaml = pcall(require, "yaml")
    if ok_yaml and yaml.parse_frontmatter then
        return yaml.parse_frontmatter(text)
    end
    local fm, body = text:match("^%-%-%-\r?\n(.-)\r?\n%-%-%-\r?\n(.*)$")
    if not fm then return {}, text end
    local meta = {}
    for line in fm:gmatch("[^\r\n]+") do
        local k, v = line:match("^([%w_%-]+)%s*:%s*(.+)$")
        if k and v then
            meta[k] = v:gsub('^["\'](.-)["\']$', "%1")
        end
    end
    return meta, body
end

---------------------------------------------------------------------------
-- Journal Persistence (~/.ss/journal.json)
---------------------------------------------------------------------------
local function load_journal(journal_path)
    local raw = read_file(journal_path)
    if not raw or raw:match("^%s*$") then
        return {}, raw
    end
    local ok, data = pcall(json.decode, raw)
    if ok and type(data) == "table" then
        return data, raw
    end
    return {}, raw
end

local function save_journal(journal_path, entries, session_state)
    -- Keep the most recent 100 task entries to avoid unbounded growth
    while #entries > 100 do
        table.remove(entries, 1)
    end
    local encoded = json.encode(entries, 0) .. "\n"
    local ok, err = write_file(journal_path, encoded)
    if not ok then
        io.stderr:write("[ss chat] Warning: failed writing journal.json: " .. tostring(err) .. "\n")
    elseif session_state then
        session_state.last_journal_raw = encoded
    end
end

local function sync_journal_from_disk(session_state)
    if not session_state then return end
    local raw = read_file(session_state.journal_path)
    if raw and raw ~= session_state.last_journal_raw then
        local disk_entries = load_journal(session_state.journal_path)
        session_state.journal = disk_entries
        session_state.last_journal_raw = raw
        if session_state.task_entry then
            local cur_id = session_state.task_entry.id
            local matched = nil
            for _, e in ipairs(disk_entries) do
                if e.id == cur_id then
                    matched = e
                    break
                end
            end
            session_state.task_entry = matched
        end
    end
end

local function tick_journal_expirations(journal)
    local removed = 0
    for i = #journal, 1, -1 do
        local e = journal[i]
        if type(e.expires_in_turns) == "number" then
            if e.initial_expires_in_turns == nil then
                e.initial_expires_in_turns = e.expires_in_turns
            end
            e.expires_in_turns = e.expires_in_turns - 1
            if e.expires_in_turns <= 0 then
                table.remove(journal, i)
                removed = removed + 1
            end
        end
    end
    return removed
end

local function is_nonempty_str(v)
    return type(v) == "string" and v:match("%S") ~= nil
end

local function validate_entry_inclusion(cand)
    local orig_turns = cand.initial_expires_in_turns or cand.expires_in_turns
    if cand.include == true and orig_turns ~= 3 then
        if not is_nonempty_str(cand.include_reason) then
            return false, "include_reason is required when include=true and expires_in_turns is not 3"
        end
    end
    return true, nil
end

local function apply_journal_fields(entry, patch)
    local next_include = entry.include
    local next_reason  = entry.include_reason
    local next_exp     = entry.expires_in_turns
    local next_init    = entry.initial_expires_in_turns

    if patch.include ~= nil then
        if patch.include == "default" or patch.include == "clear" then
            next_include = nil
        elseif type(patch.include) == "boolean" then
            next_include = patch.include
        else
            return false, "include must be boolean or 'default'"
        end
    end

    if patch.include_reason ~= nil then
        if patch.include_reason == false or patch.include_reason == "" then
            next_reason = nil
        else
            next_reason = clamp_sentences(tostring(patch.include_reason), 3, 240)
        end
    end

    if patch.expires_in_turns ~= nil then
        if patch.expires_in_turns == false or patch.expires_in_turns == "clear" or patch.expires_in_turns == "" then
            next_exp = nil
            next_init = nil
        else
            local n = tonumber(patch.expires_in_turns)
            if not n or math.floor(n) ~= n or n < 1 then
                return false, "expires_in_turns must be an integer >= 1 (or false/'clear' to remove expiration)"
            end
            next_exp = n
            next_init = n
        end
    end

    local ok_inc, err_inc = validate_entry_inclusion({
        include = next_include,
        include_reason = next_reason,
        expires_in_turns = next_exp,
        initial_expires_in_turns = next_init,
    })
    if not ok_inc then
        return false, err_inc
    end

    entry.include = next_include
    entry.include_reason = next_reason
    entry.expires_in_turns = next_exp
    entry.initial_expires_in_turns = next_init

    if is_nonempty_str(patch.request_summary) then
        entry.request_summary = clamp_sentences(patch.request_summary, 3, 400)
    end
    if is_nonempty_str(patch.status) then
        entry.status = tostring(patch.status)
    end
    if is_nonempty_str(patch.attempt_summary) then
        if type(entry.attempts) ~= "table" then entry.attempts = {} end
        local idx = tonumber(patch.attempt_turn) and math.floor(tonumber(patch.attempt_turn)) or #entry.attempts
        if idx < 1 or idx > #entry.attempts then
            entry.attempts[#entry.attempts + 1] = {
                turn = #entry.attempts + 1,
                timestamp_utc = utc_iso(),
                summary = clamp_sentences(patch.attempt_summary, 3, 400),
                tools_used = {},
                steps = 0,
            }
        else
            entry.attempts[idx].summary = clamp_sentences(patch.attempt_summary, 3, 400)
        end
    end
    return true, nil
end

local function find_journal_entry(journal, spec)
    if type(spec.id) == "string" and spec.id ~= "" then
        for i, e in ipairs(journal) do
            if e.id == spec.id then return i, e end
        end
    end
    if spec.index ~= nil then
        local idx = math.floor(tonumber(spec.index) or 0)
        if idx >= 1 and idx <= #journal then
            return idx, journal[idx]
        end
    end
    return nil, nil
end

---------------------------------------------------------------------------
-- Token Estimation & Context Pruning
---------------------------------------------------------------------------
local function estimate_message_tokens(msg)
    local chars = 16
    if type(msg.content) == "string" then
        chars = chars + #msg.content
    end
    if type(msg.name) == "string" then
        chars = chars + #msg.name
    end
    if type(msg.tool_calls) == "table" then
        for _, tc in ipairs(msg.tool_calls) do
            chars = chars + 24
            if tc["function"] then
                chars = chars + #(tc["function"].name or "") + #(tc["function"].arguments or "")
            end
        end
    end
    return math.ceil(chars / 4)
end

local function estimate_context_tokens(messages, schemas)
    local total = 0
    for _, m in ipairs(messages) do
        total = total + estimate_message_tokens(m)
    end
    if schemas and #schemas > 0 then
        local ok, encoded = pcall(json.encode, schemas)
        if ok and type(encoded) == "string" then
            total = total + math.ceil(#encoded / 4)
        end
    end
    return total
end

-- Groups messages[2..#messages] into atomic turns so assistant(tool_calls) and
-- its following tool responses are never split apart.
local function build_turn_groups(messages)
    local groups = {}
    local i = 2
    while i <= #messages do
        local m = messages[i]
        if m.role == "user" then
            local g = { start_idx = i, end_idx = i, role = "user" }
            i = i + 1
            while i <= #messages and messages[i].role ~= "user" do
                g.end_idx = i
                i = i + 1
            end
            groups[#groups + 1] = g
        else
            local g = { start_idx = i, end_idx = i, role = m.role or "other" }
            i = i + 1
            while i <= #messages and messages[i].role == "tool" do
                g.end_idx = i
                i = i + 1
            end
            groups[#groups + 1] = g
        end
    end
    return groups
end

local function prune_tool_outputs_in_range(messages, max_idx, min_bytes, keep_recent_tools)
    local freed_bytes = 0
    local pruned_count = 0
    local threshold = min_bytes or 384
    local keep_n = keep_recent_tools or 0
    local eligible_end = max_idx

    if keep_n > 0 then
        local seen_tools = 0
        for i = max_idx, 2, -1 do
            if messages[i] and messages[i].role == "tool" then
                seen_tools = seen_tools + 1
                if seen_tools >= keep_n then
                    eligible_end = i - 1
                    break
                end
            end
        end
        if seen_tools < keep_n then
            return 0, 0
        end
    end

    for i = 2, eligible_end do
        local m = messages[i]
        if m and m.role == "tool" and type(m.content) == "string" and #m.content > threshold then
            local first_line = m.content:match("^([^\r\n]+)") or ""
            if #first_line > 120 then first_line = first_line:sub(1, 117) .. "..." end
            local orig_len = #m.content
            m.content = string.format(
                "[pruned tool output: %s, %d bytes; summary: %s]",
                tostring(m.name or "tool"), orig_len, first_line
            )
            freed_bytes = freed_bytes + (orig_len - #m.content)
            pruned_count = pruned_count + 1
        end
    end
    return pruned_count, freed_bytes
end

local function drop_oldest_turn_groups(messages, groups_to_drop, protect_from_idx)
    if groups_to_drop <= 0 then return 0 end
    local groups = build_turn_groups(messages)
    local dropped = 0
    local remove_end = 1
    for _, g in ipairs(groups) do
        if dropped >= groups_to_drop then break end
        if g.end_idx >= protect_from_idx then break end
        remove_end = g.end_idx
        dropped = dropped + 1
    end
    if remove_end > 1 then
        local new_msgs = { messages[1] }
        new_msgs[2] = {
            role = "user",
            content = string.format("[Context note: %d earlier turn(s) pruned. See ~/.ss/journal.json for prior summary.]", dropped)
        }
        for i = remove_end + 1, #messages do
            new_msgs[#new_msgs + 1] = messages[i]
        end
        for i = #messages, 1, -1 do messages[i] = nil end
        for i = 1, #new_msgs do messages[i] = new_msgs[i] end
    end
    return dropped
end

local function make_cli_ui()
    return {
        is_tui = false,
        on_token = function(tok)
            io.write(tok)
            io.flush()
        end,
        on_token_end = function()
            io.write("\n")
            io.flush()
        end,
        on_reasoning_start = function()
            io.stderr:write("[thinking] ")
        end,
        on_reasoning = function(tok)
            io.stderr:write(tok)
            io.stderr:flush()
        end,
        on_reasoning_end = function()
            io.stderr:write("\n")
            io.stderr:flush()
        end,
        on_log = function(_, text)
            io.stderr:write(tostring(text) .. "\n")
            io.stderr:flush()
        end,
        on_tokens = function(summary_line, _)
            io.stderr:write(summary_line .. "\n")
            io.stderr:flush()
        end,
    }
end

local function make_tui_ui(tui_state)
    return {
        is_tui = true,
        state = tui_state,
        on_token = function(tok)
            tui_state.status_text = "Streaming..."
            tui_state:append_tail(tok)
            tui_state:render()
        end,
        on_token_end = function()
            tui_state.status_text = "Ready"
            tui_state:render()
        end,
        on_reasoning_start = function()
            tui_state.status_text = "Thinking..."
            tui_state:set_tail("[thinking]")
            tui_state:render()
        end,
        on_reasoning = function(tok)
            tui_state:append_tail(tok)
            tui_state:render()
        end,
        on_reasoning_end = function()
            tui_state:render()
        end,
        on_log = function(kind, text)
            if kind == "tool" then
                tui_state.status_text = "Running tool..."
            elseif kind == "error" then
                tui_state.status_text = "Error"
            end
            tui_state:set_tail(text, kind)
            tui_state:render()
        end,
        on_tokens = function(summary_line, header_badge)
            tui_state.token_text = header_badge or ""
            tui_state:set_tail(summary_line, "info")
            tui_state:render()
        end,
    }
end

local function prune_context_auto(messages, schemas, cfg, protect_from_idx, ui)
    local win = cfg.context_window_tokens or 128000
    local threshold = math.floor(win * (cfg.prune_threshold or 0.75))
    local est = estimate_context_tokens(messages, schemas)
    if est <= threshold then
        return false, est
    end

    local target = math.floor(win * 0.60)
    local keep_turns = cfg.keep_recent_turns or 4
    local total_pruned_tools, freed_bytes = 0, 0
    if protect_from_idx >= 2 then
        total_pruned_tools, freed_bytes = prune_tool_outputs_in_range(
            messages, protect_from_idx - 1, 384, math.max(1, keep_turns)
        )
    end

    est = estimate_context_tokens(messages, schemas)
    local dropped_turns = 0
    while est > target do
        local cur_groups = build_turn_groups(messages)
        if #cur_groups <= math.max(1, keep_turns) then break end
        local d = drop_oldest_turn_groups(messages, 1, protect_from_idx)
        if d == 0 then break end
        dropped_turns = dropped_turns + d
        -- Recompute protect_from_idx relative to shifted array
        local removed_count = cur_groups[1].end_idx - cur_groups[1].start_idx -- plus 1 minus 1 (marker added)
        protect_from_idx = math.max(2, protect_from_idx - removed_count)
        est = estimate_context_tokens(messages, schemas)
    end

    if total_pruned_tools > 0 or dropped_turns > 0 then
        local msg = string.format(
            "[context] auto-pruned: %d tool output(s) (-%d bytes), %d older turn(s); est ctx ~%d tokens",
            total_pruned_tools, freed_bytes, dropped_turns, est
        )
        if ui and ui.on_log then ui.on_log("info", msg) else io.stderr:write(msg .. "\n") end
        return true, est
    end
    return false, est
end

---------------------------------------------------------------------------
-- Skill & Installed Package Tool Discovery
---------------------------------------------------------------------------
local function load_skills(ss_root)
    local skills_dir = sys.join(ss_root, "skills")
    local index = {}
    if not sys.is_dir(skills_dir) then return index end
    local entries = sys.listdir(skills_dir)
    table.sort(entries, function(a, b) return a.name < b.name end)
    for _, ent in ipairs(entries) do
        if ent.is_dir then
            local skill_md = sys.join(skills_dir, ent.name, "SKILL.md")
            local raw = read_file(skill_md)
            if raw then
                local meta, _ = parse_frontmatter(raw)
                index[#index + 1] = {
                    name = meta.name or ent.name,
                    description = meta.description or "",
                    path = skill_md,
                }
            end
        end
    end
    return index
end

local function discover_package_tools(ss_root, os_name)
    local registry = {}
    local schemas = {}

    local function register_tool(spec, pkg_dir)
        registry[spec.name] = {
            runtime = spec.runtime or "shell",
            entry   = spec.entry,
            cmd     = spec.cmd,
            pkg_dir = pkg_dir,
        }
        schemas[#schemas + 1] = {
            type = "function",
            ["function"] = {
                name = spec.name,
                description = spec.description or ("Tool from " .. pkg_dir),
                parameters = spec.parameters or {
                    type = "object",
                    properties = json.empty_object(),
                },
            },
        }
    end

    -- Built-in core tools: read_skill, ss_pkg, agent_control
    register_tool({
        name = "read_skill",
        description = "Load the full Markdown instructions of an installed skill by name.",
        runtime = "builtin_skill",
        parameters = {
            type = "object",
            properties = {
                name = { type = "string", description = "Exact skill name from Available Skills" }
            },
            required = { "name" }
        }
    }, ss_root)

    register_tool({
        name = "ss_pkg",
        description = "Run an ss package manager command (e.g., 'list', 'install <pkg> -y', 'info <pkg>').",
        runtime = "builtin_pkg",
        parameters = {
            type = "object",
            properties = {
                args = { type = "string", description = "Arguments passed to `ss pkg`" }
            },
            required = { "args" }
        }
    }, ss_root)

    register_tool({
        name = "agent_control",
        description = "Interact with the ss agent shell: update ~/.ss/journal.json (summaries, expiration, inclusion with reason, edit/remove past entries), adjust max_steps, or prune context.",
        runtime = "builtin_control",
        parameters = {
            type = "object",
            properties = {
                journal_request          = { type = "string",  description = "1-3 sentence summary of what the user asked you to do" },
                journal_attempt          = { type = "string",  description = "1-3 sentence summary of your attempt/progress this turn" },
                status                   = { type = "string",  description = "Task status: in_progress, completed, blocked, or failed" },
                journal_include          = { type = "boolean", description = "Set true to keep current entry included in system prompt (false to exclude)" },
                journal_include_reason   = { type = "string",  description = "Reason why entry is included (REQUIRED if include=true and expires_in_turns ~= 3)" },
                journal_expires_in_turns = { type = "integer", description = "Optional number of turns before current entry expires (>= 1)" },
                journal = {
                    type = "object",
                    description = "Manage any journal.json entry: action='list' | 'edit' | 'remove'",
                    properties = {
                        action           = { type = "string",  description = "list | edit | remove" },
                        id               = { type = "string",  description = "Target entry id (for edit/remove)" },
                        index            = { type = "integer", description = "1-based target entry index (for edit/remove)" },
                        request_summary  = { type = "string",  description = "Updated request summary (for edit)" },
                        attempt_summary  = { type = "string",  description = "Updated attempt summary (for edit)" },
                        attempt_turn     = { type = "integer", description = "1-based attempt index to edit (defaults to latest)" },
                        status           = { type = "string",  description = "Updated status (for edit)" },
                        include          = { type = "boolean", description = "Set true/false to include/exclude entry in system prompt" },
                        include_reason   = { type = "string",  description = "Reason for inclusion (REQUIRED when include=true and expires_in_turns ~= 3)" },
                        expires_in_turns = { type = "integer", description = "Turns until entry expires (>= 1; or false to clear)" }
                    }
                },
                max_steps = { type = "integer", description = "Update max_steps limit for the current turn (e.g. 24)" },
                prune     = {
                    type = "object",
                    description = "Optional context pruning directive",
                    properties = {
                        mode            = { type = "string", description = "tool_outputs | older_turns | keep_last_turns | inspect" },
                        count           = { type = "integer", description = "Number of older turns to drop (for older_turns)" },
                        keep_last_turns = { type = "integer", description = "Number of recent turns to keep (for keep_last_turns)" },
                        min_tool_bytes  = { type = "integer", description = "Minimum tool output byte size to prune (for tool_outputs)" },
                        reason          = { type = "string", description = "Brief reason for pruning" }
                    }
                }
            }
        }
    }, ss_root)

    register_tool({
        name = "update_agent_doc",
        description = "Update ~/.ss/soul.md or ~/.ss/instructions.md. ONLY call this tool when the user explicitly asks to modify your soul/persona or instructions.",
        runtime = "builtin_doc",
        parameters = {
            type = "object",
            properties = {
                file        = { type = "string",  description = "Target file: 'soul.md' or 'instructions.md'" },
                mode        = { type = "string",  description = "Update mode: 'replace' | 'append' | 'edit'" },
                content     = { type = "string",  description = "New content (for 'replace' or 'append')" },
                target      = { type = "string",  description = "Exact text to replace (for 'edit')" },
                replacement = { type = "string",  description = "Replacement text (for 'edit')" },
                replace_all = { type = "boolean", description = "Replace all matches (for 'edit')" }
            },
            required = { "file", "mode" }
        }
    }, ss_root)

    register_tool({
        name = "update_memory",
        description = "Update ~/.ss/MEMORY.md at your request: remember durable facts, preferences, or project notes (append/edit/replace), and request removal (remove) when an item is no longer needed.",
        runtime = "builtin_memory",
        parameters = {
            type = "object",
            properties = {
                mode        = { type = "string",  description = "Update mode: 'append' | 'remove' | 'edit' | 'replace'" },
                content     = { type = "string",  description = "Memory text to append/replace (or entry to remove if target is omitted)" },
                target      = { type = "string",  description = "Exact text or line to edit/remove (for 'edit' or 'remove')" },
                replacement = { type = "string",  description = "Replacement text (for 'edit')" },
                replace_all = { type = "boolean", description = "Apply to all occurrences (for 'edit' or 'remove')" }
            },
            required = { "mode" }
        }
    }, ss_root)

    -- Scan installed packages in ~/.ss/pkg/installed/*.json (flat, no OS subfolder)
    local installed_dir = sys.join(ss_root, "pkg", "installed")
    local pkgs_dir = sys.join(ss_root, "pkg", "packages", os_name)
    if sys.is_dir(installed_dir) and sys.is_dir(pkgs_dir) then
        local entries = sys.listdir(installed_dir)
        table.sort(entries, function(a, b) return a.name < b.name end)
        for _, ent in ipairs(entries) do
            if not ent.is_dir and ent.name:match("%.json$") then
                local receipt_raw = read_file(sys.join(installed_dir, ent.name))
                local pkg_name = ent.name:gsub("%.json$", "")
                if receipt_raw then
                    local ok_r, rec = pcall(json.decode, receipt_raw)
                    if ok_r and type(rec) == "table" and type(rec.name) == "string" and rec.name ~= "" then
                        pkg_name = rec.name
                    end
                end
                local pkg_dir = sys.join(pkgs_dir, pkg_name)
                if sys.is_dir(pkg_dir) then
                    local tools_lua = sys.join(pkg_dir, "tools.lua")
                    local fn = loadfile(tools_lua)
                    if fn then
                        local ok, tools = pcall(fn)
                        if ok and type(tools) == "table" then
                            for _, t in ipairs(tools) do
                                t.runtime = t.runtime or "luajit"
                                register_tool(t, pkg_dir)
                            end
                        end
                    end
                    local pkg_json = read_file(sys.join(pkg_dir, "package.json"))
                    if pkg_json then
                        local ok, meta = pcall(json.decode, pkg_json)
                        if ok and type(meta) == "table" and type(meta.tools) == "table" then
                            for _, t in ipairs(meta.tools) do
                                register_tool(t, pkg_dir)
                            end
                        end
                    end
                end
            end
        end
    end
    -- Scan standalone drop-in tools in ~/.ss/tools/*.lua and any extra loaded tool files
    local function register_lua_tool_file(file_path)
        local fn = loadfile(file_path)
        if not fn then return nil, "compile error in " .. file_path end
        local ok_f, mod = pcall(fn)
        if not ok_f or type(mod) ~= "table" then return nil, "failed loading " .. file_path end
        local dir = file_path:match("^(.*)[/\\][^/\\]+$") or ss_root
        local entry = file_path:match("([^/\\]+)$") or file_path
        local added = {}
        local function add_one(spec_tbl)
            local s = spec_tbl["function"] or spec_tbl
            if type(s) == "table" and type(s.name) == "string" and s.name ~= "" then
                register_tool({
                    name        = s.name,
                    description = s.description,
                    parameters  = s.parameters,
                    runtime     = spec_tbl.runtime or s.runtime or "luajit",
                    entry       = spec_tbl.entry or s.entry or entry,
                    cmd         = spec_tbl.cmd or s.cmd,
                }, dir)
                added[#added + 1] = s.name
            end
        end
        if type(mod.spec) == "table" then
            add_one(mod.spec)
        elseif #mod > 0 then
            for _, item in ipairs(mod) do
                if type(item) == "table" then add_one(item) end
            end
        end
        return added
    end

    local tools_dir = sys.join(ss_root, "tools")
    if sys.is_dir(tools_dir) then
        local t_entries = sys.listdir(tools_dir)
        table.sort(t_entries, function(a, b) return a.name < b.name end)
        for _, ent in ipairs(t_entries) do
            if not ent.is_dir and ent.name:match("%.lua$") then
                register_lua_tool_file(sys.join(tools_dir, ent.name))
            end
        end
    end

    if type(_G._SS_EXTRA_TOOL_FILES) == "table" then
        for path, enabled_flag in pairs(_G._SS_EXTRA_TOOL_FILES) do
            if enabled_flag and sys.is_file(path) then
                register_lua_tool_file(path)
            end
        end
    end

    return registry, schemas
end

---------------------------------------------------------------------------
-- Built-in Control Tool Handler
---------------------------------------------------------------------------
local function handle_agent_control(args, ctx)
    local cfg = ctx.cfg
    local messages = ctx.messages
    local schemas = ctx.schemas
    local turn_state = ctx.turn_state

    sync_journal_from_disk(ctx.session_state)
    local journal = ctx.session_state.journal

    local changes = {}
    local errors = {}

    local cur_patch = {}
    local has_cur_patch = false
    if is_nonempty_str(args.journal_request) then
        cur_patch.request_summary = args.journal_request
        has_cur_patch = true
    end
    if is_nonempty_str(args.journal_attempt) then
        cur_patch.attempt_summary = args.journal_attempt
        has_cur_patch = true
    end
    if is_nonempty_str(args.status) then
        cur_patch.status = args.status
        has_cur_patch = true
    end
    if args.journal_include ~= nil then
        cur_patch.include = args.journal_include
        has_cur_patch = true
    end
    if args.journal_include_reason ~= nil then
        cur_patch.include_reason = args.journal_include_reason
        has_cur_patch = true
    end
    if args.journal_expires_in_turns ~= nil then
        cur_patch.expires_in_turns = args.journal_expires_in_turns
        has_cur_patch = true
    end

    local journal_dirty = false
    if has_cur_patch then
        if not turn_state.task_entry then
            errors[#errors + 1] = "No active task entry to update"
        else
            local ok_p, err_p = apply_journal_fields(turn_state.task_entry, cur_patch)
            if not ok_p then
                errors[#errors + 1] = err_p
            else
                if cur_patch.request_summary then changes.journal_request = true end
                if cur_patch.attempt_summary then
                    turn_state.model_summarized_attempt = true
                    changes.journal_attempt = true
                end
                if cur_patch.status then changes.status = cur_patch.status end
                if cur_patch.include ~= nil then changes.journal_include = cur_patch.include end
                if cur_patch.include_reason ~= nil then changes.journal_include_reason = true end
                if cur_patch.expires_in_turns ~= nil then changes.journal_expires_in_turns = cur_patch.expires_in_turns end
                journal_dirty = true
            end
        end
    end

    -- Explicit journal management (list / edit / remove)
    local journal_report = nil
    if type(args.journal) == "table" then
        local jop = args.journal
        local action = tostring(jop.action or "list"):lower()
        if action == "list" then
            local list = {}
            for i, e in ipairs(journal) do
                local last_att = (type(e.attempts) == "table" and #e.attempts > 0)
                    and e.attempts[#e.attempts].summary or ""
                list[#list + 1] = {
                    index = i,
                    id = e.id,
                    started_utc = e.started_utc,
                    status = e.status,
                    request_summary = e.request_summary,
                    last_attempt = last_att,
                    include = e.include,
                    include_reason = e.include_reason,
                    expires_in_turns = e.expires_in_turns,
                }
            end
            journal_report = { action = "list", count = #list, entries = list }
        elseif action == "edit" then
            local idx, target = find_journal_entry(journal, jop)
            if not target and jop.id == nil and jop.index == nil then
                target = turn_state.task_entry
            end
            if not target then
                errors[#errors + 1] = "Target journal entry not found"
            else
                local ok_e, err_e = apply_journal_fields(target, jop)
                if not ok_e then
                    errors[#errors + 1] = err_e
                else
                    changes.journal_edited = target.id
                    journal_dirty = true
                    journal_report = {
                        action = "edit",
                        index = idx,
                        id = target.id,
                        include = target.include,
                        include_reason = target.include_reason,
                        expires_in_turns = target.expires_in_turns,
                    }
                end
            end
        elseif action == "remove" then
            local idx, target = find_journal_entry(journal, jop)
            if not target then
                errors[#errors + 1] = "Target journal entry not found for removal"
            else
                local removed_id = target.id
                table.remove(journal, idx)
                if turn_state.task_entry == target then
                    turn_state.task_entry = nil
                    ctx.session_state.task_entry = nil
                end
                changes.journal_removed = removed_id
                journal_dirty = true
                journal_report = { action = "remove", removed_id = removed_id, remaining = #journal }
            end
        else
            errors[#errors + 1] = "Unknown journal action: " .. action
        end
    end

    if journal_dirty then
        save_journal(ctx.journal_path, journal, ctx.session_state)
    end

    if args.max_steps ~= nil then
        local req = math.floor(tonumber(args.max_steps) or turn_state.max_steps)
        local clamped = math.max(turn_state.step, math.min(64, req))
        turn_state.max_steps = clamped
        changes.max_steps = clamped
        local msg = string.format("[agent_control] max_steps updated to %d", clamped)
        if ctx.ui and ctx.ui.on_log then ctx.ui.on_log("info", msg) else io.stderr:write(msg .. "\n") end
    end

    local prune_report = nil
    if type(args.prune) == "table" then
        local p = args.prune
        local mode = tostring(p.mode or "inspect")
        -- Protect system prompt (1) and the active assistant+tool turn starting at turn_state.active_msg_idx
        local protect_idx = turn_state.active_msg_idx or (#messages + 1)
        if mode == "inspect" then
            local groups = build_turn_groups(messages)
            local summary = {}
            for idx, g in ipairs(groups) do
                local tok = 0
                for mi = g.start_idx, g.end_idx do
                    tok = tok + estimate_message_tokens(messages[mi])
                end
                summary[#summary + 1] = {
                    turn = idx,
                    role = g.role,
                    messages = g.end_idx - g.start_idx + 1,
                    tokens_est = tok,
                    protected = (g.end_idx >= protect_idx),
                }
            end
            prune_report = { mode = "inspect", turns = summary }
        elseif mode == "tool_outputs" then
            local cnt, freed = prune_tool_outputs_in_range(messages, protect_idx - 1, tonumber(p.min_tool_bytes) or 256)
            prune_report = { mode = mode, pruned_tools = cnt, freed_bytes = freed }
        elseif mode == "older_turns" then
            local cnt = math.max(1, math.floor(tonumber(p.count) or 1))
            local dropped = drop_oldest_turn_groups(messages, cnt, protect_idx)
            prune_report = { mode = mode, dropped_turns = dropped }
        elseif mode == "keep_last_turns" then
            local keep = math.max(1, math.floor(tonumber(p.keep_last_turns or p.count) or 2))
            local groups = build_turn_groups(messages)
            local to_drop = math.max(0, #groups - keep)
            local dropped = drop_oldest_turn_groups(messages, to_drop, protect_idx)
            prune_report = { mode = mode, keep_last_turns = keep, dropped_turns = dropped }
        else
            prune_report = { error = "Unknown prune mode: " .. mode }
        end
    end

    local est = estimate_context_tokens(messages, schemas)
    return json.encode({
        ok = (#errors == 0),
        errors = (#errors > 0) and errors or nil,
        step = turn_state.step,
        max_steps = turn_state.max_steps,
        context_tokens_est = est,
        context_window_tokens = cfg.context_window_tokens or 128000,
        message_count = #messages,
        journal_entries = #journal,
        changes = changes,
        journal = journal_report,
        prune = prune_report,
    })
end

---------------------------------------------------------------------------
-- Protected Agent Docs (soul.md / instructions.md) — User-Requested Only
---------------------------------------------------------------------------
local function normalize_doc_path(path, ss_root)
    local p = tostring(path or "")
    if p == "" then return "" end
    if p:match("^~[/\\]") then
        p = sys.join(sys.home_dir(), p:sub(3))
    elseif p == "~" then
        p = sys.home_dir()
    end
    local abs = sys.abspath(p)
    if sys.is_windows then
        abs = abs:gsub("/", "\\"):lower()
    else
        abs = abs:gsub("\\", "/")
    end
    return abs
end

local function detect_protected_doc(path, ss_root)
    local norm = normalize_doc_path(path, ss_root)
    if norm == "" then return nil end
    if norm == normalize_doc_path(sys.join(ss_root, "soul.md"), ss_root) then
        return "soul.md"
    end
    if norm == normalize_doc_path(sys.join(ss_root, "instructions.md"), ss_root) then
        return "instructions.md"
    end
    return nil
end

local function has_modify_verb(low)
    local verbs = {
        "update", "change", "edit", "modify", "add", "append", "remove",
        "delete", "write", "set", "save", "put", "rewrite", "replace",
        "customize", "adjust", "tweak", "clear", "reset", "remember",
    }
    for _, v in ipairs(verbs) do
        if low:find("%f[%w]" .. v .. "%f[%W]") then
            return true
        end
    end
    return false
end

local function prompt_targets_doc(low, doc_name)
    if doc_name == "soul.md" then
        return low:find("soul%.md") ~= nil
            or low:find("%f[%w]soul%f[%W]") ~= nil
            or low:find("%f[%w]persona%f[%W]") ~= nil
            or low:find("%f[%w]personality%f[%W]") ~= nil
            or low:find("%f[%w]character%f[%W]") ~= nil
            or low:find("%f[%w]identity%f[%W]") ~= nil
    elseif doc_name == "instructions.md" then
        return low:find("instructions%.md") ~= nil
            or low:find("%f[%w]instructions?%f[%W]") ~= nil
            or low:find("%f[%w]directives?%f[%W]") ~= nil
            or low:find("%f[%w]rules?%f[%W]") ~= nil
            or low:find("%f[%w]guidelines?%f[%W]") ~= nil
            or low:find("system prompt", 1, true) ~= nil
    end
    return false
end

local function is_doc_update_authorized(ctx, doc_name)
    if not ctx or not ctx.user_prompt then return false end
    local low = tostring(ctx.user_prompt):lower()
    if has_modify_verb(low) and prompt_targets_doc(low, doc_name) then
        return true
    end
    -- Allow explicit confirmation in interactive multi-turn sessions when prior assistant message asked about that doc
    local trimmed = low:match("^%s*(.-)%s*$"):gsub("[%.%!%,]+$", "")
    local is_affirmative = (trimmed == "yes" or trimmed == "y" or trimmed == "yeah"
        or trimmed == "yep" or trimmed == "sure" or trimmed == "ok" or trimmed == "okay"
        or trimmed == "go ahead" or trimmed == "please do" or trimmed == "do it")
    if is_affirmative and type(ctx.messages) == "table" then
        for i = #ctx.messages - 1, 2, -1 do
            local m = ctx.messages[i]
            if m.role == "assistant" and type(m.content) == "string" then
                if prompt_targets_doc(m.content:lower(), doc_name) then
                    return true
                end
                break
            elseif m.role == "user" then
                break
            end
        end
    end
    return false
end

local function replace_literal_text(existing, target, repl, replace_all, doc_name)
    local matches = 0
    local pos = 1
    while true do
        local s, e = existing:find(target, pos, true)
        if not s then break end
        matches = matches + 1
        pos = e + 1
    end
    if matches == 0 then
        return nil, "target text not found in " .. doc_name
    end
    if matches > 1 and replace_all ~= true then
        return nil, string.format("target matched %d times in %s; set replace_all=true or add context", matches, doc_name)
    end
    if replace_all == true then
        local out = {}
        local p = 1
        while true do
            local s, e = existing:find(target, p, true)
            if not s then out[#out + 1] = existing:sub(p); break end
            out[#out + 1] = existing:sub(p, s - 1)
            out[#out + 1] = repl
            p = e + 1
        end
        return table.concat(out), nil
    end
    local s, e = existing:find(target, 1, true)
    return existing:sub(1, s - 1) .. repl .. existing:sub(e + 1), nil
end

local function remove_from_doc(existing, needle, replace_all, doc_name)
    -- If needle is single-line, try clean whole-line removal (exact or "- <needle>" bullet) first
    if not needle:find("\n", 1, true) then
        local trimmed_needle = needle:gsub("^%s*(.-)%s*$", "%1")
        local lines = {}
        local matched_idx = {}
        local pos = 1
        local len = #existing
        while pos <= len do
            local nl = existing:find("\n", pos, true)
            local raw_line = nl and existing:sub(pos, nl - 1) or existing:sub(pos)
            raw_line = raw_line:gsub("\r$", "")
            lines[#lines + 1] = raw_line
            local t = raw_line:gsub("^%s*(.-)%s*$", "%1")
            local bullet_body = t:match("^[-*]%s+(.+)$")
            if t == trimmed_needle or (bullet_body and bullet_body == trimmed_needle) then
                matched_idx[#matched_idx + 1] = #lines
            end
            if not nl then break end
            pos = nl + 1
        end
        if #matched_idx > 0 then
            if #matched_idx > 1 and replace_all ~= true then
                return nil, string.format("target matched %d lines in %s; set replace_all=true or add context", #matched_idx, doc_name)
            end
            local drop = {}
            if replace_all == true then
                for _, idx in ipairs(matched_idx) do drop[idx] = true end
            else
                drop[matched_idx[1]] = true
            end
            local kept = {}
            for idx, line in ipairs(lines) do
                if not drop[idx] then
                    kept[#kept + 1] = line
                end
            end
            local joined = table.concat(kept, "\n"):gsub("\n\n\n+", "\n\n")
            if joined ~= "" and existing:sub(-1) == "\n" then
                joined = joined .. "\n"
            end
            return joined, nil
        end
    end

    local updated, err = replace_literal_text(existing, needle, "", replace_all, doc_name)
    if not updated then return nil, err end
    updated = updated:gsub("\n\n\n+", "\n\n"):gsub("^\n+", "")
    return updated, nil
end

local function apply_doc_mutation(dst, doc_name, mode, args, allow_remove)
    local updated
    if mode == "replace" then
        if args.content == nil then
            return nil, "content is required for mode='replace'"
        end
        updated = tostring(args.content)
    elseif mode == "append" then
        if args.content == nil or tostring(args.content) == "" then
            return nil, "non-empty content is required for mode='append'"
        end
        local existing = read_file(dst) or ""
        local add = tostring(args.content)
        if existing ~= "" and existing:sub(-1) ~= "\n" and add:sub(1, 1) ~= "\n" then
            updated = existing .. "\n" .. add
        else
            updated = existing .. add
        end
    elseif mode == "edit" then
        local existing = read_file(dst)
        if not existing then
            return nil, doc_name .. " does not exist; use mode='replace' or 'append'"
        end
        local target = tostring(args.target or "")
        if target == "" or args.replacement == nil then
            return nil, "target and replacement are required for mode='edit'"
        end
        local err_r
        updated, err_r = replace_literal_text(existing, target, tostring(args.replacement), args.replace_all, doc_name)
        if not updated then return nil, err_r end
    elseif mode == "remove" and allow_remove then
        local existing = read_file(dst)
        if not existing then
            return nil, doc_name .. " does not exist; nothing to remove"
        end
        local needle = tostring((args.target ~= nil and args.target ~= "") and args.target or (args.content or ""))
        if needle == "" then
            return nil, "target (or content) is required for mode='remove'"
        end
        local err_d
        updated, err_d = remove_from_doc(existing, needle, args.replace_all, doc_name)
        if not updated then return nil, err_d end
    else
        local allowed = allow_remove and "append, remove, edit, or replace" or "replace, append, or edit"
        return nil, "Invalid mode '" .. mode .. "'; expected " .. allowed
    end

    local ok_w, err_w = write_file(dst, updated)
    if not ok_w then
        return nil, "Failed writing " .. doc_name .. ": " .. tostring(err_w)
    end
    return updated, nil
end

local function handle_update_memory(args, ctx)
    local dst = sys.join(ctx.ss_root, "MEMORY.md")
    local mode = tostring(args.mode or ""):lower()
    if mode == "" then
        mode = (args.target ~= nil) and "edit" or "append"
    end

    local updated, err = apply_doc_mutation(dst, "MEMORY.md", mode, args, true)
    if not updated then
        return json.encode({ ok = false, error = err })
    end

    local msg = string.format("[memory] Updated MEMORY.md (%s, %d bytes)", mode, #updated)
    if ctx.ui and ctx.ui.on_log then ctx.ui.on_log("info", msg) else io.stderr:write(msg .. "\n") end
    return json.encode({
        ok = true,
        file = "MEMORY.md",
        mode = mode,
        path = dst,
        bytes = #updated,
        note = "MEMORY.md updated; changes take effect in the system prompt on the next step."
    })
end

local function handle_update_agent_doc(args, ctx)
    local raw_file = tostring(args.file or ""):lower():gsub("^%s*(.-)%s*$", "%1")
    if raw_file == "memory.md" or raw_file == "memory" then
        return handle_update_memory(args, ctx)
    end

    local doc_name
    if raw_file == "soul.md" or raw_file == "soul" then
        doc_name = "soul.md"
    elseif raw_file == "instructions.md" or raw_file == "instructions" then
        doc_name = "instructions.md"
    else
        return json.encode({ ok = false, error = "file must be 'soul.md' or 'instructions.md'" })
    end

    if not is_doc_update_authorized(ctx, doc_name) then
        return json.encode({
            ok = false,
            blocked = true,
            error = string.format("Blocked: %s may only be updated when explicitly requested by the user.", doc_name)
        })
    end

    local dst = sys.join(ctx.ss_root, doc_name)
    local mode = tostring(args.mode or ""):lower()
    if mode == "" then
        mode = (args.target ~= nil) and "edit" or "replace"
    end

    local updated, err = apply_doc_mutation(dst, doc_name, mode, args, false)
    if not updated then
        return json.encode({ ok = false, error = err })
    end

    local msg = string.format("[agent_doc] Updated %s (%s, %d bytes)", doc_name, mode, #updated)
    if ctx.ui and ctx.ui.on_log then ctx.ui.on_log("info", msg) else io.stderr:write(msg .. "\n") end
    return json.encode({
        ok = true,
        file = doc_name,
        mode = mode,
        path = dst,
        bytes = #updated,
        note = "Updated; changes take effect in the system prompt on the next step."
    })
end

---------------------------------------------------------------------------
-- Tool Executor
---------------------------------------------------------------------------
local function execute_tool(name, args_str, registry, skills, ss_root, max_bytes, control_ctx)
    local ok_args, args = pcall(json.decode, (args_str and args_str ~= "") and args_str or "{}")
    if not ok_args or type(args) ~= "table" then
        return json.encode({ ok = false, error = "Invalid JSON arguments: " .. tostring(args) })
    end

    local spec = registry[name]
    if not spec then
        return json.encode({ ok = false, error = "Unknown tool: " .. tostring(name) })
    end

    local raw_out
    if spec.runtime == "builtin_skill" then
        for _, s in ipairs(skills) do
            if s.name == args.name then
                raw_out = read_file(s.path) or "Skill file unreadable."
                break
            end
        end
        raw_out = raw_out or ("Skill not found: " .. tostring(args.name))

    elseif spec.runtime == "builtin_pkg" then
        local pkg_mod = require("pkg")
        local argv = {}
        for tok in tostring(args.args or ""):gmatch("%S+") do argv[#argv + 1] = tok end
        local buf = {}
        local orig_print = _G.print
        _G.print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
            buf[#buf + 1] = table.concat(parts, "\t")
        end
        local ok, err = xpcall(function() pkg_mod.run(ss_root, argv) end, debug.traceback)
        _G.print = orig_print
        raw_out = table.concat(buf, "\n") .. (ok and "" or ("\nERROR: " .. tostring(err)))

    elseif spec.runtime == "builtin_control" then
        raw_out = handle_agent_control(args, control_ctx)

    elseif spec.runtime == "builtin_doc" then
        raw_out = handle_update_agent_doc(args, control_ctx)

    elseif spec.runtime == "builtin_memory" then
        raw_out = handle_update_memory(args, control_ctx)

    elseif spec.runtime == "luajit" then
        if name == "write_file" or name == "edit_file" then
            local protected = detect_protected_doc(args.path, ss_root)
            if protected and not is_doc_update_authorized(control_ctx, protected) then
                return json.encode({
                    ok = false,
                    blocked = true,
                    error = string.format("Blocked: %s may only be modified when explicitly requested by the user.", protected)
                })
            end
        end
        local script_path = sys.join(spec.pkg_dir, spec.entry)
        local buf = {}
        local orig_print = _G.print
        _G.print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
            buf[#buf + 1] = table.concat(parts, "\t")
        end
        local ok, res = xpcall(function()
            local chunk = assert(loadfile(script_path))
            local mod = chunk()
            if type(mod) == "function" then return mod(args, name)
            elseif type(mod) == "table" and type(mod.run) == "function" then return mod.run(args, name)
            else error("Lua tool must return a function or { run = fn }") end
        end, debug.traceback)
        _G.print = orig_print

        if ok then
            local printed = table.concat(buf, "\n")
            local ret_str = (type(res) == "table") and json.encode(res) or tostring(res or "")
            raw_out = (#printed > 0 and #ret_str > 0) and (printed .. "\n" .. ret_str)
                   or (#ret_str > 0 and ret_str or printed)
        else
            raw_out = "Lua tool error:\n" .. tostring(res)
        end

    else
        local tmp_in = make_temp_file("ss_tool_in", ss_root)
        local tmp_out = make_temp_file("ss_tool_out", ss_root)
        assert(write_file(tmp_in, json.encode(args)))
        local wrapped = sys.is_windows
            and string.format('(%s) < "%s" > "%s" 2>&1', spec.cmd, tmp_in, tmp_out)
            or  string.format('{ %s; } < "%s" > "%s" 2>&1', spec.cmd, tmp_in, tmp_out)
        local rc = sys.exec(wrapped)
        local body = read_file(tmp_out) or ""
        os.remove(tmp_in)
        os.remove(tmp_out)
        raw_out = string.format("[exit_code: %d]\n%s", rc, body)
    end

    if #raw_out > max_bytes then
        local total_len = #raw_out
        raw_out = raw_out:sub(1, max_bytes)
            .. string.format("\n...[truncated %d bytes; total %d bytes]...", total_len - max_bytes, total_len)
    end
    return raw_out
end

---------------------------------------------------------------------------
-- OpenAI-Compatible SSE Streaming Client (via curl, with retries & full SSE)
---------------------------------------------------------------------------
local function parse_http_headers(hdr_text)
    local status = 0
    local retry_after = nil
    if not hdr_text then return status, retry_after end
    for line in hdr_text:gmatch("[^\r\n]+") do
        local code = line:match("^HTTP/[%d%.]+%s+(%d%d%d)")
        if code then
            status = tonumber(code)
            retry_after = nil -- reset across redirects/proxies
        else
            local ra = line:match("^[Rr]etry%-[Aa]fter:%s*(%d+)")
            if ra then retry_after = tonumber(ra) end
        end
    end
    return status, retry_after
end

local function extract_api_error(body_text)
    if not body_text or body_text == "" then return nil end
    local ok, obj = pcall(json.decode, body_text)
    if ok and type(obj) == "table" and type(obj.error) == "table" then
        local e = obj.error
        local parts = {}
        if e.type then parts[#parts + 1] = tostring(e.type) end
        if e.code then parts[#parts + 1] = tostring(e.code) end
        local prefix = (#parts > 0) and ("[" .. table.concat(parts, "/") .. "] ") or ""
        return prefix .. tostring(e.message or body_text)
    end
    return nil
end

local function is_retryable_curl(code)
    -- 6: DNS, 7: connect, 28: timeout, 35: TLS, 52: empty reply, 56: recv failure
    return code == 6 or code == 7 or code == 28 or code == 35 or code == 52 or code == 56
end

local function is_retryable_http(status)
    return status == 408 or status == 429 or (status >= 500 and status < 600)
end

local function stream_completion_once(cfg, messages, tools, ss_root, net_state, ui)
    local payload = {
        model = cfg.model,
        messages = messages,
        stream = true,
    }
    if not net_state.disable_stream_options then
        payload.stream_options = { include_usage = true }
    end
    if #tools > 0 then
        payload.tools = tools
    end

    local tmp_body = make_temp_file("ss_req", ss_root)
    local tmp_hdr  = make_temp_file("ss_hdr", ss_root)
    local tmp_err  = make_temp_file("ss_err", ss_root)
    assert(write_file(tmp_body, json.encode(payload)))

    local url = cfg.base_url:gsub("/+$", "") .. "/chat/completions"
    local auth_hdr = (cfg.api_key and cfg.api_key ~= "")
        and ('-H "Authorization: Bearer ' .. cfg.api_key:gsub('"', '\\"') .. '" ')
        or ""

    local timeout = math.max(10, math.floor(tonumber(cfg.http_timeout_sec) or 120))
    local curl_cmd_base = string.format(
        'curl --silent --show-error --no-buffer --connect-timeout 15 --max-time %d -D "%s" -X POST "%s" -H "Content-Type: application/json" %s--data-binary "@%s"',
        timeout, tmp_hdr, url, auth_hdr, tmp_body
    )

    local content_parts = {}
    local reasoning_parts = {}
    local tool_calls = {}
    local non_sse_lines = {}
    local event_data_lines = {}
    local finish_reason = nil
    local usage = nil
    local sse_error = nil
    local saw_sse = false
    local done_received = false
    local curl_exit = nil
    local in_reasoning = false

    local function dispatch_sse_event()
        if #event_data_lines == 0 then return end
        local data = table.concat(event_data_lines, "\n")
        event_data_lines = {}
        if data == "[DONE]" then
            done_received = true
            return
        end
        local ok, chunk = pcall(json.decode, data)
        if not ok or type(chunk) ~= "table" then
            non_sse_lines[#non_sse_lines + 1] = data
            return
        end
        if chunk.error then
            sse_error = extract_api_error(data) or json.encode(chunk.error)
            return
        end
        if type(chunk.usage) == "table" then
            usage = chunk.usage
        end
        if type(chunk.choices) == "table" and chunk.choices[1] then
            local choice = chunk.choices[1]
            if choice.finish_reason ~= nil then
                finish_reason = tostring(choice.finish_reason)
            end
            local delta = choice.delta or choice.message or {}
            local r_tok = delta.reasoning_content or delta.reasoning
            if type(r_tok) == "string" and r_tok ~= "" then
                if not in_reasoning then
                    in_reasoning = true
                    if ui and ui.on_reasoning_start then ui.on_reasoning_start() else io.stderr:write("[thinking] ") end
                end
                if ui and ui.on_reasoning then ui.on_reasoning(r_tok) else io.stderr:write(r_tok); io.stderr:flush() end
                reasoning_parts[#reasoning_parts + 1] = r_tok
            end
            if type(delta.content) == "string" and delta.content ~= "" then
                if in_reasoning then
                    in_reasoning = false
                    if ui and ui.on_reasoning_end then ui.on_reasoning_end() else io.stderr:write("\n"); io.stderr:flush() end
                end
                if ui and ui.on_token then ui.on_token(delta.content) else io.write(delta.content); io.flush() end
                content_parts[#content_parts + 1] = delta.content
            end
            if type(delta.tool_calls) == "table" then
                if in_reasoning then
                    in_reasoning = false
                    if ui and ui.on_reasoning_end then ui.on_reasoning_end() else io.stderr:write("\n"); io.stderr:flush() end
                end
                for _, tc in ipairs(delta.tool_calls) do
                    local idx = (tc.index ~= nil) and (tc.index + 1) or (#tool_calls + 1)
                    if not tool_calls[idx] then
                        tool_calls[idx] = {
                            id = tc.id or ("call_" .. idx),
                            type = "function",
                            ["function"] = { name = "", arguments = "" }
                        }
                    end
                    if tc.id and tc.id ~= "" then tool_calls[idx].id = tc.id end
                    if tc["function"] then
                        if tc["function"].name then
                            tool_calls[idx]["function"].name = tool_calls[idx]["function"].name .. tc["function"].name
                        end
                        if tc["function"].arguments then
                            tool_calls[idx]["function"].arguments = tool_calls[idx]["function"].arguments .. tc["function"].arguments
                        end
                    end
                end
            end
        end
    end

    local function process_sse_line(line)
        line = line:gsub("\r$", "")
        local exit_tok = line:match("^__SS_CURL_EXIT__:(%d+)$")
        if exit_tok then
            curl_exit = tonumber(exit_tok)
        elseif line:sub(1, 1) == ":" then
            -- SSE comment / keepalive
        elseif line == "" then
            if #event_data_lines > 0 then
                dispatch_sse_event()
            end
        elseif line:sub(1, 5) == "data:" then
            saw_sse = true
            local payload_line = line:sub(6)
            if payload_line:sub(1, 1) == " " then
                payload_line = payload_line:sub(2)
            end
            event_data_lines[#event_data_lines + 1] = payload_line
        elseif line:match("^[%a_%-]+:") then
            -- SSE fields like event:, id:, retry:
        else
            non_sse_lines[#non_sse_lines + 1] = line
        end
    end

    local in_co = (coroutine.running() ~= nil)
    local tmp_out = nil
    local proc_h = nil
    if in_co and not cfg._force_blocking_curl then
        tmp_out = make_temp_file("ss_out", ss_root)
        proc_h = net.proc_spawn(curl_cmd_base, tmp_out, tmp_err)
    end

    if proc_h then
        local read_pos = 0
        local line_buf = ""
        local function drain_new_bytes()
            local f = io.open(tmp_out, "rb")
            if not f then return false end
            f:seek("set", read_pos)
            local chunk = f:read("*a")
            f:close()
            if chunk and #chunk > 0 then
                read_pos = read_pos + #chunk
                line_buf = line_buf .. chunk
                while true do
                    local nl = line_buf:find("\n", 1, true)
                    if not nl then break end
                    local line = line_buf:sub(1, nl - 1)
                    line_buf = line_buf:sub(nl + 1)
                    process_sse_line(line)
                end
                return true
            end
            return false
        end

        while true do
            local got = drain_new_bytes()
            local running, code = net.proc_poll(proc_h)
            if not running then
                drain_new_bytes()
                if line_buf ~= "" then
                    process_sse_line(line_buf)
                    line_buf = ""
                end
                curl_exit = code or 0
                break
            end
            if not got then
                coroutine.yield()
            end
        end
        net.proc_close(proc_h)
        os.remove(tmp_out)
    else
        if tmp_out then os.remove(tmp_out) end
        local curl_cmd = string.format('%s 2>"%s"', curl_cmd_base, tmp_err)
        local popen_cmd = sys.is_windows
            and string.format('cmd /v:on /c "%s & echo. & echo __SS_CURL_EXIT__:!ERRORLEVEL!"', curl_cmd)
            or  string.format('sh -c \'%s ; printf "\\n__SS_CURL_EXIT__:%%d\\n" $?\'', curl_cmd:gsub("'", "'\\''"))
        local proc = assert(io.popen(popen_cmd, "r"))
        for line in proc:lines() do
            process_sse_line(line)
        end
        proc:close()
    end

    if #event_data_lines > 0 then
        dispatch_sse_event()
    end
    if in_reasoning then
        if ui and ui.on_reasoning_end then ui.on_reasoning_end() else io.stderr:write("\n"); io.stderr:flush() end
    end

    local hdr_text = read_file(tmp_hdr)
    local err_text = (read_file(tmp_err) or ""):match("^%s*(.-)%s*$")
    os.remove(tmp_body)
    os.remove(tmp_hdr)
    os.remove(tmp_err)

    local http_status, retry_after = parse_http_headers(hdr_text)
    local raw_body = table.concat(non_sse_lines, "\n")

    if curl_exit and curl_exit ~= 0 then
        return {
            ok = false,
            curl_exit = curl_exit,
            http_status = http_status,
            retry_after = retry_after,
            retryable = is_retryable_curl(curl_exit),
            error_msg = string.format("Connection error (curl exit %d): %s", curl_exit, (err_text ~= "" and err_text or "request failed")),
        }
    end

    if http_status >= 400 then
        local api_msg = extract_api_error(raw_body) or (raw_body ~= "" and raw_body or err_text)
        return {
            ok = false,
            http_status = http_status,
            retry_after = retry_after,
            retryable = is_retryable_http(http_status),
            raw_body = raw_body,
            error_msg = string.format("HTTP %d error: %s", http_status, tostring(api_msg)),
        }
    end

    if sse_error then
        return {
            ok = false,
            http_status = http_status,
            retryable = false,
            error_msg = "Stream API error: " .. tostring(sse_error),
        }
    end

    -- Handle non-streaming JSON response if server ignored stream=true
    if not saw_sse and raw_body ~= "" then
        local ok_j, obj = pcall(json.decode, raw_body)
        if ok_j and type(obj) == "table" then
            if obj.error then
                return {
                    ok = false,
                    http_status = http_status,
                    retryable = false,
                    error_msg = "API error: " .. (extract_api_error(raw_body) or raw_body),
                }
            end
            if type(obj.usage) == "table" then usage = obj.usage end
            if type(obj.choices) == "table" and obj.choices[1] then
                local ch = obj.choices[1]
                finish_reason = ch.finish_reason
                local msg = ch.message or {}
                if type(msg.content) == "string" and msg.content ~= "" then
                    if ui and ui.on_token then
                        ui.on_token(msg.content)
                    else
                        io.write(msg.content .. "\n")
                        io.flush()
                    end
                    content_parts[1] = msg.content
                end
                if type(msg.tool_calls) == "table" then
                    tool_calls = msg.tool_calls
                end
            end
        else
            return {
                ok = false,
                http_status = http_status,
                retryable = false,
                error_msg = "Unexpected non-SSE response: " .. raw_body:sub(1, 500),
            }
        end
    end

    if #content_parts > 0 then
        if ui and ui.on_token_end then
            ui.on_token_end()
        else
            io.write("\n")
            io.flush()
        end
    end

    -- Normalize sparse tool_calls array
    local normalized_tc = {}
    local max_idx = 0
    for k, _ in pairs(tool_calls) do
        if type(k) == "number" and k > max_idx then max_idx = k end
    end
    for i = 1, max_idx do
        if tool_calls[i] then
            normalized_tc[#normalized_tc + 1] = tool_calls[i]
        end
    end

    if not saw_sse and #content_parts == 0 and #normalized_tc == 0 and not done_received then
        return {
            ok = false,
            http_status = http_status,
            retryable = true,
            error_msg = "Empty response from server (HTTP " .. tostring(http_status) .. ")",
        }
    end

    return {
        ok = true,
        message = {
            role = "assistant",
            content = (#content_parts > 0) and table.concat(content_parts) or nil,
            tool_calls = (#normalized_tc > 0) and normalized_tc or nil,
        },
        usage = usage,
        finish_reason = finish_reason or (done_received and "stop" or "unknown"),
        reasoning = (#reasoning_parts > 0) and table.concat(reasoning_parts) or nil,
    }
end

local function stream_completion(cfg, messages, tools, ss_root, net_state, ui)
    local max_retries = math.max(0, math.floor(tonumber(cfg.max_retries) or 3))
    for attempt = 0, max_retries do
        local res = stream_completion_once(cfg, messages, tools, ss_root, net_state, ui)
        if res.ok then
            return res
        end

        -- Graceful fallback if endpoint rejects stream_options
        if res.http_status == 400 and not net_state.disable_stream_options
           and res.raw_body and res.raw_body:lower():find("stream_options", 1, true) then
            net_state.disable_stream_options = true
            local msg = "[ss chat] Endpoint rejected stream_options; retrying without it."
            if ui and ui.on_log then ui.on_log("info", msg) else io.stderr:write(msg .. "\n") end
        elseif res.retryable and attempt < max_retries then
            local delay = res.retry_after and math.min(30, math.max(1, res.retry_after)) or math.pow(2, attempt)
            local msg = string.format("[ss chat] %s — retrying in %ds (%d/%d)...",
                res.error_msg, delay, attempt + 1, max_retries)
            if ui and ui.on_log then ui.on_log("error", msg) else io.stderr:write(msg .. "\n") end
            if coroutine.running() ~= nil and not net._sync_sleep then
                local until_t = os.time() + delay
                while os.time() < until_t do
                    coroutine.yield()
                end
            else
                sys.sleep(delay)
            end
        else
            error(res.error_msg)
        end
    end
end

---------------------------------------------------------------------------
-- Token Usage Indicator
---------------------------------------------------------------------------
local function report_token_usage(cfg, res, est_prompt_tokens, est_ctx_tokens, session_usage, step, max_steps, ui)
    if cfg.show_token_usage == false then return end

    local u = res.usage
    local win = cfg.context_window_tokens or 128000
    local pct = math.floor((est_ctx_tokens / win) * 1000 + 0.5) / 10
    local finish = tostring(res.finish_reason or "unknown")
    local summary_line
    local header_badge

    if type(u) == "table" then
        local pt = tonumber(u.prompt_tokens) or 0
        local ct = tonumber(u.completion_tokens) or 0
        local tt = tonumber(u.total_tokens) or (pt + ct)
        local cached = type(u.prompt_tokens_details) == "table" and tonumber(u.prompt_tokens_details.cached_tokens) or nil
        local reasoning = type(u.completion_tokens_details) == "table" and tonumber(u.completion_tokens_details.reasoning_tokens) or nil

        session_usage.prompt = session_usage.prompt + pt
        session_usage.completion = session_usage.completion + ct
        session_usage.total = session_usage.total + tt
        session_usage.cached = session_usage.cached + (cached or 0)
        session_usage.reasoning = session_usage.reasoning + (reasoning or 0)
        session_usage.exact = true

        local p_str = cached and string.format("%d (cached=%d)", pt, cached) or tostring(pt)
        local c_str = reasoning and string.format("%d (reasoning=%d)", ct, reasoning) or tostring(ct)
        summary_line = string.format(
            "[tokens] step=%d/%d finish=%s | in=%s out=%s total=%d | session: in=%d out=%d total=%d | ctx: ~%d/%d (%.1f%%)",
            step, max_steps, finish, p_str, c_str, tt,
            session_usage.prompt, session_usage.completion, session_usage.total,
            est_ctx_tokens, win, pct
        )
        header_badge = string.format("tok:%d ctx:%.1f%%", session_usage.total, pct)
    else
        local est_out = 0
        if res.message and type(res.message.content) == "string" then
            est_out = est_out + math.ceil(#res.message.content / 4)
        end
        if res.message and type(res.message.tool_calls) == "table" then
            est_out = est_out + math.ceil(#json.encode(res.message.tool_calls) / 4)
        end
        session_usage.prompt = session_usage.prompt + est_prompt_tokens
        session_usage.completion = session_usage.completion + est_out
        session_usage.total = session_usage.total + est_prompt_tokens + est_out

        summary_line = string.format(
            "[tokens] step=%d/%d finish=%s | est in~=%d out~=%d total~=%d | session~: in=%d out=%d total=%d | ctx: ~%d/%d (%.1f%%)",
            step, max_steps, finish, est_prompt_tokens, est_out, est_prompt_tokens + est_out,
            session_usage.prompt, session_usage.completion, session_usage.total,
            est_ctx_tokens, win, pct
        )
        header_badge = string.format("tok~:%d ctx:%.1f%%", session_usage.total, pct)
    end

    if ui and ui.on_tokens then
        ui.on_tokens(summary_line, header_badge)
    else
        io.stderr:write(summary_line .. "\n")
    end

    if finish == "length" then
        local wmsg = "[ss chat] Warning: model output hit max_tokens limit (finish_reason=length)."
        if ui and ui.on_log then ui.on_log("error", wmsg) else io.stderr:write(wmsg .. "\n") end
    end
end

---------------------------------------------------------------------------
-- System Prompt Assembly & Agent Loop
---------------------------------------------------------------------------
local function build_system_prompt(ss_root, skills, journal, os_name)
    local parts = {}
    local soul = read_file(sys.join(ss_root, "soul.md"))
    local inst = read_file(sys.join(ss_root, "instructions.md"))
    local mem  = read_file(sys.join(ss_root, "MEMORY.md"))
    if soul and #soul > 0 then parts[#parts + 1] = soul end
    if inst and #inst > 0 then parts[#parts + 1] = inst end
    if mem and mem:match("%S") then
        parts[#parts + 1] = mem:match("^%s*#%s*[Mm]emory") and mem or ("# Memory (~/.ss/MEMORY.md)\n" .. mem)
    end

    parts[#parts + 1] = table.concat({
        "# Environment & Agent Shell Controls",
        string.format("- OS: %s (%s) | CWD: %s | SS Root: %s", os_name, ffi.arch, sys.getcwd(), ss_root),
        "- You have `agent_control` to interact with the agent shell each turn:",
        "  1. Maintain `~/.ss/journal.json`: provide 1-3 sentence `journal_request` (what was asked) and `journal_attempt` (your attempt/progress this turn). You may set `journal_expires_in_turns` (optional turn TTL), edit or remove any entry via `journal = { action = \"list\" | \"edit\" | \"remove\", ... }`, and set `include = true` on entries you want kept in the prompt (if `include = true` is NOT set to expire in 3 turns, you MUST provide `include_reason` explaining why).",
        "  2. Update `max_steps` if the task needs more or fewer steps than the current budget.",
        "  3. Prune context (`prune = { mode = \"inspect\" | \"tool_outputs\" | \"older_turns\" | \"keep_last_turns\", ... }`) when old tool outputs or turns clutter the window.",
        "- You have `update_memory` to maintain `~/.ss/MEMORY.md` at your own request: call it whenever you want to remember durable facts, preferences, or project conventions (`append`, `edit`, `replace`), and request removal (`mode = \"remove\"`) when an entry is obsolete or no longer needed.",
        "- You also have `update_agent_doc` to update `~/.ss/soul.md` or `~/.ss/instructions.md` (`replace`, `append`, `edit`), STRICTLY and ONLY when the user explicitly asks you to modify them. Never modify `soul.md` or `instructions.md` unrequested.",
    }, "\n")

    if #skills > 0 then
        local lines = { "# Available Skills", "Call `read_skill` with the skill name to load full instructions when relevant:" }
        for _, s in ipairs(skills) do
            lines[#lines + 1] = string.format("- **%s**: %s", s.name, s.description)
        end
        parts[#parts + 1] = table.concat(lines, "\n")
    end

    if #journal > 0 then
        local lines = { "# Recent & Included Journal (~/.ss/journal.json)" }
        local recent_start = math.max(1, #journal - 2)
        local included_count = 0
        for i, entry in ipairs(journal) do
            local in_recent = (i >= recent_start)
            local valid_forced = (entry.include == true) and validate_entry_inclusion(entry)
            local should_show = valid_forced or (in_recent and entry.include ~= false)
            if should_show then
                included_count = included_count + 1
                local req = entry.request_summary or clamp_sentences(entry.request_raw or "", 2, 160)
                local last_att = (type(entry.attempts) == "table" and #entry.attempts > 0)
                    and entry.attempts[#entry.attempts].summary or ""
                local tags = {
                    "#" .. i,
                    "id=" .. tostring(entry.id or "?"),
                    tostring(entry.started_utc or "?"),
                    tostring(entry.status or "?"),
                }
                if entry.include == true then
                    tags[#tags + 1] = "included"
                end
                if type(entry.expires_in_turns) == "number" then
                    tags[#tags + 1] = string.format("expires_in=%d_turns", entry.expires_in_turns)
                end
                if is_nonempty_str(entry.include_reason) then
                    tags[#tags + 1] = "reason: " .. entry.include_reason
                end
                lines[#lines + 1] = string.format("- [%s] %s%s",
                    table.concat(tags, " | "),
                    req,
                    (last_att ~= "" and (" -> " .. last_att) or ""))
            end
        end
        if included_count > 0 then
            parts[#parts + 1] = table.concat(lines, "\n")
        end
    end

    return table.concat(parts, "\n\n---\n\n")
end

local function run_agent_turn(cfg, messages, ss_root, os_name, session_state)
    local ui = session_state.ui or make_cli_ui()
    sync_journal_from_disk(session_state)
    local journal = session_state.journal
    local journal_path = session_state.journal_path
    local user_prompt = messages[#messages].content or ""

    -- Tick turn-based expirations on existing journal entries at the start of each new turn
    local expired_count = tick_journal_expirations(journal)
    if expired_count > 0 then
        ui.on_log("info", string.format("[journal] %d expired entry(ies) removed.", expired_count))
        if session_state.task_entry then
            local still_exists = false
            for _, e in ipairs(journal) do
                if e == session_state.task_entry then still_exists = true; break end
            end
            if not still_exists then session_state.task_entry = nil end
        end
    end

    if not session_state.task_entry then
        session_state.task_entry = {
            id = string.format("%s-%d", utc_iso(), #journal + 1),
            started_utc = utc_iso(),
            cwd = sys.getcwd(),
            request_raw = tostring(user_prompt):sub(1, 500),
            request_summary = clamp_sentences(user_prompt, 3, 360),
            status = "in_progress",
            attempts = {},
        }
        journal[#journal + 1] = session_state.task_entry
    end

    local attempt_entry = {
        turn = #session_state.task_entry.attempts + 1,
        timestamp_utc = utc_iso(),
        summary = "",
        tools_used = {},
        steps = 0,
    }
    session_state.task_entry.attempts[#session_state.task_entry.attempts + 1] = attempt_entry
    save_journal(journal_path, journal, session_state)

    local turn_state = {
        step = 1,
        max_steps = cfg.max_steps or 16,
        task_entry = session_state.task_entry,
        attempt_entry = attempt_entry,
        model_summarized_attempt = false,
        active_msg_idx = #messages,
    }

    local tools_seen = {}
    local final_text = ""

    local ok_turn, turn_err = xpcall(function()
        while turn_state.step <= turn_state.max_steps do
            attempt_entry.steps = turn_state.step

            -- Re-scan skills, installed package tools, and journal each step
            sync_journal_from_disk(session_state)
            journal = session_state.journal
            local skills = load_skills(ss_root)
            local registry, raw_schemas = discover_package_tools(ss_root, os_name)
            local disabled = session_state.disabled_tools or {}
            local schemas = {}
            for _, s in ipairs(raw_schemas) do
                local tname = s["function"] and s["function"].name
                if not (tname and disabled[tname]) then
                    schemas[#schemas + 1] = s
                end
            end
            messages[1].content = build_system_prompt(ss_root, skills, journal, os_name)

            -- Programmatic context pruning before sending request
            local _, est_prompt_tokens = prune_context_auto(messages, schemas, cfg, #messages + 1, ui)

            local res = stream_completion(cfg, messages, schemas, ss_root, session_state.net_state, ui)
            local assistant_msg = res.message
            messages[#messages + 1] = assistant_msg
            local turn_msg_idx = #messages

            if type(assistant_msg.content) == "string" and assistant_msg.content ~= "" then
                final_text = assistant_msg.content
            end

            local est_ctx_after = estimate_context_tokens(messages, schemas)
            report_token_usage(cfg, res, est_prompt_tokens, est_ctx_after, session_state.usage, turn_state.step, turn_state.max_steps, ui)

            if not assistant_msg.tool_calls or #assistant_msg.tool_calls == 0 then
                if turn_state.task_entry and turn_state.task_entry.status == "in_progress" then
                    turn_state.task_entry.status = "completed"
                end
                return
            end

            turn_state.active_msg_idx = turn_msg_idx
            local control_ctx = {
                cfg = cfg,
                messages = messages,
                schemas = schemas,
                turn_state = turn_state,
                session_state = session_state,
                journal = journal,
                journal_path = journal_path,
                ss_root = ss_root,
                user_prompt = user_prompt,
                ui = ui,
            }

            local max_bytes = cfg.max_tool_output_bytes or 16384
            for _, tc in ipairs(assistant_msg.tool_calls) do
                local fn_name = tc["function"].name
                local fn_args = tc["function"].arguments
                if not tools_seen[fn_name] then
                    tools_seen[fn_name] = true
                    attempt_entry.tools_used[#attempt_entry.tools_used + 1] = fn_name
                end
                ui.on_log("tool", string.format("[tool] %s(%s)", fn_name, fn_args))
                local result
                if session_state.disabled_tools and session_state.disabled_tools[fn_name] then
                    result = json.encode({
                        ok = false,
                        blocked = true,
                        error = string.format("Tool '%s' is disabled by user policy.", tostring(fn_name)),
                    })
                    ui.on_log("error", string.format("[tool] Blocked disabled tool '%s'", tostring(fn_name)))
                else
                    result = execute_tool(fn_name, fn_args, registry, skills, ss_root, max_bytes, control_ctx)
                end
                messages[#messages + 1] = {
                    role = "tool",
                    tool_call_id = tc.id,
                    name = fn_name,
                    content = result,
                }
            end

            turn_state.step = turn_state.step + 1
        end

        ui.on_log("error", "[ss chat] Reached max_steps (" .. turn_state.max_steps .. ")")
        if turn_state.task_entry and turn_state.task_entry.status == "in_progress" then
            turn_state.task_entry.status = "max_steps_reached"
        end
    end, debug.traceback)

    if not ok_turn and turn_state.task_entry then
        turn_state.task_entry.status = "failed"
    end

    if not turn_state.model_summarized_attempt then
        local tool_summary = (#attempt_entry.tools_used > 0)
            and ("Used tools: " .. table.concat(attempt_entry.tools_used, ", ") .. ". ")
            or ""
        local body_summary = not ok_turn
            and ("Turn failed: " .. tostring(turn_err):match("^([^\r\n]+)"))
            or clamp_sentences(final_text, 2, 260)
        attempt_entry.summary = clamp_sentences(tool_summary .. body_summary, 3, 360)
        if attempt_entry.summary == "" then
            local status_str = turn_state.task_entry and tostring(turn_state.task_entry.status) or "removed"
            attempt_entry.summary = string.format("Completed %d step(s) with status %s.", attempt_entry.steps, status_str)
        end
    end
    sync_journal_from_disk(session_state)
    save_journal(journal_path, session_state.journal, session_state)

    if not ok_turn then
        error(turn_err)
    end
end

---------------------------------------------------------------------------
-- Interactive Slash / Colon Command Dispatcher (Backend)
---------------------------------------------------------------------------
local function handle_slash_command(line, cfg, messages, ss_root, target_os, session_state, tui_mod)
    local ui = session_state.ui or make_cli_ui()
    local cmd, arg = line:match("^[:/](%S+)%s*(.*)$")
    if not cmd then return true end
    cmd = cmd:lower()
    arg = (arg or ""):match("^%s*(.-)%s*$")

    if cmd == "exit" or cmd == "quit" or cmd == "q" then
        return false
    elseif cmd == "help" then
        local out = { "Commands:" }
        local list = (tui_mod and tui_mod.COMMANDS) or {
            { name = "/help",    args = "",       desc = "Show available commands" },
            { name = "/status",  args = "",       desc = "Show model and context stats" },
            { name = "/model",   args = "[name]", desc = "Show or switch model" },
            { name = "/compact", args = "",       desc = "Prune older turns/tool outputs" },
            { name = "/clear",   args = "",       desc = "Clear conversation history" },
            { name = "/journal", args = "",       desc = "Show recent journal entries" },
            { name = "/memory",  args = "",       desc = "Show MEMORY.md" },
            { name = "/tools",   args = "",       desc = "List active tools" },
            { name = "/skills",  args = "",       desc = "List available skills" },
            { name = ":edit",    args = "",       desc = "Edit multi-line prompt in vim" },
            { name = ":log",     args = "",       desc = "View full session transcript in vim -R" },
            { name = ":view",    args = "<path>", desc = "Open file read-only in vim -R" },
            { name = ":open",    args = "<path>", desc = "Open file in vim" },
            { name = "/exit",    args = "",       desc = "Exit ss chat frontend (daemon stays alive)" },
        }
        for _, item in ipairs(list) do
            local label = item.name .. ((item.args ~= "") and (" " .. item.args) or "")
            out[#out + 1] = string.format("  %-18s %s", label, item.desc)
        end
        ui.on_log("info", table.concat(out, "\n"))
    elseif cmd == "clear" then
        for i = #messages, 2, -1 do messages[i] = nil end
        session_state.task_entry = nil
        ui.on_log("info", "Cleared conversation context.")
    elseif cmd == "model" then
        if arg ~= "" then
            cfg.model = arg
            ui.on_log("info", "Switched model to: " .. arg)
        else
            ui.on_log("info", "Current model: " .. tostring(cfg.model))
        end
    elseif cmd == "status" then
        local _, schemas = discover_package_tools(ss_root, target_os)
        local est = estimate_context_tokens(messages, schemas)
        local win = cfg.context_window_tokens or 128000
        ui.on_log("info", string.format(
            "Model: %s | URL: %s | OS: %s | Messages: %d | Ctx: ~%d/%d (%.1f%%) | Tokens: %d | Journal: %d",
            cfg.model, cfg.base_url, target_os, #messages, est, win, (est / win) * 100,
            session_state.usage.total, #session_state.journal
        ))
    elseif cmd == "compact" then
        local pruned_tools, freed = prune_tool_outputs_in_range(messages, #messages, 256, 1)
        local groups = build_turn_groups(messages)
        local dropped = 0
        if #groups > 2 then
            dropped = drop_oldest_turn_groups(messages, #groups - 2, #messages + 1)
        end
        ui.on_log("info", string.format("Compacted context: %d tool output(s) (-%d bytes), %d turn(s) dropped.",
            pruned_tools, freed, dropped))
    elseif cmd == "journal" then
        sync_journal_from_disk(session_state)
        if #session_state.journal == 0 then
            ui.on_log("info", "(journal.json is empty)")
        else
            local lines = { string.format("Journal (%d entries):", #session_state.journal) }
            for i, e in ipairs(session_state.journal) do
                local exp = e.expires_in_turns and (" exp=" .. e.expires_in_turns) or ""
                local inc = (e.include == true) and (" [included" .. (e.include_reason and (": " .. e.include_reason) or "") .. "]") or ""
                lines[#lines + 1] = string.format("  #%d [%s] (%s%s)%s %s",
                    i, tostring(e.id or "?"), tostring(e.status or "?"), exp, inc, tostring(e.request_summary or ""))
            end
            ui.on_log("info", table.concat(lines, "\n"))
        end
    elseif cmd == "memory" then
        local mem = read_file(sys.join(ss_root, "MEMORY.md"))
        if mem and mem:match("%S") then
            ui.on_log("info", mem)
        else
            ui.on_log("info", "(MEMORY.md is empty)")
        end
    elseif cmd == "tools" then
        local disabled = session_state.disabled_tools or {}
        session_state.disabled_tools = disabled
        local sub, rest = arg:match("^(%S+)%s*(.*)$")
        sub = (sub or "list"):lower()
        rest = (rest or ""):match("^%s*(.-)%s*$")

        if sub == "refresh" or sub == "reload" then
            local _, schemas = discover_package_tools(ss_root, target_os)
            local active = 0
            for _, s in ipairs(schemas) do
                if not disabled[s["function"].name] then active = active + 1 end
            end
            ui.on_log("info", string.format("Refreshed tools from disk: %d active / %d discovered.", active, #schemas))
        elseif sub == "load" or sub == "enable" then
            if rest == "" then
                ui.on_log("error", "Usage: /tools load <tool_name | path/to/tool.lua>")
            elseif rest:match("%.lua$") or rest:find("[/\\]") then
                local full = rest
                if not (full:match("^[A-Za-z]:[/\\]") or full:sub(1, 1) == "/" or full:sub(1, 1) == "\\") then
                    full = sys.join(ss_root, rest)
                end
                if not sys.is_file(full) then
                    ui.on_log("error", "Tool file not found: " .. full)
                else
                    _G._SS_EXTRA_TOOL_FILES = _G._SS_EXTRA_TOOL_FILES or {}
                    _G._SS_EXTRA_TOOL_FILES[full] = true
                    local fn = loadfile(full)
                    local ok_f, mod = fn and pcall(fn) or false, nil
                    local loaded_names = {}
                    if ok_f and type(mod) == "table" then
                        if type(mod.spec) == "table" then
                            local s = mod.spec["function"] or mod.spec
                            if s.name then disabled[s.name] = nil; loaded_names[#loaded_names + 1] = s.name end
                        else
                            for _, item in ipairs(mod) do
                                local s = type(item) == "table" and (item["function"] or item) or nil
                                if s and s.name then disabled[s.name] = nil; loaded_names[#loaded_names + 1] = s.name end
                            end
                        end
                    end
                    if #loaded_names > 0 then
                        ui.on_log("info", "Loaded tool(s) from " .. full .. ": " .. table.concat(loaded_names, ", "))
                    else
                        ui.on_log("error", "Failed to parse tool spec from: " .. full)
                    end
                end
            else
                local registry = discover_package_tools(ss_root, target_os)
                if not registry[rest] then
                    ui.on_log("error", "Unknown tool '" .. rest .. "'. Run '/tools refresh' or pass a .lua path.")
                else
                    disabled[rest] = nil
                    ui.on_log("info", "Loaded (enabled) tool: " .. rest)
                end
            end
        elseif sub == "unload" or sub == "disable" then
            if rest == "" then
                ui.on_log("error", "Usage: /tools unload <tool_name>")
            else
                disabled[rest] = true
                ui.on_log("info", "Unloaded (disabled) tool: " .. rest)
            end
        else
            local registry, schemas = discover_package_tools(ss_root, target_os)
            local active = 0
            local lines = {}
            for _, s in ipairs(schemas) do
                local tname = s["function"].name
                local is_on = not disabled[tname]
                if is_on then active = active + 1 end
                local rt = (registry[tname] and registry[tname].runtime) or "shell"
                lines[#lines + 1] = string.format("  [%s] %-18s (%s) %s",
                    is_on and "on " or "off", tname, rt, s["function"].description)
            end
            table.insert(lines, 1, string.format("Tools (%d active / %d total) — /tools [list|load <name|path>|unload <name>|refresh]:", active, #schemas))
            ui.on_log("info", table.concat(lines, "\n"))
        end
    elseif cmd == "skills" then
        local skills = load_skills(ss_root)
        if #skills == 0 then
            ui.on_log("info", "(no skills installed)")
        else
            local lines = { string.format("Skills (%d):", #skills) }
            for _, sk in ipairs(skills) do
                lines[#lines + 1] = string.format("  %-18s %s", sk.name, sk.description)
            end
            ui.on_log("info", table.concat(lines, "\n"))
        end
    else
        ui.on_log("error", "Unknown command '" .. line:sub(1, 1) .. cmd .. "'. Type /help for available commands.")
    end
    return true
end

---------------------------------------------------------------------------
-- Daemon Backend Session API (called exclusively by lib/daemon.lua)
---------------------------------------------------------------------------
M.detect_os = detect_os
M.discover_tools = discover_package_tools

function M.load_config(ss_root, overrides)
    overrides = overrides or {}
    local cfg_fn = loadfile(sys.join(ss_root, "config.lua"))
        or loadfile(sys.join(ss_root, "config.lua.default"))
    local cfg = cfg_fn and cfg_fn() or {}

    if overrides.model and overrides.model ~= "" then cfg.model = overrides.model end
    local url_ov = overrides.base_url or overrides.url
    if url_ov and url_ov ~= "" then cfg.base_url = url_ov end

    cfg.base_url              = cfg.base_url or os.getenv("SS_API_URL") or os.getenv("OPENAI_BASE_URL") or "https://api.openai.com/v1"
    cfg.api_key               = cfg.api_key  or os.getenv("SS_API_KEY") or os.getenv("OPENAI_API_KEY") or ""
    cfg.model                 = cfg.model    or os.getenv("SS_MODEL")   or "gpt-4o-mini"
    cfg.max_steps             = cfg.max_steps or 16
    cfg.max_tool_output_bytes = cfg.max_tool_output_bytes or 16384
    cfg.context_window_tokens = cfg.context_window_tokens or 128000
    cfg.prune_threshold       = cfg.prune_threshold or 0.75
    cfg.keep_recent_turns     = cfg.keep_recent_turns or 4
    cfg.http_timeout_sec      = cfg.http_timeout_sec or 120
    cfg.max_retries           = cfg.max_retries or 3
    if cfg.show_token_usage == nil then cfg.show_token_usage = true end
    return cfg
end

function M.new_backend_session(ss_root, os_name, cfg, session_id)
    local journal_name = cfg.journal_file or "journal.json"
    local journal_path = (journal_name:match("^/") or journal_name:match("^%a:[\\/]"))
        and journal_name or sys.join(ss_root, journal_name)
    local init_journal, init_journal_raw = load_journal(journal_path)
    return {
        id = session_id or "default",
        ss_root = ss_root,
        os_name = os_name or detect_os(),
        cfg = cfg,
        messages = { { role = "system", content = "" } },
        transcript = {},
        session_state = {
            journal_path = journal_path,
            journal = init_journal,
            last_journal_raw = init_journal_raw,
            usage = { prompt = 0, completion = 0, total = 0, cached = 0, reasoning = 0, exact = false },
            net_state = { disable_stream_options = false },
            disabled_tools = {},
            task_entry = nil,
            ui = nil,
        },
    }
end

function M.get_tools_info(sess)
    local registry, schemas = discover_package_tools(sess.ss_root, sess.os_name)
    local disabled = (sess.session_state and sess.session_state.disabled_tools) or {}
    local out = {}
    for _, s in ipairs(schemas) do
        local fn = s["function"] or {}
        local tname = fn.name or ""
        local spec = registry[tname] or {}
        out[#out + 1] = {
            name        = tname,
            description = fn.description or "",
            runtime     = spec.runtime or "shell",
            enabled     = not disabled[tname],
        }
    end
    return out
end

function M.set_tools_state(sess, spec)
    if not sess.session_state.disabled_tools then
        sess.session_state.disabled_tools = {}
    end
    local disabled = sess.session_state.disabled_tools
    if type(spec) ~= "table" then
        return false, "Invalid tool policy payload"
    end
    if spec.action == "refresh" then
        return true, M.get_tools_info(sess)
    elseif spec.action == "load" and type(spec.path) == "string" and spec.path ~= "" then
        local full = spec.path
        if not (full:match("^[A-Za-z]:[/\\]") or full:sub(1, 1) == "/" or full:sub(1, 1) == "\\") then
            full = sys.join(sess.ss_root, full)
        end
        if not sys.is_file(full) then
            return false, "Tool file not found: " .. full
        end
        _G._SS_EXTRA_TOOL_FILES = _G._SS_EXTRA_TOOL_FILES or {}
        _G._SS_EXTRA_TOOL_FILES[full] = true
        return true, M.get_tools_info(sess)
    end
    if type(spec.tools) == "table" then
        for name, enabled in pairs(spec.tools) do
            if type(name) == "string" and name ~= "" then
                if enabled == false then disabled[name] = true else disabled[name] = nil end
            end
        end
        return true, M.get_tools_info(sess)
    elseif type(spec.name) == "string" and spec.name ~= "" and spec.enabled ~= nil then
        if spec.name == "*" then
            local all_tools = M.get_tools_info(sess)
            for _, t in ipairs(all_tools) do
                if spec.enabled == false then disabled[t.name] = true else disabled[t.name] = nil end
            end
        else
            if spec.enabled == false then disabled[spec.name] = true else disabled[spec.name] = nil end
        end
        return true, M.get_tools_info(sess)
    end
    return false, "Expected { name, enabled } or { tools = { ... } }"
end

function M.get_journal(sess)
    sync_journal_from_disk(sess.session_state)
    return sess.session_state.journal or {}
end

function M.mutate_journal(sess, body)
    if type(body) ~= "table" then
        return false, "Invalid JSON payload"
    end
    sync_journal_from_disk(sess.session_state)
    local journal = sess.session_state.journal
    local journal_path = sess.session_state.journal_path
    local action = tostring(body.action or ""):lower()

    if action == "add" or action == "create" then
        local req_sum = is_nonempty_str(body.request_summary)
            and clamp_sentences(body.request_summary, 3, 400)
            or nil
        if not req_sum then
            return false, "request_summary is required"
        end
        local entry = {
            id              = is_nonempty_str(body.id) and tostring(body.id) or string.format("%s-%d", utc_iso(), #journal + 1),
            started_utc     = utc_iso(),
            cwd             = sys.getcwd(),
            request_raw     = req_sum,
            request_summary = req_sum,
            status          = is_nonempty_str(body.status) and tostring(body.status) or "completed",
            attempts        = {},
        }
        local ok_f, err_f = apply_journal_fields(entry, body)
        if not ok_f then
            return false, err_f
        end
        journal[#journal + 1] = entry
        save_journal(journal_path, journal, sess.session_state)
        return true, journal

    elseif action == "edit" or action == "update" then
        local idx, target = find_journal_entry(journal, body)
        if not idx or not target then
            return false, "Journal entry not found"
        end
        local ok_f, err_f = apply_journal_fields(target, body)
        if not ok_f then
            return false, err_f
        end
        save_journal(journal_path, journal, sess.session_state)
        return true, journal

    elseif action == "remove" or action == "delete" then
        local idx, target = find_journal_entry(journal, body)
        if not idx or not target then
            return false, "Journal entry not found"
        end
        if sess.session_state.task_entry == target then
            sess.session_state.task_entry = nil
        end
        table.remove(journal, idx)
        save_journal(journal_path, journal, sess.session_state)
        return true, journal

    elseif action == "clear" then
        sess.session_state.journal = {}
        sess.session_state.task_entry = nil
        save_journal(journal_path, sess.session_state.journal, sess.session_state)
        return true, sess.session_state.journal
    end

    return false, "Unknown journal action: " .. action
end

function M.format_usage_badge(cfg, messages, session_state)
    local est = estimate_context_tokens(messages, nil)
    local win = cfg.context_window_tokens or 128000
    local pct = math.floor((est / win) * 1000 + 0.5) / 10
    return string.format("tok:%d ctx:%.1f%%", session_state.usage.total or 0, pct)
end

function M.backend_turn(sess, prompt, cwd, ui)
    local prev_cwd = sys.getcwd()
    if type(cwd) == "string" and cwd ~= "" and sys.is_dir(cwd) then
        pcall(sys.chdir, cwd)
    end
    sess.session_state.ui = ui or make_cli_ui()
    sess.messages[#sess.messages + 1] = { role = "user", content = prompt }
    local ok, err = xpcall(function()
        run_agent_turn(sess.cfg, sess.messages, sess.ss_root, sess.os_name, sess.session_state)
    end, debug.traceback)
    pcall(sys.chdir, prev_cwd)
    if not ok then error(err) end
end

function M.backend_slash(sess, line, cwd, ui)
    local prev_cwd = sys.getcwd()
    if type(cwd) == "string" and cwd ~= "" and sys.is_dir(cwd) then
        pcall(sys.chdir, cwd)
    end
    sess.session_state.ui = ui or make_cli_ui()
    local ok_tui_mod, tui_mod = pcall(require, "tui")
    local ok, res = xpcall(function()
        return handle_slash_command(line, sess.cfg, sess.messages, sess.ss_root, sess.os_name, sess.session_state, ok_tui_mod and tui_mod or nil)
    end, debug.traceback)
    pcall(sys.chdir, prev_cwd)
    if not ok then error(res) end
    return res
end

---------------------------------------------------------------------------
-- Thin CLI/TUI Frontend Client (routes strictly through `ss daemon`)
---------------------------------------------------------------------------
function M.run(script_dir, argv)
    if type(script_dir) == "table" and argv == nil then
        argv = script_dir
        script_dir = sys.ss_root()
    end

    local default_os = detect_os()
    local opts, pos = argparse.parse({
        prog = "ss chat",
        description = "Thin AI agent client connected to the persistent ss daemon",
        usage = {
            "ss chat [prompt] [-m <model>] [-u <url>] [-s <session>] [--os <os>]",
        },
        options = {
            { short = "m", long = "model",   type = "string", help = "Override model name" },
            { short = "u", long = "url",     type = "string", help = "Override OpenAI-compatible base URL" },
            { short = "s", long = "session", type = "string", help = "Daemon session ID (default: default)" },
            {              long = "os",      type = "string", help = "Target OS package namespace (default: " .. default_os .. ")" },
        },
    }, argv)

    local ss_root = sys.ss_root()
    local cfg = M.load_config(ss_root, {
        model = (opts.model and opts.model ~= "") and opts.model or nil,
        base_url = (opts.url and opts.url ~= "") and opts.url or nil,
    })
    local target_os = (opts.os and opts.os ~= "") and opts.os or default_os
    local session_id = (opts.session and opts.session ~= "") and opts.session or "default"

    local daemon = require("daemon")
    local client = daemon.open_chat_client(ss_root, {
        script_dir = script_dir,
        session_id = session_id,
        model = (opts.model and opts.model ~= "") and opts.model or nil,
        base_url = (opts.url and opts.url ~= "") and opts.url or nil,
        os = (opts.os and opts.os ~= "") and opts.os or nil,
    })

    local prompt = (pos and #pos > 0) and table.concat(pos, " ") or nil
    if prompt and prompt ~= "" then
        local cli_ui = make_cli_ui()
        local ok_p, err_p = xpcall(function()
            client:send_prompt(prompt, sys.getcwd(), cli_ui)
        end, debug.traceback)
        client:close()
        if not ok_p then error(err_p) end
        return
    end

    -- Interactive mode: minimal termbox2 bar with command-driven vim handoff
    local ok_tui_mod, tui = pcall(require, "tui")
    if ok_tui_mod and cfg.no_tui ~= true then
        local tui_opts = {
            model = client.model or cfg.model,
            base_url = client.base_url or cfg.base_url,
            daemon_pid = client.daemon_pid,
            session_id = client.session_id,
            token_text = client.badge or "",
            history_file = sys.join(ss_root, "history.txt"),
            tty_file = cfg.tui_tty_file,
            ss_root = ss_root,
            welcome = string.format("Daemon PID %s | session=%s | %s — :edit :log :view :open or /help",
                tostring(client.daemon_pid or "?"), tostring(client.session_id), tostring(client.model)),
            get_transcript = function()
                return client:get_transcript()
            end,
            on_idle_tick = function(tui_state)
                client:poll_idle({
                    on_token = function(tok)
                        tui_state:append_tail(tok, "info")
                        tui_state.status_text = "Streaming"
                    end,
                    on_log = function(kind, text)
                        tui_state:set_tail(text, kind)
                    end,
                    on_tokens = function(_, badge)
                        if badge and badge ~= "" then tui_state.token_text = badge end
                    end,
                    on_user = function(text)
                        tui_state:set_tail("› " .. text, "info")
                    end,
                    on_done = function()
                        tui_state.model = client.model or tui_state.model
                        tui_state.token_text = client.badge or tui_state.token_text
                        tui_state.status_text = "Ready"
                    end,
                })
            end,
        }
        local ok_tui, tui_err = pcall(tui.run, tui_opts, function(tui_state, line)
            local tui_ui = make_tui_ui(tui_state)
            local first = line:sub(1, 1)
            if first == "/" or first == ":" then
                local cont = client:send_slash(line, sys.getcwd(), tui_ui)
                tui_state.model = client.model or tui_state.model
                tui_state.token_text = client.badge or tui_state.token_text
                return cont
            end
            local ok_turn, err_turn = pcall(function()
                client:send_prompt(line, sys.getcwd(), tui_ui)
            end)
            tui_state.model = client.model or tui_state.model
            tui_state.token_text = client.badge or tui_state.token_text
            if not ok_turn then
                tui_ui.on_log("error", "Error: " .. tostring(err_turn))
            else
                tui_state.status_text = "Ready"
            end
            return true
        end)

        if ok_tui then
            client:close()
            return
        end
        local err_str = tostring(tui_err or "")
        local is_no_tty = err_str:find("No terminal attached", 1, true)
            or err_str:find("Failed to open terminal", 1, true)
            or err_str:find("tb_init", 1, true)
        if not is_no_tty then
            client:close()
            error(tui_err)
        end
    end

    -- Fallback piped/non-TTY line REPL (still routes exclusively through daemon)
    local cli_ui = make_cli_ui()
    io.write(string.format("ss chat (%s @ %s, daemon pid=%s, session=%s) — type /help or 'exit' to quit\n",
        tostring(client.model), tostring(client.base_url), tostring(client.daemon_pid or "?"), tostring(client.session_id)))
    while true do
        io.write("\n> ")
        io.flush()
        local line = io.read("*l")
        if not line then break end
        line = line:gsub("^\239\187\191", ""):match("^%s*(.-)%s*$")
        if line == "exit" or line == "quit" then
            break
        end
        if line:match("%S") then
            local first = line:sub(1, 1)
            if first == "/" or first == ":" then
                local cont = client:send_slash(line, sys.getcwd(), cli_ui)
                if cont == false then break end
            else
                client:send_prompt(line, sys.getcwd(), cli_ui)
            end
        end
    end
    client:close()
end

return M
