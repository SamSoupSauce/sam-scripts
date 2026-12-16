local M = {}

local function home_ss()
  local h = os.getenv("HOME") or os.getenv("USERPROFILE") or "."
  return h .. "/.ss"
end

local function is_windows()
  return package.config:sub(1, 1) == "\\"
end

local function current_os(override_os)
  if override_os and override_os ~= "" then
    return tostring(override_os):lower()
  end
  if is_windows() then return "windows" end
  local p = io.popen("uname -s 2>/dev/null")
  if p then
    local s = (p:read("*l") or ""):lower()
    p:close()
    if s:match("darwin") then return "macos" end
    if s:match("linux") then return "linux" end
  end
  return "linux"
end

local function trim_slashes(p)
  return tostring(p or ""):gsub("^[/\\]+", ""):gsub("[/\\]+$", "")
end

local function to_rel_bin(p)
  local clean = tostring(p or ""):gsub("\\", "/"):gsub("^/+", "")
  clean = clean:gsub("^bin/", "")
  return "/" .. clean
end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil, "cannot open " .. path end
  local data = f:read("*a")
  f:close()
  return data
end

local function delete_file(path)
  if not path or path == "" then return false end
  local ok = os.remove(path)
  if ok then return true end
  if is_windows() then
    os.execute('del /f /q "' .. path:gsub("/", "\\") .. '" 2>nul')
  else
    os.execute('rm -f "' .. path .. '" 2>/dev/null')
  end
  return true
end

local function write_file(path, data, executable)
  local parent = path:match("^(.*)[/\\][^/\\]+$")
  if parent then
    if is_windows() then
      os.execute('mkdir "' .. parent:gsub("/", "\\") .. '" 2>nul')
    else
      os.execute('mkdir -p "' .. parent .. '"')
    end
  end
  local f = io.open(path, "wb")
  if not f then return nil, "cannot write " .. path end
  f:write(data)
  f:close()
  if executable and not is_windows() then
    os.execute('chmod +x "' .. path .. '"')
  end
  return true
end

local function json_escape(s)
  return tostring(s)
    :gsub("\\", "\\\\")
    :gsub('"', '\\"')
    :gsub("\n", "\\n")
    :gsub("\r", "\\r")
    :gsub("\t", "\\t")
end

