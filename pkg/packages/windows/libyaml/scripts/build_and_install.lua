local sys = require("sys")
local ss_root = sys.ss_root()
local art_dir = sys.join(ss_root, "pkg", "artifacts", ctx.os)
local hdr_dir = sys.join(art_dir, "headers")
local lib_dir = sys.join(art_dir, "libraries")

sys.mkdir_p(hdr_dir)
sys.mkdir_p(lib_dir)

local src = (ctx and ctx.src_dir)
    or sys.join(ss_root, "pkg", "src", ctx.os, "libyaml-0.2.5")
local src_dir = sys.join(src, "src")
local inc_dir = sys.join(src, "include")

-- Generate minimal config.h for static build
local cfg = assert(io.open(sys.join(src_dir, "config.h"), "wb"))
cfg:write([[
#define YAML_VERSION_MAJOR 0
#define YAML_VERSION_MINOR 2
#define YAML_VERSION_PATCH 5
#define YAML_VERSION_STRING "0.2.5"
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
]])
cfg:close()

-- Compile all libyaml C sources and archive into libyaml.a
local c_files = { "api.c", "dumper.c", "emitter.c", "loader.c", "parser.c", "reader.c", "scanner.c", "writer.c" }
local objs = {}
for _, f in ipairs(c_files) do
    local c_path = sys.join(src_dir, f)
    local o_path = sys.join(src_dir, f .. ".o")
    objs[#objs + 1] = '"' .. o_path .. '"'
    local cmd = string.format('gcc -O2 -DYAML_DECLARE_STATIC -DHAVE_CONFIG_H -I"%s" -I"%s" -c "%s" -o "%s"',
        inc_dir, src_dir, c_path, o_path)
    local ok = os.execute(cmd)
    assert(ok == 0 or ok == true, "Failed compiling " .. f)
end

local lib_out = sys.join(lib_dir, "libyaml.a")
local ar_cmd = string.format('ar rcs "%s" %s', lib_out, table.concat(objs, " "))
local ar_ok = os.execute(ar_cmd)
assert(ar_ok == 0 or ar_ok == true, "Failed archiving libyaml.a")

-- Copy yaml.h to artifacts/headers
local hf = assert(io.open(sys.join(inc_dir, "yaml.h"), "rb"))
local hdata = hf:read("*a")
hf:close()
local hout = assert(io.open(sys.join(hdr_dir, "yaml.h"), "wb"))
hout:write(hdata)
hout:close()

print("    [libyaml] Installed yaml.h and libyaml.a into " .. art_dir)
