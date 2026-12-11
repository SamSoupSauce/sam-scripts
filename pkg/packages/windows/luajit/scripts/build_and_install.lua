local sys = require("sys")
local ss_root = sys.ss_root()
local art_dir = sys.join(ss_root, "pkg", "artifacts", ctx.os)
local hdr_dir = sys.join(art_dir, "headers")
local lib_dir = sys.join(art_dir, "libraries")
local bin_dir = sys.join(art_dir, "bin")

sys.mkdir_p(hdr_dir)
sys.mkdir_p(lib_dir)
sys.mkdir_p(bin_dir)

local pkg_name = (ctx and ctx.name) or "luajit"
local pkg_ver  = (ctx and ctx.version) or "2.1"
local src = (ctx and ctx.src_dir)
    or sys.join(ss_root, "pkg", "src", ctx.os, pkg_name .. "-" .. pkg_ver)

local src_sub = sys.join(src, "src")
local make_cmd = (ctx.os == "windows")
    and ('mingw32-make -C "' .. src_sub .. '" BUILDMODE=static')
    or  ('make -C "' .. src .. '" BUILDMODE=static')

local ok = os.execute(make_cmd)
assert(ok == 0 or ok == true, "Failed to build LuaJIT with: " .. make_cmd)

local headers = { "lua.h", "luajit.h", "lauxlib.h", "lualib.h", "luaconf.h" }
for _, h in ipairs(headers) do
    local from = sys.join(src_sub, h)
    local to   = sys.join(hdr_dir, h)
    local f = assert(io.open(from, "rb"), "Missing built header: " .. from)
    local data = f:read("*a")
    f:close()
    local out = assert(io.open(to, "wb"))
    out:write(data)
    out:close()
end

local lib_from = sys.join(src_sub, "libluajit.a")
local lib_to   = sys.join(lib_dir, "libluajit-5.1.a")
local lf = assert(io.open(lib_from, "rb"), "Missing built library: " .. lib_from)
local ldata = lf:read("*a")
lf:close()
local lout = assert(io.open(lib_to, "wb"))
lout:write(ldata)
lout:close()

print("    [luajit] Installed headers and libluajit-5.1.a into " .. art_dir)