local function encode_str_array(list)
  local out = {}
  for _, item in ipairs(list or {}) do
    out[#out + 1] = '"' .. json_escape(item) .. '"'
  end
  return "[" .. table.concat(out, ", ") .. "]"
end

local function parse_json(src)
  local len = #src
  local pos = 1

  local function skip_ws()
    while pos <= len do
      local c = src:sub(pos, pos)
      if c == " " or c == "\t" or c == "\r" or c == "\n" then
        pos = pos + 1
      else
        break
      end
    end
  end

  local parse_value

  local function parse_string()
    if src:sub(pos, pos) ~= '"' then
      return nil, "expected string at pos " .. pos
    end
    pos = pos + 1
    local out = {}
    while pos <= len do
      local c = src:sub(pos, pos)
      if c == '"' then
        pos = pos + 1
        return table.concat(out)
      elseif c == "\\" then
        pos = pos + 1
        local esc = src:sub(pos, pos)
        pos = pos + 1
        if esc == '"' then out[#out + 1] = '"'
        elseif esc == "\\" then out[#out + 1] = "\\"
        elseif esc == "/" then out[#out + 1] = "/"
        elseif esc == "b" then out[#out + 1] = "\b"
        elseif esc == "f" then out[#out + 1] = "\f"
        elseif esc == "n" then out[#out + 1] = "\n"
        elseif esc == "r" then out[#out + 1] = "\r"
        elseif esc == "t" then out[#out + 1] = "\t"
        else out[#out + 1] = esc end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
    return nil, "unterminated string"
  end

  local function parse_array()
    pos = pos + 1
    local arr = {}
    skip_ws()
    if src:sub(pos, pos) == "]" then
      pos = pos + 1
      return arr
    end
    while pos <= len do
      local val, err = parse_value()
      if err then return nil, err end
      arr[#arr + 1] = val
      skip_ws()
      local sep = src:sub(pos, pos)
      if sep == "," then
        pos = pos + 1
      elseif sep == "]" then
        pos = pos + 1
        return arr
      else
        return nil, "expected , or ] at pos " .. pos
      end
    end
    return nil, "unterminated array"
  end

  local function parse_object()
    pos = pos + 1
    local obj = {}
    skip_ws()
    if src:sub(pos, pos) == "}" then
      pos = pos + 1
      return obj
    end
    while pos <= len do
      skip_ws()
      local key, kerr = parse_string()
      if kerr then return nil, kerr end
      skip_ws()
      if src:sub(pos, pos) ~= ":" then
        return nil, "expected : after key " .. tostring(key)
      end
      pos = pos + 1
      local val, verr = parse_value()
      if verr then return nil, verr end
      obj[key] = val
      skip_ws()
      local sep = src:sub(pos, pos)
      if sep == "," then
        pos = pos + 1
      elseif sep == "}" then
        pos = pos + 1
        return obj
      else
        return nil, "expected , or } at pos " .. pos
      end
    end
    return nil, "unterminated object"
  end

  function parse_value()
    skip_ws()
    local c = src:sub(pos, pos)
    if c == "" then return nil, "unexpected end of JSON" end
    if c == "{" then return parse_object() end
    if c == "[" then return parse_array() end
    if c == '"' then return parse_string() end
    if src:sub(pos, pos + 3) == "true" then pos = pos + 4; return true end
    if src:sub(pos, pos + 4) == "false" then pos = pos + 5; return false end
    if src:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil end
    local num_str = src:match("^-?[0-9]+%.?[0-9]*([eE][+-]?[0-9]+)?", pos)
    if num_str then
      pos = pos + #num_str
      return tonumber(num_str)
    end
    return nil, "unexpected token at pos " .. pos
  end

  local root, err = parse_value()
  if err then return nil, err end
  return root
end

local function resolve_dir(base_dir, rel)
  if not rel or rel == "" or rel == "." then return base_dir end
  if rel:sub(1, 1) == "/" or rel:match("^%a:[/\\]") then return rel end
  local lib_tail = rel:match("^%.%./(libraries/.+)$") or rel:match("^%.%./%.%./(libraries/.+)$") or rel:match("^%.%./%.%./%.%./(libraries/.+)$")
  if lib_tail then
    return home_ss() .. "/" .. lib_tail
  end
  if rel:match("^libraries/") then
    return home_ss() .. "/" .. rel
  end
  return base_dir .. "/" .. rel
end

local function binary_candidates(rel_bin, target_os)
  local os_name = current_os(target_os)
  local clean = trim_slashes(rel_bin)
  if os_name == "windows" then
    if clean:lower():match("%.exe$") then
      return { clean }
    end
    return { clean .. ".exe", clean }
  end
  return { clean }
end

local function is_protected_bin(fname)
  local lower = tostring(fname or ""):lower()
  return lower == "ss" or lower == "ss.exe"
end

local function is_protected_lua(rel_lua)
  local norm = tostring(rel_lua or ""):gsub("\\", "/"):gsub("^/+", "")
  return norm == "core" or norm:match("^core/") or norm:match("^%.") or norm:match("/%.")
end

local function encode_installed_record(manifest, os_name, bin_rel_files, lib_entries)
  local lib_chunks = {}
  for _, entry in ipairs(lib_entries or {}) do
    local parts = {
      '"language": "' .. json_escape(entry.language or "") .. '"'
    }
    if entry.includes then
      parts[#parts + 1] = '"includes": ' .. encode_str_array(entry.includes)
    end
    if entry.static then
      parts[#parts + 1] = '"static": ' .. encode_str_array(entry.static)
    end
    if entry.shared then
      parts[#parts + 1] = '"shared": ' .. encode_str_array(entry.shared)
    end
    if entry.lua then
      parts[#parts + 1] = '"lua": ' .. encode_str_array(entry.lua)
    end
    lib_chunks[#lib_chunks + 1] = "      { " .. table.concat(parts, ", ") .. " }"
  end

  local libs_json = (#lib_chunks > 0)
    and ("[\n" .. table.concat(lib_chunks, ",\n") .. "\n    ]")
    or "[]"

  return string.format([[
{
  "name": "%s",
  "version": "%s",
  "os": "%s",
  "installed": {
    "binaries": %s,
    "libraries": %s
  }
}
]],
    json_escape(manifest.name),
    json_escape(manifest.version),
    json_escape(os_name),
    encode_str_array(bin_rel_files),
    libs_json
  )
end

function M.print_help()
  print([[
Usage:
  ss pkg list
  ss pkg info <name>
  ss pkg install <name|path.json>
  ss pkg remove <name|path.json>
  ss pkg clear
  ss pkg help | --help | -h

Unified package manager for Lua modules, C/C++ libraries, and binaries.
]])
end

function M.parse_manifest(raw)
  if type(raw) ~= "string" then return nil, "manifest must be string" end
  local doc, err = parse_json(raw)
  if not doc or type(doc) ~= "table" then
    return nil, "invalid JSON manifest: " .. tostring(err)
  end
  if not doc.name or doc.name == "" then
    return nil, "missing package name in JSON manifest"
  end
  doc.version = doc.version or "0.1.0"
  doc.os = type(doc.os) == "table" and doc.os or {}
  doc.languages = type(doc.languages) == "table" and doc.languages or {}
  return doc
end

function M.supports_os(manifest, target_os)
  local target = current_os(target_os)
  if not manifest.os or #manifest.os == 0 then
    return true
  end
  for _, supported in ipairs(manifest.os) do
    local s = tostring(supported):lower()
    if s == "all" or s == target then
      return true
    end
  end
  return false
end

function M.find_manifest(pkg_name)
  local base = home_ss() .. "/pkg/packages"
  local candidates = {
    base .. "/" .. pkg_name .. "/package.json",
    base .. "/" .. pkg_name .. ".json"
  }
  for _, p in ipairs(candidates) do
    local raw = read_file(p)
    if raw then
      return p, raw
    end
  end
  return nil, "package manifest not found for: " .. tostring(pkg_name)
end

function M.get_c_paths(pkg_name)
  local manifest_path, raw = M.find_manifest(pkg_name)
  if not raw then return nil, manifest_path end
  local manifest, err = M.parse_manifest(raw)
  if not manifest then return nil, err end
  local pkg_dir = manifest_path:match("^(.*)[/\\][^/\\]+$") or (home_ss() .. "/pkg/packages/" .. manifest.name)
  local lib_root = resolve_dir(pkg_dir, manifest.path or ".")
  local out = { include = {}, shared = {}, static = {} }
  for _, entry in ipairs(manifest.languages) do
    local lang = tostring(entry.language or ""):lower()
    if lang == "c" or lang == "cpp" or lang == "c++" then
      for _, inc in ipairs(entry.include or entry.includes or {}) do
        out.include[#out.include + 1] = resolve_dir(lib_root, inc)
      end
      for _, sh in ipairs(entry.shared or {}) do
        out.shared[#out.shared + 1] = resolve_dir(lib_root, sh)
      end
      for _, st in ipairs(entry.static or {}) do
        out.static[#out.static + 1] = resolve_dir(lib_root, st)
      end
    end
  end
  return out
end

function M.install(pkg_or_path, opts)
  opts = opts or {}
  local os_name = current_os(opts.os)
  local manifest_path, raw, err
  if pkg_or_path:match("%.json$") then
    manifest_path = pkg_or_path
    raw, err = read_file(manifest_path)
  else
    manifest_path, raw = M.find_manifest(pkg_or_path)
    if not raw then err = manifest_path end
  end
  if not raw then
    return nil, err
  end

  local manifest, perr = M.parse_manifest(raw)
  if not manifest then
    return nil, perr
  end

  if not opts.force and not M.supports_os(manifest, os_name) then
    return nil, string.format("package %s does not support OS %s", manifest.name, os_name)
  end

  local pkg_dir = manifest_path:match("^(.*)[/\\][^/\\]+$") or (home_ss() .. "/pkg/packages/" .. manifest.name)
  local lib_root = resolve_dir(pkg_dir, manifest.path or ".")
  local lua_dest_root = home_ss() .. "/lua"
  local bin_dest_root = home_ss() .. "/bin"
  local installed_lua = {}
  local installed_bins = {}
  local installed_bin_rels = {}
  local installed_libs = {}
  local lib_artifact_count = 0

  if type(manifest.binary) == "table" then
    local bin_base = resolve_dir(lib_root, manifest.binary.dir or manifest.binary.path or ".")
    for _, rel_bin in ipairs(manifest.binary.files or {}) do
      local found_data, found_cand, last_err = nil, nil, nil
      for _, cand in ipairs(binary_candidates(rel_bin, os_name)) do
        local src_bin = resolve_dir(bin_base, cand)
        local data, rerr = read_file(src_bin)
        if data then
          found_data = data
          found_cand = cand
          break
        else
          last_err = rerr
        end
      end
      if found_data then
        local rel_norm = to_rel_bin(found_cand)
        local dst_bin = bin_dest_root .. rel_norm
        local ok, werr = write_file(dst_bin, found_data, true)
        if not ok then
          return nil, werr
        end
        installed_bins[#installed_bins + 1] = dst_bin
        installed_bin_rels[#installed_bin_rels + 1] = rel_norm
        print("  bin -> " .. rel_norm)
      else
        io.stderr:write("  warn: binary not found (" .. tostring(last_err) .. ")\n")
      end
    end
  end

  for _, lang_entry in ipairs(manifest.languages) do
    local lang = tostring(lang_entry.language or ""):lower()
    if lang == "lua" then
      local lua_base = resolve_dir(lib_root, lang_entry.lua_dir or lang_entry.path or ".")
      local files = lang_entry.files or lang_entry.lua or {}
      local staged_lua = {}
      for _, rel_lua in ipairs(files) do
        local clean_lua = trim_slashes(rel_lua)
        if not is_protected_lua(clean_lua) then
          local src_file = resolve_dir(lua_base, clean_lua)
          local content, rerr = read_file(src_file)
          if not content then
            return nil, "missing lua file " .. src_file .. ": " .. tostring(rerr)
          end
          local out_file = lua_dest_root .. "/" .. clean_lua
          local ok, werr = write_file(out_file, content, false)
          if not ok then
            return nil, werr
          end
          installed_lua[#installed_lua + 1] = out_file
          staged_lua[#staged_lua + 1] = "/" .. clean_lua
        end
      end
      if #staged_lua > 0 then
        installed_libs[#installed_libs + 1] = {
          language = "lua",
          lua = staged_lua
        }
        lib_artifact_count = lib_artifact_count + #staged_lua
      end
    elseif lang == "c" or lang == "cpp" or lang == "c++" then
      local inc_list = {}
      for _, inc in ipairs(lang_entry.include or lang_entry.includes or {}) do
        inc_list[#inc_list + 1] = inc
      end
      local static_list = {}
      for _, st in ipairs(lang_entry.static or {}) do
        static_list[#static_list + 1] = st
      end
      local shared_list = {}
      for _, sh in ipairs(lang_entry.shared or {}) do
        shared_list[#shared_list + 1] = sh
      end
      installed_libs[#installed_libs + 1] = {
        language = lang,
        includes = inc_list,
        static = static_list,
        shared = shared_list
      }
      lib_artifact_count = lib_artifact_count + #static_list + #shared_list
    end
  end

  local record_path = home_ss() .. "/pkg/installed/" .. manifest.name .. ".json"
  local record = encode_installed_record(manifest, os_name, installed_bin_rels, installed_libs)
  write_file(record_path, record, false)

  return manifest, {
    lua = #installed_lua,
    binaries = #installed_bins,
    libraries = lib_artifact_count
  }
end

function M.remove(pkg_or_path)
  if not pkg_or_path or pkg_or_path == "" then
    return nil, "missing package name"
  end

  local pkg_name = pkg_or_path
  local manifest = nil
  local manifest_path, raw = M.find_manifest(pkg_or_path)
  if not raw and pkg_or_path:match("%.json$") then
    manifest_path = pkg_or_path
    raw = read_file(manifest_path)
  end
  if raw then
    manifest = M.parse_manifest(raw)
    if manifest and manifest.name then
      pkg_name = manifest.name
    end
  end

  local record_path = home_ss() .. "/pkg/installed/" .. pkg_name .. ".json"
  local rec_raw = read_file(record_path)
  local has_record = rec_raw ~= nil

  if not manifest and not has_record then
    return nil, "package is not installed: " .. tostring(pkg_name)
  end

  local removed_lua = 0
  local removed_bins = 0
  local removed_libs = 0
  local lua_dest_root = home_ss() .. "/lua"
  local bin_dest_root = home_ss() .. "/bin"

  if rec_raw then
    local rec = parse_json(rec_raw)
    if type(rec) == "table" and type(rec.installed) == "table" then
      for _, rel_bin in ipairs(rec.installed.binaries or {}) do
        local norm_rel = to_rel_bin(rel_bin)
        local fname = norm_rel:match("([^/]+)$") or norm_rel
        if not is_protected_bin(fname) then
          local full_bin = bin_dest_root .. norm_rel
          if read_file(full_bin) then
            delete_file(full_bin)
            removed_bins = removed_bins + 1
          end
        end
      end
      for _, lib_entry in ipairs(rec.installed.libraries or {}) do
        if tostring(lib_entry.language or ""):lower() == "lua" then
          for _, rel_lua in ipairs(lib_entry.lua or {}) do
            local clean_lua = trim_slashes(rel_lua)
            if not is_protected_lua(clean_lua) then
              local full_lua = lua_dest_root .. "/" .. clean_lua
              if read_file(full_lua) then
                delete_file(full_lua)
                removed_lua = removed_lua + 1
              end
            end
          end
        else
          removed_libs = removed_libs + #(lib_entry.static or {}) + #(lib_entry.shared or {})
        end
      end
    end
  end

  if manifest then
    if type(manifest.binary) == "table" then
      for _, rel_bin in ipairs(manifest.binary.files or {}) do
        for _, cand in ipairs(binary_candidates(rel_bin, current_os())) do
          local norm_rel = to_rel_bin(cand)
          local fname = norm_rel:match("([^/]+)$") or norm_rel
          if not is_protected_bin(fname) then
            local full_bin = bin_dest_root .. norm_rel
            if read_file(full_bin) then
              delete_file(full_bin)
              removed_bins = removed_bins + 1
            end
          end
        end
      end
    end
    for _, lang_entry in ipairs(manifest.languages or {}) do
      if tostring(lang_entry.language or ""):lower() == "lua" then
        for _, rel_lua in ipairs(lang_entry.files or lang_entry.lua or {}) do
          local clean_lua = trim_slashes(rel_lua)
          if not is_protected_lua(clean_lua) then
            local full_lua = lua_dest_root .. "/" .. clean_lua
            if read_file(full_lua) then
              delete_file(full_lua)
              removed_lua = removed_lua + 1
            end
          end
        end
      end
    end
  end

  if has_record then
    delete_file(record_path)
  end

  return {
    name = pkg_name,
    removed_record = has_record,
    removed_lua = removed_lua,
    removed_binaries = removed_bins,
    removed_libraries = removed_libs
  }
end

function M.clear_all()
  local base = home_ss() .. "/pkg"
  if is_windows() then
    os.execute('rmdir /s /q "' .. (base .. "\\installed"):gsub("/", "\\") .. '" 2>nul')
    os.execute('rmdir /s /q "' .. (base .. "\\artifacts"):gsub("/", "\\") .. '" 2>nul')
    os.execute('mkdir "' .. (base .. "\\installed"):gsub("/", "\\") .. '" 2>nul')
    os.execute('mkdir "' .. (base .. "\\artifacts"):gsub("/", "\\") .. '" 2>nul')
  else
    os.execute('rm -rf "' .. base .. '/installed"/* "' .. base .. '/artifacts"/*')
  end
  return true
end

function M.list_packages()
  local base = home_ss() .. "/pkg/packages"
  local items = {}
  if is_windows() then
    local p = io.popen('dir /s /b "' .. base:gsub("/", "\\") .. '\\package.json" 2>nul')
    if p then
      for line in p:lines() do
        local clean_line = line:gsub("\r$", "")
        local raw = read_file(clean_line)
        local m = raw and M.parse_manifest(raw)
        if m then
          m.supported = M.supports_os(m)
          items[#items + 1] = m
        end
      end
      p:close()
    end
  else
    local p = io.popen('find "' .. base .. '" -name "package.json" 2>/dev/null | sort')
    if p then
      for line in p:lines() do
        local raw = read_file(line)
        local m = raw and M.parse_manifest(raw)
        if m then
          m.supported = M.supports_os(m)
          items[#items + 1] = m
        end
      end
      p:close()
    end
  end
  return items
end

function M.print_info(pkg_name)
  if not pkg_name or pkg_name == "" then
    io.stderr:write("usage: pkg info <name>\n")
    return 1
  end
  local manifest_path, raw = M.find_manifest(pkg_name)
  if not raw then
    io.stderr:write(tostring(manifest_path) .. "\n")
    return 1
  end
  local m, err = M.parse_manifest(raw)
  if not m then
    io.stderr:write(tostring(err) .. "\n")
    return 1
  end
  local pkg_dir = manifest_path:match("^(.*)[/\\][^/\\]+$") or (home_ss() .. "/pkg/packages/" .. m.name)
  local lib_root = resolve_dir(pkg_dir, m.path or ".")
  print("name:    " .. m.name)
  print("version: " .. m.version)
  print("os:      " .. table.concat(m.os, ", "))
  print("root:    " .. lib_root)
  if type(m.binary) == "table" then
    local bin_base = resolve_dir(lib_root, m.binary.dir or m.binary.path or ".")
    print("binary:  src=" .. bin_base .. " -> rel_root=~/.ss/bin")
    for _, f in ipairs(m.binary.files or {}) do
      for _, cand in ipairs(binary_candidates(f, current_os())) do
        print("  bin: " .. to_rel_bin(cand) .. " (" .. resolve_dir(bin_base, cand) .. ")")
      end
    end
  end
  for _, l in ipairs(m.languages or {}) do
    print("lang:    " .. tostring(l.language))
    for _, inc in ipairs(l.include or l.includes or {}) do print("  include: " .. tostring(inc)) end
    for _, sh in ipairs(l.shared or {}) do print("  shared:  " .. tostring(sh)) end
    for _, st in ipairs(l.static or {}) do print("  static:  " .. tostring(st)) end
    for _, lf in ipairs(l.files or l.lua or {}) do print("  lua:     " .. tostring(lf)) end
  end
  return 0
end

function M.run_command(args)
  local sub = args[1] or "list"
  if sub == "help" or sub == "--help" or sub == "-h" then
    M.print_help()
    return 0
  elseif sub == "info" then
    return M.print_info(args[2])
  elseif sub == "list" then
    local items = M.list_packages()
    for _, m in ipairs(items) do
      local langs = {}
      for _, l in ipairs(m.languages or {}) do
        if l.language then langs[#langs + 1] = l.language end
      end
      if m.binary then langs[#langs + 1] = "binary" end
      print(string.format("%s (%s) os=[%s] langs=[%s] supported=%s",
        m.name, m.version, table.concat(m.os, ","), table.concat(langs, ","), tostring(m.supported)))
    end
    return 0
  elseif sub == "install" then
    local target = args[2]
    if not target then
      io.stderr:write("usage: pkg install <name|path.json>\n")
      return 1
    end
    local m, counts = M.install(target)
    if not m then
      io.stderr:write("install error: " .. tostring(counts) .. "\n")
      return 1
    end
    print(string.format("Installed %s (%s) (lua=%d, binaries=%d, libraries=%d)",
      m.name, m.version, counts.lua, counts.binaries, counts.libraries))
    return 0
  elseif sub == "remove" or sub == "uninstall" then
    local target = args[2]
    if not target then
      io.stderr:write("usage: pkg remove <name|path.json>\n")
      return 1
    end
    local res, err = M.remove(target)
    if not res then
      io.stderr:write("remove error: " .. tostring(err) .. "\n")
      return 1
    end
    print(string.format("Removed %s (lua=%d, binaries=%d, libraries=%d)",
      res.name, res.removed_lua, res.removed_binaries, res.removed_libraries))
    return 0
  elseif sub == "clear" then
    M.clear_all()
    print("Cleared all pkg installs.")
    return 0
  else
    io.stderr:write("unknown pkg command: " .. tostring(sub) .. "\n")
    M.print_help()
    return 1
  end
end


function M.run(script_dir, argv, io_hooks)
  local args = {}
  local auto_yes = false
  for i, v in ipairs(argv or {}) do
    if v == "-y" or v == "--yes" then
      auto_yes = true
    else
      args[#args + 1] = v
    end
  end
  if (args[1] == "install" or args[1] == "remove" or args[1] == "uninstall" or args[1] == "clear") and not auto_yes then
    if io_hooks and type(io_hooks.prompt) == "function" then
      io_hooks.prompt("Run pkg " .. table.concat(args, " ") .. "? [y/N]: ")
    end
  end
  local out_fn = (io_hooks and type(io_hooks.print) == "function") and io_hooks.print or print
  local orig_print = _G.print
  _G.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
    out_fn(table.concat(parts, "\t"))
  end
  local ok_run, res = xpcall(function()
    return M.run_command(args)
  end, debug.traceback)
  _G.print = orig_print
  if not ok_run then
    error(res)
  end
  return res
end

return M
