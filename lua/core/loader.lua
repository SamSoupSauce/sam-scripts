local M = {}

local function is_hidden(path)
  for part in path:gmatch("[^/\\]+") do
    if part:sub(1, 1) == "." then
      return true
    end
  end
  return false
end

local function list_lua_files(dir, out)
  out = out or {}
  local sep = package.config:sub(1, 1)
  local p = io.popen((sep == "\\")
    and (\x27dir /s /b "\x27 .. dir .. \x27\\*.lua" 2>nul\x27)
    or (\x27find "\x27 .. dir .. \x27" -type f -name "*.lua" 2>/dev/null\x27))
  if not p then return out end
  for line in p:lines() do
    line = line:gsub("\r$", "")
    if line ~= "" and not is_hidden(line) then
      out[#out + 1] = line
    end
  end
  p:close()
  table.sort(out)
  return out
end

function M.load_tree(root_dir)
  local files = list_lua_files(root_dir)
  local loaded = {}
  for _, path in ipairs(files) do
    local chunk, err = loadfile(path)
    if not chunk then
      error("Failed loading Lua file " .. path .. ": " .. tostring(err))
    end
    local ok, mod = pcall(chunk)
    if not ok then
      error("Failed executing Lua file " .. path .. ": " .. tostring(mod))
    end
    loaded[#loaded + 1] = { path = path, module = mod }
  end
  return loaded
end

return M
