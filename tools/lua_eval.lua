-- ~/.ss/tools/lua_eval.lua
-- Direct LuaJIT evaluation tool for ss (avoids recursive `ss chat` shell calls)

local M = {}

M.spec = {
  type = "function",
  ["function"] = {
    name = "lua_eval",
    description = "Evaluate Lua / LuaJIT code directly inside the ss runtime and return printed output and return values. Use this instead of shelling out to lua, luajit, or ss chat.",
    parameters = {
      type = "object",
      properties = {
        code = {
          type = "string",
          description = "Lua or LuaJIT source code to execute (e.g. 'return 1 + 1' or 'print(1 + 1)')."
        }
      },
      required = { "code" }
    }
  }
}

local function serialize_val(v)
  local t = type(v)
  if t == "string" then
    return string.format("%q", v)
  elseif t == "number" or t == "boolean" or t == "nil" then
    return tostring(v)
  elseif t == "table" then
    local parts = {}
    local n = #v
    for i = 1, n do
      parts[#parts + 1] = serialize_val(v[i])
    end
    for k, val in pairs(v) do
      if not (type(k) == "number" and k >= 1 and k <= n and k % 1 == 0) then
        parts[#parts + 1] = "[" .. serialize_val(k) .. "]=" .. serialize_val(val)
      end
    end
    return "{" .. table.concat(parts, ", ") .. "}"
  else
    return "<" .. t .. ">"
  end
end

function M.run(args)
  local code = type(args) == "table" and args.code or nil
  if type(code) ~= "string" or code == "" then
    return "error: 'code' must be a non-empty string"
  end

  local logs = {}
  local env = setmetatable({
    print = function(...)
      local n = select("#", ...)
      local row = {}
      for i = 1, n do
        row[i] = tostring(select(i, ...))
      end
      logs[#logs + 1] = table.concat(row, "\t")
    end
  }, { __index = _G })

  -- Try expression form first ("return <code>") so bare expressions like "1 + 1" work out of the box
  local chunk, err = loadstring("return " .. code, "=lua_eval")
  if not chunk then
    chunk, err = loadstring(code, "=lua_eval")
  end
  if not chunk then
    return "compile error: " .. tostring(err)
  end

  setfenv(chunk, env)

  local results = { xpcall(chunk, debug.traceback) }
  local ok = table.remove(results, 1)
  if not ok then
    return "runtime error: " .. tostring(results[1])
  end

  local out = {}
  if #logs > 0 then
    out[#out + 1] = table.concat(logs, "\n")
  end
  if #results > 0 then
    local ret_strs = {}
    for i = 1, #results do
      ret_strs[i] = serialize_val(results[i])
    end
    out[#out + 1] = "=> " .. table.concat(ret_strs, ", ")
  end

  if #out == 0 then
    return "(ok, no output)"
  end
  return table.concat(out, "\n")
end

return M