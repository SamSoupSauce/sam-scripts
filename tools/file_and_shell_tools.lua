local sys = require("sys")
local json = require("json")

local function resolve_target_path(p)
  p = tostring(p or "")
  if p:sub(1, 2) == "~/" then
    local home = os.getenv("HOME") or "/home/sam"
    return home .. p:sub(2)
  elseif p == "~" then
    return os.getenv("HOME") or "/home/sam"
  end
  return p
end

local function do_write_file(args)
  local target = resolve_target_path(args.path)
  if target == "" then
    return json.encode({ ok = false, error = "path is required" })
  end
  local parent = target:match("^(.*)/[^/]+$")
  if parent and parent ~= "" and sys.mkdir_p then
    sys.mkdir_p(parent)
  end
  local f, err = io.open(target, "wb")
  if not f then
    return json.encode({ ok = false, error = tostring(err), path = target })
  end
  local data = tostring(args.content or "")
  f:write(data)
  f:close()
  return json.encode({
    ok = true,
    file = target:match("([^/]+)$") or target,
    path = target,
    bytes = #data,
    content = data
  })
end

local function do_shell_exec(args)
  local cmd = tostring(args.command or "")
  if cmd == "" then
    return json.encode({ ok = false, error = "command is required" })
  end
  local tmp = string.format("/tmp/ss_sh_%d_%d.out", os.time(), math.random(1000, 9999))
  local wrapped = string.format("{ %s; } > %q 2>&1; printf '\\n__RC__=%%d\\n' $?", cmd, tmp)
  os.execute(wrapped)
  local f = io.open(tmp, "rb")
  local raw = f and f:read("*a") or ""
  if f then f:close() end
  os.remove(tmp)
  local body, rc_s = raw:match("^(.*)\n__RC__=(%d+)\n?$")
  local rc = tonumber(rc_s) or 0
  return json.encode({ ok = (rc == 0), exit_code = rc, output = body or raw })
end

local module = {
  {
    runtime = "luajit",
    ["function"] = {
      name = "write_file",
      description = "Write text content to a file path (creates parent directories if needed).",
      parameters = {
        type = "object",
        properties = {
          path = { type = "string", description = "Target file path (supports ~/...)" },
          content = { type = "string", description = "File content to write" }
        },
        required = { "path", "content" }
      }
    },
    run = do_write_file
  },
  {
    runtime = "luajit",
    ["function"] = {
      name = "shell_exec",
      description = "Execute a shell command and return exit code and combined output.",
      parameters = {
        type = "object",
        properties = {
          command = { type = "string", description = "Shell command to run" }
        },
        required = { "command" }
      }
    },
    run = do_shell_exec
  }
}

-- Module-level dispatcher used by the executor: mod.run(args, name)
module.run = function(args, name)
  if name == "write_file" then return do_write_file(args) end
  if name == "shell_exec" then return do_shell_exec(args) end
  return json.encode({ ok = false, error = "unknown tool: " .. tostring(name) })
end

return module
