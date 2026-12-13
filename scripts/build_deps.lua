-- scripts/build_deps.lua
-- Downloads pinned LuaJIT, libyaml, and argparse release tar.gz archives via curl,
-- compiles static libraries, and stages them into pkg/artifacts/<os>/{libraries,headers}
-- for CMake static linking.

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

local function env_or(name, default)
    local v = os.getenv(name)
    if v and v ~= "" then return v end
    return default
end

local function download_and_extract_tar_gz(url, tarball_path, dest_dir, marker_file)
    if exists(marker_file) then
        return
    end
    rmdir_rf(dest_dir)
    mkdir_p(dest_dir)
    run(string.format("curl -fsSL --retry 3 --retry-delay 2 %s -o %s", quote(url), quote(tarball_path)))
    run(string.format("tar -xzf %s -C %s --strip-components=1", quote(tarball_path), quote(dest_dir)))
    assert(exists(marker_file), "Expected extracted marker file missing: " .. marker_file)
end

local root    = resolve_root()
local os_name = detect_os()
local src_dir = join(root, "pkg", "src", os_name)
local dl_dir  = env_or("SS_DL_CACHE_DIR", join(root, "pkg", "src", os_name, "_downloads"))
local art_dir = join(root, "pkg", "artifacts", os_name)
local inc_dir = join(art_dir, "headers")
local lib_dir = join(art_dir, "libraries")

mkdir_p(src_dir)
mkdir_p(dl_dir)
mkdir_p(inc_dir)
mkdir_p(lib_dir)

-- Pinned release URLs (override via environment variables if desired)
local luajit_ver   = env_or("SS_LUAJIT_VERSION", "v2.1.1741730670")
local luajit_url   = env_or("SS_LUAJIT_URL",
    string.format("https://github.com/LuaJIT/LuaJIT/archive/refs/tags/%s.tar.gz", luajit_ver))

local libyaml_ver  = env_or("SS_LIBYAML_VERSION", "0.2.5")
local libyaml_url  = env_or("SS_LIBYAML_URL",
    string.format("https://github.com/yaml/libyaml/releases/download/%s/yaml-%s.tar.gz", libyaml_ver, libyaml_ver))

local argparse_ver = env_or("SS_ARGPARSE_VERSION", "1.1.0")
local argparse_url = env_or("SS_ARGPARSE_URL",
    string.format("https://github.com/mpeterv/argparse/archive/refs/tags/%s.tar.gz", argparse_ver))

-- 1) Download & build LuaJIT statically
local luajit_dir = join(src_dir, "LuaJIT")
local luajit_tar = join(dl_dir, string.format("luajit-%s.tar.gz", luajit_ver))
download_and_extract_tar_gz(luajit_url, luajit_tar, luajit_dir, join(luajit_dir, "src", "luajit.h"))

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

-- 2) Download & build libyaml statically
local libyaml_dir = join(src_dir, "libyaml")
local libyaml_tar = join(dl_dir, string.format("yaml-%s.tar.gz", libyaml_ver))
download_and_extract_tar_gz(libyaml_url, libyaml_tar, libyaml_dir, join(libyaml_dir, "CMakeLists.txt"))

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

-- 3) Download & build argparse statically
local argparse_dir = join(src_dir, "argparse")
local argparse_tar = join(dl_dir, string.format("argparse-%s.tar.gz", argparse_ver))
download_and_extract_tar_gz(argparse_url, argparse_tar, argparse_dir, join(argparse_dir, "argparse.h"))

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