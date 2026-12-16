local sys = require("sys")
local json = require("json")

local function expand_path(p)
  p = tostring(p or "")
  if p:sub(1, 2) == "~/" then
    local home = os.getenv("HOME") or "/home/sam"
    return home .. p:sub(2)
  elseif p == "~" then
    return os.getenv("HOME") or "/home/sam"
  end
  return p
end

local function read_all(path)
  local f = io.open(path, "rb")
  if not f then return nil, "cannot open file for reading" end
  local d = f:read("*a")
  f:close()
  return d or "", nil
end

local function write_all(path, content)
  local parent = path:match("^(.*)/[^/]+$")
  if parent and parent ~= "" and sys.mkdir_p then
    sys.mkdir_p(parent)
  end
  local f, err = io.open(path, "wb")
  if not f then return false, tostring(err) end
  f:write(content)
  f:close()
  return true, nil
end

local function apply_patch(existing, args)
  -- Support line-range patch (start_line, end_line, content) or exact substring patch (find/target, replace/replacement)
  if args.start_line ~= nil then
    local s_line = math.max(1, math.floor(tonumber(args.start_line) or 1))
    local e_line = math.floor(tonumber(args.end_line) or s_line)
    local lines = {}
    local pos = 1
    while true do
      local nl = existing:find("\n", pos, true)
      if not nl then
        lines[#lines + 1] = existing:sub(pos)
        break
      end
      lines[#lines + 1] = existing:sub(pos, nl - 1)
      pos = nl + 1
    end
    if s_line > #lines + 1 then
      return nil, string.format("start_line %d out of range (%d lines)", s_line, #lines)
    end
    local repl_str = tostring(args.content or "")
    if repl_str:sub(-1) == "\n" then repl_str = repl_str:sub(1, -2) end
    local repl_lines = {}
    if repl_str ~= "" then
      for ln in (repl_str .. "\n"):gmatch("(.-)\n") do
        repl_lines[#repl_lines + 1] = ln
      end
    end
    local out_lines = {}
    for i = 1, math.min(#lines, s_line - 1) do
      out_lines[#out_lines + 1] = lines[i]
    end
    for _, rln in ipairs(repl_lines) do
      out_lines[#out_lines + 1] = rln
    end
    for i = e_line + 1, #lines do
      out_lines[#out_lines + 1] = lines[i]
    end
    local joined = table.concat(out_lines, "\n")
    if existing:sub(-1) == "\n" or #out_lines > 0 then
      joined = joined .. "\n"
    end
    return joined, nil
  end

  local needle = args.find or args.target or args.old_string
  local repl = args.replace
  if repl == nil then repl = args.replacement end
  if repl == nil then repl = args.new_string end
  if repl == nil then repl = args.content end
  if type(needle) ~= "string" or needle == "" then
    return nil, "patch requires either start_line/end_line or find/target/old_string"
  end
  if type(repl) ~= "string" then
    return nil, "patch requires replacement text (replace, replacement, new_string, or content)"
  end
  local s, e = existing:find(needle, 1, true)
  if not s then
    return nil, "target snippet not found in file"
  end
  if args.replace_all == true then
    local parts = {}
    local cur = 1
    while true do
      local ms, me = existing:find(needle, cur, true)
      if not ms then
        parts[#parts + 1] = existing:sub(cur)
        break
      end
      parts[#parts + 1] = existing:sub(cur, ms - 1)
      parts[#parts + 1] = tostring(repl)
      cur = me + 1
    end
    return table.concat(parts), nil
  end
  return existing:sub(1, s - 1) .. tostring(repl) .. existing:sub(e + 1), nil
end

return {
  spec = {
    runtime = "luajit",
    ["function"] = {
      name = "file_io",
      description = "Generic file I/O tool supporting full or line/substring patched reads and writes.",
      parameters = {
        type = "object",
        properties = {
          op = { type = "string", description = "Operation: 'read' | 'write' | 'patch' | 'append'" },
          path = { type = "string", description = "Target file path (supports ~/...)" },
          content = { type = "string", description = "Content for 'write', 'append', or line-range 'patch'" },
          start_line = { type = "integer", description = "1-based start line for line-range 'patch'" },
          end_line = { type = "integer", description = "1-based end line for line-range 'patch'" },
          find = { type = "string", description = "Exact text snippet to replace for substring 'patch'" },
          replace = { type = "string", description = "Replacement text for substring 'patch'" },
          replace_all = { type = "boolean", description = "Replace all matches when using 'find'" },
          offset = { type = "integer", description = "Optional 0-based byte offset for 'read'" },
          length = { type = "integer", description = "Optional max bytes to read for 'read'" }
        },
        required = { "op", "path" }
      }
    }
  },
  run = function(args)
    local op = tostring(args.op or ""):lower()
    local target = expand_path(args.path)
    if target == "" then
      return json.encode({ ok = false, error = "path is required" })
    end

    if op == "read" then
      local data, rerr = read_all(target)
      if not data then
        return json.encode({ ok = false, error = rerr, path = target })
      end
      local off = math.max(0, math.floor(tonumber(args.offset) or 0))
      local slice = data
      if off > 0 then
        slice = data:sub(off + 1)
      end
      if args.length ~= nil then
        local lim = math.max(0, math.floor(tonumber(args.length) or 0))
        slice = slice:sub(1, lim)
      end
      return json.encode({
        ok = true,
        op = "read",
        file = target:match("([^/]+)$") or target,
        path = target,
        total_bytes = #data,
        bytes = #slice,
        content = slice
      })
    end

    if op == "write" then
      local content = tostring(args.content or "")
      local ok_w, werr = write_all(target, content)
      if not ok_w then
        return json.encode({ ok = false, error = werr, path = target })
      end
      return json.encode({
        ok = true,
        op = "write",
        file = target:match("([^/]+)$") or target,
        path = target,
        bytes = #content,
        content = content
      })
    end

    if op == "append" then
      local existing = read_all(target) or ""
      local add = tostring(args.content or "")
      local next_data = existing .. add
      local ok_w, werr = write_all(target, next_data)
      if not ok_w then
        return json.encode({ ok = false, error = werr, path = target })
      end
      return json.encode({
        ok = true,
        op = "append",
        file = target:match("([^/]+)$") or target,
        path = target,
        appended_bytes = #add,
        bytes = #next_data,
        content = next_data
      })
    end

    if op == "patch" then
      local existing, rerr = read_all(target)
      if not existing then
        return json.encode({ ok = false, error = rerr, path = target })
      end
      local patched, perr = apply_patch(existing, args)
      if not patched then
        return json.encode({ ok = false, error = perr, path = target })
      end
      local ok_w, werr = write_all(target, patched)
      if not ok_w then
        return json.encode({ ok = false, error = werr, path = target })
      end
      return json.encode({
        ok = true,
        op = "patch",
        file = target:match("([^/]+)$") or target,
        path = target,
        bytes = #patched,
        content = patched
      })
    end

    return json.encode({ ok = false, error = "Unsupported op: " .. tostring(op) })
  end
}
