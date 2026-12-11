local sys = require("sys")
local M = {}

local tmp_seq = 0
local function make_temp_file(prefix)
    tmp_seq = tmp_seq + 1
    local dir = sys.getenv("TEMP") or sys.getenv("TMP") or sys.getenv("TMPDIR") or (sys.is_windows and sys.ss_root() or "/tmp")
    local name = string.format("%s_%d_%d.tmp", prefix or "ss", os.time(), tmp_seq)
    return sys.join(dir, name)
end

local function count_occurrences(haystack, needle)
    if needle == "" then return 0 end
    local count = 0
    local pos = 1
    while true do
        local s, e = haystack:find(needle, pos, true)
        if not s then break end
        count = count + 1
        pos = e + 1
    end
    return count
end

local function replace_literal(haystack, needle, repl, replace_all)
    if replace_all then
        local out = {}
        local pos = 1
        local n = 0
        while true do
            local s, e = haystack:find(needle, pos, true)
            if not s then
                out[#out + 1] = haystack:sub(pos)
                break
            end
            out[#out + 1] = haystack:sub(pos, s - 1)
            out[#out + 1] = repl
            pos = e + 1
            n = n + 1
        end
        return table.concat(out), n
    else
        local s, e = haystack:find(needle, 1, true)
        if not s then return haystack, 0 end
        return haystack:sub(1, s - 1) .. repl .. haystack:sub(e + 1), 1
    end
end

local function glob_to_lua_pattern(glob_str)
    local p = glob_str:gsub("\\", "/")
    local out = { "^" }
    local i = 1
    local len = #p
    while i <= len do
        local c = p:sub(i, i)
        if c == "*" then
            if p:sub(i + 1, i + 1) == "*" then
                if p:sub(i + 2, i + 2) == "/" then
                    out[#out + 1] = ".*/"
                    i = i + 3
                else
                    out[#out + 1] = ".*"
                    i = i + 2
                end
            else
                out[#out + 1] = "[^/]*"
                i = i + 1
            end
        elseif c == "?" then
            out[#out + 1] = "[^/]"
            i = i + 1
        elseif c:match("[%^%$%(%)%%%.%[%]%+%-]") then
            out[#out + 1] = "%" .. c
            i = i + 1
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    out[#out + 1] = "$"
    return table.concat(out)
end

local function match_glob(rel_path, pattern)
    local norm = rel_path:gsub("\\", "/")
    local p = pattern:gsub("\\", "/")
    -- Handle "**/rest" and "prefix/**/rest" matching zero intermediate directories
    if p:sub(1, 3) == "**/" then
        local tail_pat = glob_to_lua_pattern(p:sub(4))
        local full_pat = glob_to_lua_pattern(p)
        if norm:match(tail_pat) or norm:match(full_pat) then return true end
        return false
    end
    if p:find("/**/", 1, true) then
        local collapsed = glob_to_lua_pattern((p:gsub("/%*%*/", "/")))
        if norm:match(collapsed) then return true end
    end
    -- If pattern has no '/', match against basename as well as full relative path
    local pat = glob_to_lua_pattern(p)
    if norm:match(pat) then return true end
    if not p:find("/", 1, true) then
        local base = norm:match("([^/]+)$") or norm
        if base:match(pat) then return true end
    end
    return false
end

local DEFAULT_IGNORES = {
    [".git"] = true,
    ["build"] = true,
    ["node_modules"] = true,
    [".vs"] = true,
}

local function walk_files(root_dir, include_hidden, out, max_collect)
    local entries = sys.listdir(root_dir)
    table.sort(entries, function(a, b) return a.name < b.name end)

    local function rec(dir, prefix)
        if max_collect and #out >= max_collect then return end
        local list = sys.listdir(dir)
        table.sort(list, function(a, b)
            if a.is_dir ~= b.is_dir then return a.is_dir end
            return a.name < b.name
        end)
        for _, ent in ipairs(list) do
            if max_collect and #out >= max_collect then return end
            local skip = false
            if not include_hidden then
                if DEFAULT_IGNORES[ent.name] or ent.name:sub(1, 1) == "." then
                    skip = true
                end
            end
            if not skip then
                local rel = (prefix ~= "") and (prefix .. "/" .. ent.name) or ent.name
                local full = sys.join(dir, ent.name)
                if ent.is_dir then
                    rec(full, rel)
                else
                    out[#out + 1] = { rel = rel, full = full }
                end
            end
        end
    end

    rec(root_dir, "")
    return out
end

local function is_binary_chunk(chunk)
    return chunk:find("\0", 1, true) ~= nil
end

local function _lua_eval_serialize(v)
  local t = type(v)
  if t == "string" then
    return string.format("%q", v)
  elseif t == "number" or t == "boolean" or t == "nil" then
    return tostring(v)
  elseif t == "table" then
    local parts = {}
    local n = #v
    for i = 1, n do parts[#parts + 1] = _lua_eval_serialize(v[i]) end
    for k, val in pairs(v) do
      if not (type(k) == "number" and k >= 1 and k <= n and k % 1 == 0) then
        parts[#parts + 1] = "[" .. _lua_eval_serialize(k) .. "]=" .. _lua_eval_serialize(val)
      end
    end
    return "{" .. table.concat(parts, ", ") .. "}"
  else
    return "<" .. t .. ">"
  end
end

local function tool_lua_eval(args)
  local code = type(args) == "table" and args.code or nil
  if type(code) ~= "string" or code == "" then
    return "error: 'code' must be a non-empty string"
  end
  local logs = {}
  local env = setmetatable({
    print = function(...)
      local n = select("#", ...)
      local row = {}
      for i = 1, n do row[i] = tostring(select(i, ...)) end
      logs[#logs + 1] = table.concat(row, "\t")
    end
  }, { __index = _G })
  local chunk, err = loadstring("return " .. code, "=lua_eval")
  if not chunk then chunk, err = loadstring(code, "=lua_eval") end
  if not chunk then return "compile error: " .. tostring(err) end
  setfenv(chunk, env)
  local results = { xpcall(chunk, debug.traceback) }
  local ok = table.remove(results, 1)
  if not ok then return "runtime error: " .. tostring(results[1]) end
  local out = {}
  if #logs > 0 then out[#out + 1] = table.concat(logs, "\n") end
  if #results > 0 then
    local ret_strs = {}
    for i = 1, #results do ret_strs[i] = _lua_eval_serialize(results[i]) end
    out[#out + 1] = "=> " .. table.concat(ret_strs, ", ")
  end
  return #out == 0 and "(ok, no output)" or table.concat(out, "\n")
end

local function tool_shell_exec(args)
    local cmd = tostring(args.command or "")
    if cmd == "" then
        return "[exit_code: 1]\nError: command is required"
    end

    local tmp_out = make_temp_file("ss_cmd")
    local wrapped = sys.is_windows
        and string.format('(%s) > "%s" 2>&1', cmd, tmp_out)
        or  string.format('{ %s; } > "%s" 2>&1', cmd, tmp_out)

    local rc = sys.exec(wrapped)
    local out = ""
    local f = io.open(tmp_out, "rb")
    if f then
        out = f:read("*a") or ""
        f:close()
    end
    os.remove(tmp_out)

    if out == "" then
        return string.format("[exit_code: %d]\n(no output)", rc)
    end
    return string.format("[exit_code: %d]\n%s", rc, out)
end

local function tool_read_file(args)
    local path = tostring(args.path or "")
    local f, err = io.open(path, "rb")
    if not f then
        return "Error opening file '" .. path .. "': " .. tostring(err)
    end
    local data = f:read("*a") or ""
    f:close()

    local total_bytes = #data
    local max_bytes = tonumber(args.max_bytes) or 12000
    if max_bytes < 1 then max_bytes = 1 end
    if max_bytes > 65536 then max_bytes = 65536 end

    if args.byte_offset ~= nil then
        local offset = math.max(0, math.floor(tonumber(args.byte_offset) or 0))
        local slice = data:sub(offset + 1, offset + max_bytes)
        local end_byte = offset + #slice
        local eof = (end_byte >= total_bytes)
        return string.format(
            "[file: %s | bytes %d-%d of %d | eof=%s]\n%s",
            path, offset, end_byte, total_bytes, tostring(eof), slice
        )
    end

    -- Line-chunked reading
    local lines = {}
    local pos = 1
    while pos <= total_bytes do
        local nl = data:find("\n", pos, true)
        if nl then
            local line = data:sub(pos, nl - 1):gsub("\r$", "")
            lines[#lines + 1] = line
            pos = nl + 1
            if pos > total_bytes and data:sub(-1) == "\n" then
                break
            end
        else
            lines[#lines + 1] = data:sub(pos):gsub("\r$", "")
            break
        end
    end

    local total_lines = #lines
    if total_lines == 0 then
        return string.format("[file: %s | 0 lines | 0 bytes | eof=true]\n", path)
    end

    local start_line = math.max(1, math.floor(tonumber(args.start_line) or 1))
    if start_line > total_lines then
        return string.format("[file: %s | start_line %d exceeds total_lines %d | 0 bytes]", path, start_line, total_lines)
    end
    local req_end = args.end_line and math.min(total_lines, math.floor(tonumber(args.end_line))) or total_lines

    local out = {}
    local used_bytes = 0
    local actual_end = start_line - 1
    for ln = start_line, req_end do
        local formatted = string.format("%d: %s", ln, lines[ln])
        local add_len = #formatted + 1
        if #out > 0 and (used_bytes + add_len) > max_bytes then
            break
        end
        out[#out + 1] = formatted
        used_bytes = used_bytes + add_len
        actual_end = ln
    end

    local eof = (actual_end >= total_lines)
    local header = string.format(
        "[file: %s | lines %d-%d of %d | bytes %d of %d | eof=%s]",
        path, start_line, actual_end, total_lines, used_bytes, total_bytes, tostring(eof)
    )
    if not eof then
        header = header .. string.format(" (next: start_line=%d)", actual_end + 1)
    end
    return header .. "\n" .. table.concat(out, "\n")
end

local function tool_write_file(args)
    local path = tostring(args.path or "")
    local content = tostring(args.content or "")
    local parent = path:match("^(.*)[/\\][^/\\]+$")
    if parent and parent ~= "" then
        sys.mkdir_p(parent)
    end
    local f, err = io.open(path, "wb")
    if not f then
        return "Error opening file for write: " .. tostring(err)
    end
    f:write(content)
    f:close()
    return string.format("Wrote %d bytes to %s", #content, path)
end

local function tool_edit_file(args)
    local path = tostring(args.path or "")
    if path == "" then return "Error: path is required" end

    local f, err = io.open(path, "rb")
    if not f then
        return "Error opening file '" .. path .. "': " .. tostring(err)
    end
    local orig = f:read("*a") or ""
    f:close()

    local edits_list = {}
    if type(args.edits) == "table" and #args.edits > 0 then
        for idx, item in ipairs(args.edits) do
            if type(item) ~= "table" or type(item.target) ~= "string" or item.replacement == nil then
                return string.format("Error: edits[%d] must have string 'target' and 'replacement'", idx)
            end
            edits_list[#edits_list + 1] = {
                target = item.target,
                replacement = tostring(item.replacement),
                replace_all = (item.replace_all == true) or (args.replace_all == true),
            }
        end
    elseif type(args.target) == "string" and args.replacement ~= nil then
        edits_list[1] = {
            target = args.target,
            replacement = tostring(args.replacement),
            replace_all = (args.replace_all == true),
        }
    else
        return "Error: provide either (target, replacement) or edits array"
    end

    -- Validate all targets on original content first for multi-edit atomicity
    for idx, ed in ipairs(edits_list) do
        if ed.target == "" then
            return string.format("Error: edit %d has empty target", idx)
        end
        local cnt = count_occurrences(orig, ed.target)
        if cnt == 0 then
            return string.format("Error: edit %d target not found in %s", idx, path)
        end
        if cnt > 1 and not ed.replace_all then
            return string.format(
                "Error: edit %d target matched %d times in %s; provide more surrounding context or set replace_all=true",
                idx, cnt, path
            )
        end
    end

    local updated = orig
    local total_replacements = 0
    for idx, ed in ipairs(edits_list) do
        local next_str, n = replace_literal(updated, ed.target, ed.replacement, ed.replace_all)
        if n == 0 then
            return string.format("Error: edit %d overlapped a previous edit and no longer matched", idx)
        end
        updated = next_str
        total_replacements = total_replacements + n
    end

    local wf, werr = io.open(path, "wb")
    if not wf then
        return "Error writing file '" .. path .. "': " .. tostring(werr)
    end
    wf:write(updated)
    wf:close()

    return string.format(
        "Edited %s: applied %d edit(s) (%d replacement(s), %d -> %d bytes)",
        path, #edits_list, total_replacements, #orig, #updated
    )
end

local function tool_list_dir(args)
    local dir = (args.path and args.path ~= "") and tostring(args.path) or "."
    if not sys.is_dir(dir) then
        return "Error: directory not found: " .. dir
    end
    local entries = sys.listdir(dir)
    table.sort(entries, function(a, b)
        if a.is_dir ~= b.is_dir then return a.is_dir end
        return a.name < b.name
    end)
    if #entries == 0 then
        return "(empty directory: " .. dir .. ")"
    end
    local lines = {}
    for _, ent in ipairs(entries) do
        if ent.is_dir then
            lines[#lines + 1] = ent.name .. "/"
        else
            lines[#lines + 1] = ent.name
        end
    end
    return table.concat(lines, "\n")
end

local function tool_glob(args)
    local pattern = tostring(args.pattern or "")
    if pattern == "" then return "Error: pattern is required" end
    local root = (args.path and args.path ~= "") and tostring(args.path) or "."
    if not sys.is_dir(root) then
        return "Error: directory not found: " .. root
    end
    local max_results = math.max(1, math.floor(tonumber(args.max_results) or 200))
    local include_hidden = (args.include_hidden == true)

    local all_files = {}
    walk_files(root, include_hidden, all_files, 10000)

    local matches = {}
    for _, item in ipairs(all_files) do
        if match_glob(item.rel, pattern) then
            matches[#matches + 1] = item.rel
            if #matches >= max_results then break end
        end
    end

    if #matches == 0 then
        return string.format("No files matched '%s' under %s", pattern, root)
    end
    local note = (#matches >= max_results) and string.format("\n[truncated at %d results]", max_results) or ""
    return table.concat(matches, "\n") .. note
end

local function tool_grep(args)
    local pat = tostring(args.pattern or "")
    if pat == "" then return "Error: pattern is required" end
    local root = (args.path and args.path ~= "") and tostring(args.path) or "."
    local case_insensitive = (args.case_insensitive == true)
    local use_regex = (args.regex == true)
    local ctx = math.max(0, math.floor(tonumber(args.context_lines) or 0))
    local max_results = math.max(1, math.floor(tonumber(args.max_results) or 100))
    local file_glob = (args.glob and args.glob ~= "") and tostring(args.glob) or nil

    local needle = case_insensitive and pat:lower() or pat

    local files = {}
    if sys.is_file(root) then
        files[1] = { rel = root, full = root }
    elseif sys.is_dir(root) then
        walk_files(root, false, files, 10000)
    else
        return "Error: path not found: " .. root
    end

    local out = {}
    local match_count = 0

    for _, item in ipairs(files) do
        if match_count >= max_results then break end
        if not file_glob or match_glob(item.rel, file_glob) then
            local f = io.open(item.full, "rb")
            if f then
                local head = f:read(1024)
                if head and not is_binary_chunk(head) then
                    local rest = f:read("*a") or ""
                    f:close()
                    local content = head .. rest
                    local lines = {}
                    local pos = 1
                    local clen = #content
                    while pos <= clen do
                        local nl = content:find("\n", pos, true)
                        if nl then
                            lines[#lines + 1] = content:sub(pos, nl - 1):gsub("\r$", "")
                            pos = nl + 1
                            if pos > clen and content:sub(-1) == "\n" then break end
                        else
                            lines[#lines + 1] = content:sub(pos):gsub("\r$", "")
                            break
                        end
                    end

                    for ln, text in ipairs(lines) do
                        local hay = case_insensitive and text:lower() or text
                        local ok_match, found = pcall(string.find, hay, needle, 1, not use_regex)
                        if not ok_match then
                            return "Error: invalid pattern: " .. tostring(found)
                        end
                        if found then
                            match_count = match_count + 1
                            local s_ctx = math.max(1, ln - ctx)
                            local e_ctx = math.min(#lines, ln + ctx)
                            for c_ln = s_ctx, e_ctx do
                                local sep = (c_ln == ln) and ":" or "-"
                                out[#out + 1] = string.format("%s:%d%s %s", item.rel, c_ln, sep, lines[c_ln])
                            end
                            if ctx > 0 then out[#out + 1] = "--" end
                            if match_count >= max_results then break end
                        end
                    end
                else
                    f:close()
                end
            end
        end
    end

    if match_count == 0 then
        return string.format("No matches for '%s' in %s", pat, root)
    end
    local note = (match_count >= max_results) and string.format("\n[truncated at %d matches]", max_results) or ""
    return table.concat(out, "\n") .. note
end

function M.run(args, tool_name)
    if tool_name == "shell_exec" then return tool_shell_exec(args)
    elseif tool_name == "lua_eval" then return tool_lua_eval(args)
    elseif tool_name == "read_file" then return tool_read_file(args)
    elseif tool_name == "write_file" then return tool_write_file(args)
    elseif tool_name == "edit_file" then return tool_edit_file(args)
    elseif tool_name == "list_dir" then return tool_list_dir(args)
    elseif tool_name == "glob" then return tool_glob(args)
    elseif tool_name == "grep" then return tool_grep(args)
    end

    -- Legacy fallback if invoked without tool_name
    if args.command ~= nil then return tool_shell_exec(args)
    elseif args.code ~= nil then return tool_lua_eval(args)
    elseif args.content ~= nil and args.path ~= nil then return tool_write_file(args)
    elseif args.path ~= nil and sys.is_file(tostring(args.path)) then return tool_read_file(args)
    else return tool_list_dir(args)
    end
end

return M