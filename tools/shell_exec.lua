-- Windows cmd / PowerShell or POSIX sh prefix:
local wrapped_cmd = is_windows
  and ('set "SS_IN_DAEMON=1" && ' .. cmd)
  or  ('SS_IN_DAEMON=1 ' .. cmd)

-- ~/.ss/tools/shell_exec.lua
-- Cross-platform shell execution tool for ss with recursion protection

local ffi = require("ffi")

local M = {}

local IS_WINDOWS = (ffi.os == "Windows")
local MAX_OUTPUT_BYTES = 16384

M.spec = {
  type = "function",
  ["function"] = {
    name = "shell_exec",
    description = "Execute a shell command on the host system (cmd.exe on Windows, /bin/sh on POSIX) and return combined stdout/stderr and exit status. For Lua/LuaJIT evaluation, use 'lua_eval' instead.",
    parameters = {
      type = "object",
      properties = {
        command = {
          type = "string",
          description = "Shell command to execute."
        },
        cwd = {
          type = "string",
          description = "Optional working directory to run the command in."
        }
      },
      required = { "command" }
    }
  }
}

local function escape_win_arg(s)
  return '"' .. s:gsub('"', '\\"') .. '"'
end

local function escape_posix_arg(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function is_recursive_ss_call(cmd)
  local lower = cmd:lower()
  if lower:match("ss%.exe%s+chat") or lower:match("%f[%w_]ss%s+chat") then
    return true
  end
  if lower:match("ss%.exe%s+daemon") or lower:match("%f[%w_]ss%s+daemon") then
    return true
  end
  return false
end

function M.run(args)
  local cmd = type(args) == "table" and args.command or nil
  local cwd = type(args) == "table" and args.cwd or nil

  if type(cmd) ~= "string" or cmd == "" then
    return "error: 'command' must be a non-empty string"
  end

  if is_recursive_ss_call(cmd) then
    return "error: blocked recursive 'ss chat'/'ss daemon' invocation inside shell_exec (would deadlock the single-instance daemon). Use 'lua_eval' for Lua code."
  end

  local wrapped
  if IS_WINDOWS then
    local parts = { 'set "SS_IN_DAEMON=1"' }
    if type(cwd) == "string" and cwd ~= "" then
      parts[#parts + 1] = "cd /d " .. escape_win_arg(cwd)
    end
    parts[#parts + 1] = cmd
    wrapped = "(" .. table.concat(parts, " && ") .. ") 2>&1"
  else
    local parts = { "export SS_IN_DAEMON=1" }
    if type(cwd) == "string" and cwd ~= "" then
      parts[#parts + 1] = "cd " .. escape_posix_arg(cwd)
    end
    parts[#parts + 1] = cmd
    wrapped = "{ " .. table.concat(parts, " && ") .. "; } 2>&1"
  end

  local pipe, err = io.popen(wrapped, "r")
  if not pipe then
    return "error: failed to spawn shell command: " .. tostring(err)
  end

  local output = pipe:read("*a") or ""
  local ok, why, code = pipe:close()

  if #output > MAX_OUTPUT_BYTES then
    local omitted = #output - MAX_OUTPUT_BYTES
    output = output:sub(1, MAX_OUTPUT_BYTES)
      .. string.format("\n... [truncated %d bytes] ...", omitted)
  end

  local exit_code = 0
  if type(ok) == "number" then
    exit_code = ok
  elseif not ok then
    exit_code = tonumber(code) or 1
  end

  if output == "" then
    return string.format("[exit=%d] (no output)", exit_code)
  end

  return string.format("[exit=%d]\n%s", exit_code, output)
end

return M