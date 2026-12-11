-- pkg.lua — Unified `ss pkg` package, native SDK, compiler flag, and wrapper manager
local ffi      = require("ffi")
local sys      = require("sys")
local json     = require("json")
local argparse = require("argparse")

local M = {}

local function detect_os()
    local raw = ffi.os:lower()
    if raw == "windows" then
        return "windows"
    elseif raw == "linux" then
        if sys.is_dir("/data/data/com.termux") or sys.getenv("ANDROID_ROOT") then
            return "android"
        end
        return "linux"
    elseif raw == "osx" then
        return "osx"
    end
    return raw
end

local function normalize_os(val)
    if not val or val == "" then
        return detect_os()
    end
    local v = val:lower():gsub("%-c$", "")
    if v == "win" or v == "win32" or v == "win64" then
        return "windows"
    end
    if v == "macos" or v == "darwin" then
        return "osx"
    end
    return v
end

local function read_json_file(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return json.decode(text)
end

local function write_json_file(path, tbl)
    local parent = path:match("^(.*)[/\\][^/\\]+$")
    if parent then
        sys.mkdir_p(parent)
    end
    local f = assert(io.open(path, "wb"))
    f:write(json.encode(tbl, 0) .. "\n")
    f:close()
end

local function parse_spec(spec)
    local name, ver = spec:match("^([^:]+):?(.*)$")
    if ver == "" then
        ver = nil
    end
    return name, ver
end

local function resolve_package(pkgs_dir, spec)
    local name, req_ver = parse_spec(spec)
    assert(name and name ~= "", "Invalid package spec: " .. tostring(spec))

    local pkg_dir = sys.join(pkgs_dir, name)
    local pkg_json_path = sys.join(pkg_dir, "package.json")
    local common = read_json_file(pkg_json_path)
    assert(common, "Package '" .. name .. "' not found at " .. pkg_json_path)

    local ver = req_ver or common.default_version
    assert(ver and ver ~= "", "No version specified for '" .. name .. "' and no default_version set")

    local ver_json_path = sys.join(pkg_dir, ver .. ".json")
    local ver_cfg = read_json_file(ver_json_path) or {}

    local cflags, ldflags = {}, {}
    for _, f in ipairs(common.cflags or {}) do cflags[#cflags + 1] = f end
    for _, f in ipairs(ver_cfg.cflags or {}) do cflags[#cflags + 1] = f end
    for _, f in ipairs(common.ldflags or {}) do ldflags[#ldflags + 1] = f end
    for _, f in ipairs(ver_cfg.ldflags or {}) do ldflags[#ldflags + 1] = f end

    local wrappers = {}
    for k, v in pairs(common.wrappers or {}) do wrappers[k] = v end
    for k, v in pairs(ver_cfg.wrappers or {}) do wrappers[k] = v end

    return {
        name            = common.name or name,
        version         = ver,
        display_version = ver_cfg.display_version or common.display_version or (name .. " " .. ver),
        description     = common.description or "",
        repo            = ver_cfg.repo or common.repo,
        branch          = ver_cfg.branch or common.branch or ver,
        cflags          = cflags,
        ldflags         = ldflags,
        build           = ver_cfg.build or common.build,
        artifacts       = ver_cfg.artifacts or common.artifacts,
        install         = ver_cfg.install or common.install,
        wrappers        = wrappers,
        pkg_dir         = pkg_dir,
        pkg_json_path   = pkg_json_path,
    }
end

local function expand_vars(str, vars)
    return (str:gsub("%${([%w_]+)}", function(k)
        return vars[k] ~= nil and tostring(vars[k]) or ("${" .. k .. "}")
    end))
end

local function match_glob(filename, pattern)
    local rx = "^" .. pattern:gsub("([%^%$%(%)%%%.%[%]%+%-])", "%%%1"):gsub("%*", ".*"):gsub("%?", ".") .. "$"
    return filename:match(rx) ~= nil
end

local function copy_matching_recursive(src_dir, dst_dir, patterns, preserve_tree, rel_prefix)
    rel_prefix = rel_prefix or ""
    for _, ent in ipairs(sys.listdir(src_dir)) do
        if ent.name ~= "CMakeFiles" and ent.name ~= ".git" then
            local full_s = sys.join(src_dir, ent.name)
            local next_rel = rel_prefix == "" and ent.name or sys.join(rel_prefix, ent.name)
            if ent.is_dir then
                copy_matching_recursive(full_s, dst_dir, patterns, preserve_tree, next_rel)
            else
                local matched = false
                for _, pat in ipairs(patterns) do
                    if match_glob(ent.name, pat) then
                        matched = true
                        break
                    end
                end
                if matched then
                    local target = preserve_tree and sys.join(dst_dir, next_rel) or sys.join(dst_dir, ent.name)
                    sys.copy_file(full_s, target)
                end
            end
        end
    end
end

local function apply_artifact_rules(rules, src_root, dst_root, preserve_tree)
    if not rules then
        return
    end
    sys.mkdir_p(dst_root)
    for _, rule in ipairs(rules) do
        local src_path = sys.join(src_root, rule.from)
        assert(sys.exists(src_path), "Artifact source not found: " .. src_path)
        if sys.is_file(src_path) then
            local target_name = rule.to or src_path:match("([^/\\]+)$")
            sys.copy_file(src_path, sys.join(dst_root, target_name))
        else
            local target_base = (rule.to and rule.to ~= ".") and sys.join(dst_root, rule.to) or dst_root
            sys.mkdir_p(target_base)
            local patterns = rule.include or { "*" }
            copy_matching_recursive(src_path, target_base, patterns, preserve_tree, "")
        end
    end
end

local function confirm_script(rel_path, full_path, auto_yes, io_hooks)
    local emit = (io_hooks and io_hooks.print) or print
    if auto_yes then
        emit("    [--yes] Auto-approved script: " .. rel_path)
        return true
    end
    emit("\n    Package requests to execute Lua install script:")
    emit("      Script : " .. rel_path)
    emit("      Path   : " .. full_path)
    while true do
        local ans
        if io_hooks and io_hooks.prompt then
            ans = io_hooks.prompt("    Execute this script? [y/N/v(iew)]: ")
        else
            io.write("    Execute this script? [y/N/v(iew)]: ")
            io.flush()
            ans = io.read("*l")
        end
        if not ans or ans == "" then
            return false
        end
        ans = ans:match("^%s*(.-)%s*$"):lower()
        if ans == "y" or ans == "yes" then
            return true
        elseif ans == "n" or ans == "no" then
            return false
        elseif ans == "v" or ans == "view" then
            emit("    --- Begin " .. rel_path .. " ---")
            local f = io.open(full_path, "r")
            if f then
                for line in f:lines() do
                    emit("    | " .. line)
                end
                f:close()
            end
            emit("    --- End " .. rel_path .. " ---")
        else
            emit("    Please enter 'y' (yes), 'n' (no), or 'v' (view).")
        end
    end
end

local function run_lua_hook(script_path, ctx)
    assert(script_path:match("%.lua$"), "Installer scripts must be .lua files (got: " .. script_path .. ")")
    local chunk, err = loadfile(script_path)
    assert(chunk, "Failed to load installer script " .. script_path .. ": " .. tostring(err))
    local env = setmetatable({ ctx = ctx }, { __index = _G })
    setfenv(chunk, env)
    chunk()
end

local function sync_repo_manifests(script_dir, ss_root, target_os, pkgs_dir)
    local candidates = { script_dir, sys.getcwd() }
    for _, root in ipairs(candidates) do
        if root and sys.abspath(root) ~= sys.abspath(ss_root) then
            -- OS-specific manifests: pkg/packages/<os>/<name>
            local repo_os = sys.join(root, "pkg", "packages", target_os)
            if sys.is_dir(repo_os) and sys.abspath(repo_os) ~= sys.abspath(pkgs_dir) then
                sys.copy_tree(repo_os, pkgs_dir)
            end
            -- Cross-OS flat manifests: pkg/packages/<name>
            local repo_flat = sys.join(root, "pkg", "packages")
            if sys.is_dir(repo_flat) then
                for _, ent in ipairs(sys.listdir(repo_flat)) do
                    if ent.is_dir and sys.is_file(sys.join(repo_flat, ent.name, "package.json")) then
                        local dst = sys.join(pkgs_dir, ent.name)
                        if sys.abspath(sys.join(repo_flat, ent.name)) ~= sys.abspath(dst) then
                            sys.copy_tree(sys.join(repo_flat, ent.name), dst)
                        end
                    end
                end
            end
        end
    end
end

local function find_local_self_checkout(script_dir, ss_root)
    for _, root in ipairs({ sys.getcwd(), script_dir }) do
        if root and sys.is_file(sys.join(root, "ss.lua")) and sys.abspath(root) ~= sys.abspath(ss_root) then
            return root
        end
    end
    return nil
end

function M.run(script_dir, raw_args, io_hooks)
    local has_help = false
    for _, a in ipairs(raw_args or {}) do
        if a == "-h" or a == "--help" then has_help = true; break end
    end
    if has_help and not io_hooks then
        -- Client invocation with --help: allow argparse help output
        argparse.parse({
            prog = "ss pkg",
            description = "Unified package, native C/C++ SDK, compiler flag, and wrapper manager.",
            usage = {
                "ss pkg <action> [args...] [options]",
                "ss pkg install <name[:ver]> [--os <os>] [--yes|-y]",
                "ss pkg use <name[:ver]> [--headers] [--libraries] [--ldflags] [--bin] [--resolve]",
                "ss pkg wrapper <name[:ver]> <language> [--os <os>]",
                "ss pkg <list|info|remove|bootstrap> [name[:ver]] [--os <os>]",
            },
            options = {
                { short = "o", long = "os",        type = "string",  help = "Target OS (windows, linux, android, osx); auto-detected if omitted" },
                { short = "y", long = "yes",       type = "boolean", help = "Skip confirmation prompts before running .lua install scripts" },
                { short = "I", long = "headers",   type = "boolean", help = "Emit -I<headers_dir> compiler flag (use)" },
                { short = "L", long = "libraries", type = "boolean", help = "Emit -L<libraries_dir> linker flag (use)" },
                { short = "l", long = "ldflags",   type = "boolean", help = "Emit library link flags -l... (use)" },
                { short = "b", long = "bin",       type = "boolean", help = "Emit <bin_dir> path (use)" },
                { short = "r", long = "resolve",   type = "boolean", help = "Expand ~ to full absolute path (use)" },
            },
        }, raw_args)
        return
    elseif has_help and io_hooks then
        io_hooks.print("Usage: ss pkg <action> [args...] [--os <os>] [--yes|-y]")
        io_hooks.print("Actions: install, use, wrapper, list, info, remove, bootstrap, help")
        return
    end

    local opts, pos = argparse.parse({
        prog = "ss pkg",
        description = "Unified package, native C/C++ SDK, compiler flag, and wrapper manager.",
        usage = {
            "ss pkg <action> [args...] [options]",
            "ss pkg install <name[:ver]> [--os <os>] [--yes|-y]",
            "ss pkg use <name[:ver]> [--headers] [--libraries] [--ldflags] [--bin] [--resolve]",
            "ss pkg wrapper <name[:ver]> <language> [--os <os>]",
            "ss pkg <list|info|remove|bootstrap> [name[:ver]] [--os <os>]",
        },
        epilog = table.concat({
            "Actions:",
            "  install <name[:ver]>    Build/install a package or native C/C++ library",
            "  use <name[:ver]>        Show package info or emit compiler/linker flags",
            "  wrapper <name[:ver]> <lang>  Print full path to <name>'s <lang> wrapper directory",
            "  list                    List available and installed packages for --os",
            "  info <name[:ver]>       Show manifest metadata and .lua install hooks",
            "  remove <name>           Remove package artifacts and install receipt",
            "  bootstrap               Initialize ~/.ss/pkg directory tree for --os",
        }, "\n"),
        options = {
            { short = "o", long = "os",        type = "string",  help = "Target OS (windows, linux, android, osx); auto-detected if omitted" },
            { short = "y", long = "yes",       type = "boolean", help = "Skip confirmation prompts before running .lua install scripts" },
            { short = "I", long = "headers",   type = "boolean", help = "Emit -I<headers_dir> compiler flag (use)" },
            { short = "L", long = "libraries", type = "boolean", help = "Emit -L<libraries_dir> linker flag (use)" },
            { short = "l", long = "ldflags",   type = "boolean", help = "Emit library link flags -l... (use)" },
            { short = "b", long = "bin",       type = "boolean", help = "Emit <bin_dir> path (use)" },
            { short = "r", long = "resolve",   type = "boolean", help = "Expand ~ to full absolute path (use)" },
        },
    }, raw_args)

    local target_os = normalize_os(opts.os)
    local action = pos[1]
    if not action or action == "help" or has_help then
        print("Usage: ss pkg <action> [args...] [--os <os>] [--yes|-y]")
        print("Unified package, native C/C++ SDK, compiler flag, and wrapper manager.")
        print("")
        print("Actions:")
        print("  install <name[:ver]>         Build/install a package or native C/C++ library")
        print("  use <name[:ver]>             Show package info or emit compiler/linker flags")
        print("  wrapper <name[:ver]> <lang>  Print full path to <name>'s <lang> wrapper directory")
        print("  list                         List available and installed packages for --os")
        print("  info <name[:ver]>            Show manifest metadata and .lua install hooks")
        print("  remove <name>                Remove package artifacts and install receipt")
        print("  bootstrap                    Initialize ~/.ss/pkg directory tree for --os")
        return
    end

    local ss_root       = sys.ss_root()
    local pkg_root      = sys.join(ss_root, "pkg")
    local pkgs_dir      = sys.join(pkg_root, "packages", target_os)
    local installed_dir = sys.join(pkg_root, "installed")
    local artifacts_dir = sys.join(pkg_root, "artifacts", target_os)
    local src_cache_dir = sys.join(pkg_root, "src", target_os)

    for _, d in ipairs({ pkgs_dir, installed_dir, artifacts_dir, src_cache_dir }) do
        sys.mkdir_p(d)
    end

    sync_repo_manifests(script_dir, ss_root, target_os, pkgs_dir)

    if action == "bootstrap" then
        for _, sub in ipairs({ "headers", "libraries", "bin", "wrappers" }) do
            sys.mkdir_p(sys.join(artifacts_dir, sub))
        end
        print(string.format("[ss pkg] Bootstrapped %s layout at %s", target_os, artifacts_dir))
        return
    end

    if action == "list" then
        print(string.format("[ss pkg] Packages for --os %s (%s):", target_os, pkgs_dir))
        local found = 0
        for _, ent in ipairs(sys.listdir(pkgs_dir)) do
            if ent.is_dir then
                local meta = read_json_file(sys.join(pkgs_dir, ent.name, "package.json"))
                if meta then
                    found = found + 1
                    local inst = read_json_file(sys.join(installed_dir, ent.name .. ".json"))
                    local status = inst and ("[installed: " .. tostring(inst.version) .. "]") or "[not installed]"
                    print(string.format("  %-14s default=%-8s %-20s %s",
                        ent.name, tostring(meta.default_version or "-"), status, tostring(meta.description or "")))
                end
            end
        end
        if found == 0 then
            print("  (none)")
        end
        return
    end

    if action == "info" then
        assert(pos[2], "Usage: ss pkg info <name[:version]> [--os <os>]")
        local pkg = resolve_package(pkgs_dir, pos[2])
        print(string.format("[ss pkg] %s:%s (os=%s)", pkg.name, pkg.version, target_os))
        print("  Display Name : " .. pkg.display_version)
        print("  Description  : " .. pkg.description)
        if pkg.repo then
            print("  Repository   : " .. pkg.repo .. " (branch: " .. pkg.branch .. ")")
        end
        print("  Manifest     : " .. pkg.pkg_json_path)
        if #pkg.ldflags > 0 then
            print("  LDFlags      : " .. table.concat(pkg.ldflags, " "))
        end
        if pkg.install and pkg.install.scripts then
            print("  Lua Hooks    :")
            for _, s in ipairs(pkg.install.scripts) do
                print("    - " .. s)
            end
        end
        return
    end

    if action == "use" then
        assert(pos[2], "Usage: ss pkg use <name[:version]> [--headers] [--libraries] [--ldflags] [--bin] [--resolve] [--os <os>]")
        local pkg = resolve_package(pkgs_dir, pos[2])
        local any_flag = opts.headers or opts.libraries or opts.ldflags or opts.bin
        local base_prefix = opts.resolve
            and artifacts_dir:gsub("\\", "/")
            or ("~/.ss/pkg/artifacts/" .. target_os)

        if not any_flag then
            local inst = read_json_file(sys.join(installed_dir, pkg.name .. ".json"))
            print(string.format("[ss pkg] Package Info: %s:%s (os=%s)", pkg.name, pkg.version, target_os))
            print("  Display Name  : " .. pkg.display_version)
            print("  Status        : " .. (inst and "INSTALLED" or ("NOT INSTALLED (run: ss pkg install " .. pkg.name .. ":" .. pkg.version .. " --os " .. target_os .. ")")))
            print("  Headers (-I)  : -I" .. base_prefix .. "/headers/" .. pkg.name .. "/" .. pkg.version)
            print("  Libraries (-L): -L" .. base_prefix .. "/libraries/" .. pkg.name .. "/" .. pkg.version .. "/")
            print("  LDFlags (-l)  : " .. table.concat(pkg.ldflags, " "))
            print("  Binaries      : " .. base_prefix .. "/bin/" .. pkg.name .. "/" .. pkg.version)
            return
        end

        local tokens = {}
        if opts.headers then
            tokens[#tokens + 1] = "-I" .. base_prefix .. "/headers/" .. pkg.name .. "/" .. pkg.version
        end
        if opts.libraries then
            tokens[#tokens + 1] = "-L" .. base_prefix .. "/libraries/" .. pkg.name .. "/" .. pkg.version .. "/"
        end
        if opts.ldflags then
            for _, f in ipairs(pkg.ldflags) do
                if f and f ~= "" then
                    tokens[#tokens + 1] = f
                end
            end
        end
        if opts.bin then
            tokens[#tokens + 1] = base_prefix .. "/bin/" .. pkg.name .. "/" .. pkg.version
        end
        print(table.concat(tokens, " "))
        return
    end

    if action == "wrapper" then
        assert(pos[2] and pos[3], "Usage: ss pkg wrapper <library[:version]> <language> [--os <os>]")
        local pkg = resolve_package(pkgs_dir, pos[2])
        local lang = pos[3]:lower()

        local pkg_wrap_src = sys.join(pkg.pkg_dir, "wrappers")
        local pkg_wrap_dst = sys.join(artifacts_dir, "wrappers", pkg.name, pkg.version)
        if sys.is_dir(pkg_wrap_src) then
            sys.copy_tree(pkg_wrap_src, pkg_wrap_dst)
        end

        local target_dir
        if pkg.wrappers[lang] then
            local rel = pkg.wrappers[lang]
            target_dir = (rel:match("^/") or rel:match("^%a:[\\/]")) and rel or sys.join(artifacts_dir, rel)
        else
            target_dir = sys.join(pkg_wrap_dst, lang)
        end

        assert(sys.is_dir(target_dir),
            string.format("No '%s' wrapper found for %s:%s (os=%s) at: %s", lang, pkg.name, pkg.version, target_os, target_dir))
        print(sys.abspath(target_dir))
        return
    end

    if action == "install" then
        assert(pos[2], "Usage: ss pkg install <name[:version]> [--os <os>] [--yes|-y]")
        local pkg = resolve_package(pkgs_dir, pos[2])
        print(string.format("[ss pkg] ==> Installing %s:%s (%s) for --os %s",
            pkg.name, pkg.version, pkg.display_version, target_os))

        local hdr_out = sys.join(artifacts_dir, "headers",   pkg.name, pkg.version)
        local lib_out = sys.join(artifacts_dir, "libraries", pkg.name, pkg.version)
        local bin_out = sys.join(artifacts_dir, "bin",       pkg.name, pkg.version)
        local src_dir = sys.join(src_cache_dir, pkg.name .. "-" .. pkg.version)

        local local_self = (pkg.name == "ss") and find_local_self_checkout(script_dir, ss_root) or nil
        local source_root
        if local_self then
            source_root = local_self
            print("    Source   : Local checkout (" .. source_root .. ")")
        elseif pkg.repo and pkg.repo ~= "" then
            sys.setenv("GIT_TERMINAL_PROMPT", "0")
            if not sys.is_dir(src_dir) then
                print("    Cloning " .. pkg.repo .. " (branch/tag: " .. pkg.branch .. ")...")
                local rc = sys.exec(string.format(
                    'git -c core.askPass= clone --progress --depth 1 --branch "%s" "%s" "%s"',
                    pkg.branch, pkg.repo, src_dir))
                assert(rc == 0, "git clone failed for " .. pkg.repo)
            else
                print("    Updating source in " .. src_dir .. "...")
                local rc = sys.exec(string.format(
                    'git -c core.askPass= -C "%s" fetch --progress --depth 1 origin "%s" && git -C "%s" checkout FETCH_HEAD',
                    src_dir, pkg.branch, src_dir))
                assert(rc == 0, "git fetch failed for " .. pkg.repo)
            end
            source_root = src_dir
        else
            source_root = pkg.pkg_dir
        end

        if pkg.build and pkg.build.commands then
            for _, d in ipairs({ hdr_out, lib_out, bin_out }) do
                sys.rm_rf(d)
                sys.mkdir_p(d)
            end

            if target_os == "windows" and sys.is_dir("C:\\msys64\\ucrt64\\bin") then
                local cur_path = sys.getenv("PATH") or ""
                if not cur_path:find("C:\\msys64\\ucrt64\\bin", 1, true) then
                    sys.setenv("PATH", "C:\\msys64\\ucrt64\\bin;" .. cur_path)
                end
            end

            local vars = {
                jobs          = tostring(sys.getenv("NUMBER_OF_PROCESSORS") or "4"),
                name          = pkg.name,
                version       = pkg.version,
                os            = target_os,
                prefix        = artifacts_dir:gsub("\\", "/"),
                src_dir       = source_root:gsub("\\", "/"),
                headers_dir   = hdr_out:gsub("\\", "/"),
                libraries_dir = lib_out:gsub("\\", "/"),
                bin_dir       = bin_out:gsub("\\", "/"),
            }

            local work_dir = pkg.build.working_dir and sys.join(source_root, pkg.build.working_dir) or source_root
            for _, raw_cmd in ipairs(pkg.build.commands) do
                local cmd = expand_vars(raw_cmd, vars)
                print("    > " .. cmd)
                local rc = sys.exec(cmd, work_dir)
                assert(rc == 0, "Build command failed (exit " .. tostring(rc) .. "): " .. cmd)
            end

            if pkg.artifacts then
                apply_artifact_rules(pkg.artifacts.headers,   source_root, hdr_out, true)
                apply_artifact_rules(pkg.artifacts.libraries, source_root, lib_out, false)
                apply_artifact_rules(pkg.artifacts.bin,       source_root, bin_out, false)
            end
        end

        local target_root = ss_root
        if pkg.install and pkg.install.target_dir then
            local t = pkg.install.target_dir
            if t == "~" then
                target_root = sys.home_dir()
            elseif t:match("^~[/\\]") then
                target_root = sys.join(sys.home_dir(), t:sub(3))
            else
                target_root = t
            end
        end

        if pkg.install and pkg.install.copy then
            sys.mkdir_p(target_root)
            for _, rule in ipairs(pkg.install.copy) do
                local s = sys.join(source_root, rule.from)
                local d = sys.join(target_root, rule.to or rule.from)
                assert(sys.exists(s), "Install source item not found: " .. s)
                if sys.abspath(s) ~= sys.abspath(d) then
                    sys.copy_tree(s, d)
                    print("    Installed: " .. rule.from .. " -> " .. d)
                end
            end
        end

        local ran_scripts, skipped_scripts = {}, {}
        if pkg.install and pkg.install.scripts then
            for _, rel in ipairs(pkg.install.scripts) do
                local cand_pkg = sys.join(pkg.pkg_dir, rel)
                local cand_src = sys.join(source_root, rel)
                local script_path = sys.is_file(cand_pkg) and cand_pkg or (sys.is_file(cand_src) and cand_src or nil)
                assert(script_path, "Listed install script not found: " .. rel)

                if confirm_script(rel, script_path, opts.yes, io_hooks) then
                    print("    Running " .. rel .. " ...")
                    run_lua_hook(script_path, {
                        os          = target_os,
                        ss_root     = ss_root,
                        source_root = source_root,
                        target_root = target_root,
                        pkg         = pkg,
                    })
                    ran_scripts[#ran_scripts + 1] = rel
                else
                    print("    Skipped " .. rel)
                    skipped_scripts[#skipped_scripts + 1] = rel
                end
            end
        end

        write_json_file(sys.join(installed_dir, pkg.name .. ".json"), {
            name             = pkg.name,
            version          = pkg.version,
            os               = target_os,
            display_version  = pkg.display_version,
            executed_scripts = ran_scripts,
            skipped_scripts  = skipped_scripts,
        })

        print(string.format("    [PASS] Installed %s:%s (os=%s, %d scripts ran, %d skipped)",
            pkg.name, pkg.version, target_os, #ran_scripts, #skipped_scripts))
        return
    end

    if action == "remove" then
        assert(pos[2], "Usage: ss pkg remove <name> [--os <os>]")
        local name = parse_spec(pos[2])
        local receipt = sys.join(installed_dir, name .. ".json")
        assert(sys.is_file(receipt), "Package '" .. name .. "' is not installed for --os " .. target_os)
        sys.rm_rf(receipt)
        for _, sub in ipairs({ "headers", "libraries", "bin", "wrappers" }) do
            sys.rm_rf(sys.join(artifacts_dir, sub, name))
        end
        print(string.format("    [PASS] Removed %s (os=%s)", name, target_os))
        return
    end

    error("Unknown 'ss pkg' action: " .. tostring(action))
end

return M