-- scripts/build_deps.lua
-- Downloads LuaJIT, libyaml, and argparse from GitHub, compiles static libraries,
-- and stages them into pkg/artifacts/<os>/{libraries,include} for CMake static linking.

local is_win = package.config:sub(1, 1) == "\\"

local function detect_os()
    if is_win then return "windows" end
    local p = io.popen("uname -s 2>/dev/null")
    local u = p and (p:read("*l") or ""):lower() or ""
    if p then p:close() end
    if u:find("darwin", 1, true) then return "macos" end
    return "linux"
end

local function join(...)
    local sep = is_win and "\\" or "/"
    local parts = { ... }
    local out = table.concat(parts, sep)
    return is_win and out:gsub("/", "\\") or out:gsub("\\", "/")
end

local function quote(s)
    return '"' .. tostring(s):gsub('"', '\\"') .. '"'
end

local function run(cmd, cwd)
    local full = cmd
    if cwd and cwd ~= "" then
        if is_win then
            full = string.format('cd /d %s && %s', quote(cwd), cmd)
        else
            full = string.format('cd %s && %s', quote(cwd), cmd)
        end
    end
    print(">> " .. full)
    local r1, r2, r3 = os.execute(full)
    local ok = (r1 == true) or (r1 == 0) or (r2 == "exit" and r3 == 0)
    if not ok then
        error("Command failed: " .. full)
    end
end

local function mkdir_p(dir)
    if is_win then
        os.execute(string.format('if not exist %s mkdir %s', quote(dir), quote(dir)))
    else
        os.execute(string.format('mkdir -p %s', quote(dir)))
    end
end

local function copy_file(src, dst)
    local rf = assert(io.open(src, "rb"), "Missing source file: " .. src)
    local data = rf:read("*a")
    rf:close()
    local wf = assert(io.open(dst, "wb"), "Cannot write destination file: " .. dst)
    wf:write(data)
    wf:close()
end

local function exists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

local function rmdir_rf(dir)
    if is_win then
        os.execute(string.format('if exist %s rmdir /s /q %s', quote(dir), quote(dir)))
    else
        os.execute(string.format('rm -rf %s', quote(dir)))
    end
end

local function resolve_root()
    local src = debug.getinfo(1, "S").source
    if src:sub(1, 1) == "@" then
        local script_path = src:sub(2)
        local parent = script_path:match("^(.*)[/\\]scripts[/\\][^/\\]+$")
        if parent and parent ~= "" then return parent end
    end
    return "."
end

local root    = resolve_root()
local os_name = detect_os()
local src_dir = join(root, "pkg", "src", os_name)
local art_dir = join(root, "pkg", "artifacts", os_name)
local inc_dir = join(art_dir, "include")
local lib_dir = join(art_dir, "libraries")

mkdir_p(src_dir)
mkdir_p(inc_dir)
mkdir_p(lib_dir)

-- 1) Clone & build LuaJIT statically
local luajit_dir = join(src_dir, "LuaJIT")
if not exists(join(luajit_dir, "src", "luajit.h")) then
    rmdir_rf(luajit_dir)
    run("git clone --depth 1 https://github.com/LuaJIT/LuaJIT.git " .. quote(luajit_dir))
end

local lj_src = join(luajit_dir, "src")
if is_win then
    run("msvcbuild.bat static", lj_src)
    copy_file(join(lj_src, "lua51.lib"), join(lib_dir, "luajit.lib"))
    copy_file(join(lj_src, "lua51.lib"), join(lib_dir, "lua51.lib"))
else
    run("make -j4 BUILDMODE=static", lj_src)
    copy_file(join(lj_src, "libluajit.a"), join(lib_dir, "libluajit.a"))
end

for _, h in ipairs({ "lua.h", "lualib.h", "lauxlib.h", "luaconf.h", "luajit.h" }) do
    copy_file(join(lj_src, h), join(inc_dir, h))
end

-- 2) Clone & build libyaml statically
local libyaml_dir = join(src_dir, "libyaml")
if not exists(join(libyaml_dir, "CMakeLists.txt")) then
    rmdir_rf(libyaml_dir)
    run("git clone --depth 1 https://github.com/yaml/libyaml.git " .. quote(libyaml_dir))
end

local yaml_build = join(libyaml_dir, "build")
run(string.format(
    "cmake -S %s -B %s -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON",
    quote(libyaml_dir), quote(yaml_build)
))
run(string.format("cmake --build %s --config Release --parallel", quote(yaml_build)))

if is_win then
    local candidates = {
        join(yaml_build, "Release", "yaml.lib"),
        join(yaml_build, "Release", "libyaml.lib"),
        join(yaml_build, "yaml.lib"),
    }
    local found
    for _, c in ipairs(candidates) do
        if exists(c) then found = c; break end
    end
    assert(found, "Could not locate built static yaml.lib in " .. yaml_build)
    copy_file(found, join(lib_dir, "yaml.lib"))
else
    local candidates = {
        join(yaml_build, "libyaml.a"),
        join(yaml_build, "Release", "libyaml.a"),
    }
    local found
    for _, c in ipairs(candidates) do
        if exists(c) then found = c; break end
    end
    assert(found, "Could not locate built static libyaml.a in " .. yaml_build)
    copy_file(found, join(lib_dir, "libyaml.a"))
end

copy_file(join(libyaml_dir, "include", "yaml.h"), join(inc_dir, "yaml.h"))

-- 3) Clone & build argparse statically
local argparse_dir = join(src_dir, "argparse")
if not exists(join(argparse_dir, "argparse.h")) then
    rmdir_rf(argparse_dir)
    run("git clone --depth 1 https://github.com/cofyc/argparse.git " .. quote(argparse_dir))
end

if is_win then
    local obj_path = join(argparse_dir, "argparse.obj")
    local lib_path = join(lib_dir, "argparse.lib")
    run(string.format("cl /nologo /O2 /MD /I%s /c %s /Fo%s",
        quote(argparse_dir), quote(join(argparse_dir, "argparse.c")), quote(obj_path)))
    run(string.format("lib /nologo /OUT:%s %s", quote(lib_path), quote(obj_path)))
else
    local cc = os.getenv("CC") or "cc"
    local obj_path = join(argparse_dir, "argparse.o")
    local lib_path = join(lib_dir, "libargparse.a")
    run(string.format("%s -O2 -fPIC -I%s -c %s -o %s",
        cc, quote(argparse_dir), quote(join(argparse_dir, "argparse.c")), quote(obj_path)))
    run(string.format("ar rcs %s %s", quote(lib_path), quote(obj_path)))
end

copy_file(join(argparse_dir, "argparse.h"), join(inc_dir, "argparse.h"))
local root_argparse = join(root, "argparse")
mkdir_p(root_argparse)
copy_file(join(argparse_dir, "argparse.c"), join(root_argparse, "argparse.c"))
copy_file(join(argparse_dir, "argparse.h"), join(root_argparse, "argparse.h"))
print("Successfully built and staged static LuaJIT + libyaml + argparse into " .. lib_dir)