-- ss.lua — Sam Scripts top-level CLI entrypoint

local _ss_home = os.getenv("HOME") or os.getenv("USERPROFILE") or "."
local _ss_lua = _ss_home .. "/.ss/lua"
package.path = table.concat({
  _ss_lua .. "/?.lua",
  _ss_lua .. "/?/init.lua",
  _ss_lua .. "/core/?.lua",
  _ss_lua .. "/core/?/init.lua",
  package.path
}, ";")

local script_dir = (arg and arg[0] and arg[0]:match("^(.*)[/\\][^/\\]+$")) or (_ss_home .. "/.ss")
package.path = script_dir .. "/lua/?.lua;"
            .. script_dir .. "/lua/core/?.lua;"
            .. script_dir .. "/?.lua;"
            .. package.path

local sys      = require("sys")
local argparse = require("argparse")

local ss_root = sys.ss_root()
package.path = sys.join(ss_root, "lua", "?.lua") .. ";"
            .. sys.join(ss_root, "lua", "core", "?.lua") .. ";"
            .. sys.join(ss_root, "?.lua") .. ";"
            .. package.path

local raw_args = {}
for i = 1, #(arg or {}) do
    raw_args[#raw_args + 1] = arg[i]
end

if raw_args[1] == "--daemon" then
    local daemon = require("daemon")
    local ok, err = xpcall(function()
        daemon.serve(script_dir)
    end, debug.traceback)
    if not ok then
        local log_f = io.open(sys.join(ss_root, "daemon.log"), "ab")
        if log_f then
            log_f:write(os.date("!%Y-%m-%dT%H:%M:%SZ ") .. tostring(err) .. "\n")
            log_f:close()
        end
        io.stderr:write("ss daemon error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    os.exit(0)
end

if raw_args[1] == "--exec" and raw_args[2] then
    local target = raw_args[2]
    local script_arg = { [0] = target }
    for i = 3, #raw_args do
        script_arg[#script_arg + 1] = raw_args[i]
    end
    _G.arg = script_arg
    assert(loadfile(target))()
    os.exit(0)
end

local subcmd = nil
local sub_args = {}
for i = 1, #raw_args do
    if not subcmd and raw_args[i]:sub(1, 1) ~= "-" then
        subcmd = raw_args[i]
    elseif subcmd then
        sub_args[#sub_args + 1] = raw_args[i]
    end
end


local has_help = false
local named_subcmd = nil
for i = 1, #raw_args do
    local a = raw_args[i]
    if a == "--help" or a == "-h" then
        has_help = true
    elseif a:sub(1, 1) ~= "-" and not named_subcmd then
        named_subcmd = a
    end
end
if has_help and named_subcmd == "pkg" then
    local ok, err = xpcall(function()
        local pkg = require("pkg")
        if type(pkg.print_help) == "function" then
            pkg.print_help()
        elseif type(pkg.run_command) == "function" then
            pkg.run_command({ "help" })
        end
    end, debug.traceback)
    if not ok then
        io.stderr:write("ss pkg error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    os.exit(0)
end

if not subcmd then
    argparse.parse({
        prog = "ss",
        description = "Sam Scripts (ss) cross-platform CLI powered by LuaJIT + single-instance daemon.",
        usage = {
            "ss <subcommand> [args...]",
            "ss chat [prompt] [-m <model>] [-u <url>] [-s <session>] [--os <os>]",
            "ss pkg <action> [args...] [--os <os>] [--yes|-y]",
            "ss web [--no-open] [-s <session>]",
            "ss daemon <status|start|stop|restart>",
        },
        epilog = "Available subcommands:\n"
              .. "  chat    Thin TUI/CLI client connected to the persistent ss daemon\n"
              .. "  pkg     Unified package, native C/C++ SDK, flag, and wrapper manager\n"
              .. "  web     Open the daemon plain HTML/JS Web UI in your browser\n"
              .. "  daemon  Manage the background ss daemon lifecycle",
        options = {},
    }, raw_args)
    os.exit(0)
end

if subcmd == "daemon" then
    local daemon = require("daemon")
    local ok, err = xpcall(function()
        daemon.cli(script_dir, sub_args)
    end, debug.traceback)
    if not ok then
        io.stderr:write("ss daemon error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
elseif subcmd == "pkg" then
    local ok, err = xpcall(function()
        local pkg = require("pkg")
        if type(pkg.run_command) == "function" then
            local rc = pkg.run_command(sub_args)
            if type(rc) == "number" and rc ~= 0 then os.exit(rc) end
            return
        end
        local daemon = require("daemon")
        daemon.pkg_client(script_dir, sub_args)
    end, debug.traceback)
    if not ok then
        io.stderr:write("ss pkg error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
elseif subcmd == "web" then
    local daemon = require("daemon")
    local ok, err = xpcall(function()
        daemon.web_client(script_dir, sub_args)
    end, debug.traceback)
    if not ok then
        io.stderr:write("ss web error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
elseif subcmd == "chat" then
    local chat = require("chat")
    local ok, err = xpcall(function()
        chat.run(script_dir, sub_args)
    end, debug.traceback)
    if not ok then
        io.stderr:write("ss chat error: " .. tostring(err) .. "\n")
        os.exit(1)
    end
else
    io.stderr:write("ss: unknown subcommand '" .. tostring(subcmd) .. "'. Run 'ss --help'.\n")
    os.exit(1)
end
