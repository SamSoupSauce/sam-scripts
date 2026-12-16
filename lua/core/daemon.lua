-- lib/daemon.lua — Single-instance HTTP/SSE background daemon & thin clients for `ss`
local sys         = require("sys")
local json        = require("json")
local ipc         = require("ipc")
local net         = require("net")
local argparse    = require("argparse")
local http_client = require("http_client")
local http_server = require("http_server")

local M = {}

local custom_connector = nil
function M.set_connector(fn)
    custom_connector = fn
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local d = f:read("*a")
    f:close()
    return d
end

local function write_file(path, data)
    local parent = path:match("^(.*)[/\\][^/\\]+$")
    if parent and parent ~= "" then sys.mkdir_p(parent) end
    local f, err = io.open(path, "wb")
    if not f then return false, err end
    f:write(data)
    f:close()
    return true
end

local function utc_iso()
    return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

local function url_encode(s)
    return tostring(s or ""):gsub("([^%w%-%_%.%~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
end

local function daemon_paths(ss_root)
    return sys.join(ss_root, "daemon.pid"),
           sys.join(ss_root, "daemon.json"),
           sys.join(ss_root, "daemon.token")
end

local function remove_daemon_state_files(ss_root)
    local pid_path, meta_path, token_path = daemon_paths(ss_root)
    os.remove(pid_path)
    os.remove(meta_path)
    os.remove(token_path)
end

function M.read_token(ss_root)
    local _, _, token_path = daemon_paths(ss_root)
    local raw = read_file(token_path)
    if not raw then return nil end
    local tok = raw:match("^%s*(.-)%s*$")
    return (tok ~= "") and tok or nil
end

function M.read_meta(ss_root)
    local pid_path, meta_path = daemon_paths(ss_root)
    local raw_meta = read_file(meta_path)
    local meta = nil
    if raw_meta and raw_meta ~= "" then
        local ok, obj = pcall(json.decode, raw_meta)
        if ok and type(obj) == "table" then meta = obj end
    end
    local pid = meta and tonumber(meta.pid)
    if not pid then
        local raw_pid = read_file(pid_path)
        pid = raw_pid and tonumber(raw_pid:match("(%d+)")) or nil
    end
    if not pid or not ipc.is_pid_alive(pid) then
        return nil, "stale"
    end
    if not meta then
        meta = { pid = pid, host = "127.0.0.1" }
    end
    return meta
end

local function cleanup_stale_files(ss_root, force)
    local pid_path, meta_path, token_path = daemon_paths(ss_root)
    if force then
        os.remove(pid_path)
        os.remove(meta_path)
        os.remove(token_path)
        return
    end
    local meta = M.read_meta(ss_root)
    if not meta then
        os.remove(pid_path)
        os.remove(meta_path)
        os.remove(token_path)
        return
    end
    -- Double-check live reachability & token presence so a zombie/hung PID doesn't block start
    local conn = M.try_connect(ss_root, 250)
    if not conn then
        os.remove(pid_path)
        os.remove(meta_path)
        os.remove(token_path)
    end
end

local function force_kill_pid(pid)
    if not pid or pid <= 0 then return end
    if type(ipc.kill_pid) == "function" then
        pcall(ipc.kill_pid, pid)
        return
    end
    if sys.is_windows then
        os.execute(string.format('taskkill /PID %d /F >nul 2>&1', pid))
    else
        os.execute(string.format('kill -TERM %d >/dev/null 2>&1 || kill -KILL %d >/dev/null 2>&1', pid, pid))
    end
end

function M.try_connect(ss_root, timeout_ms)
    local meta = M.read_meta(ss_root)
    if not meta or not meta.port then
        return nil, "not_running"
    end
    local token = M.read_token(ss_root)
    if not token then
        return nil, "missing_token"
    end
    local host = meta.host or "127.0.0.1"
    local resp, err = http_client.json_request("GET", host, meta.port, "/api/status", token, nil, timeout_ms or 400)
    if not resp or resp.status ~= 200 or not resp.json or resp.json.ok ~= true then
        return nil, err or ("http_" .. tostring(resp and resp.status or 0))
    end
    return {
        host   = host,
        port   = meta.port,
        token  = token,
        pid    = resp.json.pid or meta.pid,
        status = resp.json,
    }, resp.json
end

function M.ensure_running(ss_root, opts)
    opts = opts or {}
    if custom_connector then
        return custom_connector(ss_root, opts)
    end

    local conn, st = M.try_connect(ss_root, 300)
    if conn then
        return conn, st
    end

    -- Double-check and clear any stale .pid, .json, or .token before starting
    cleanup_stale_files(ss_root, true)

    local exe = opts.exe_path or ipc.exe_path()
    assert(exe and exe ~= "", "Unable to determine ss executable path to spawn daemon")
    local ok_sp, sp_err = ipc.spawn_daemon(exe, { "--daemon" })
    assert(ok_sp, "Failed to spawn ss daemon: " .. tostring(sp_err))

    local delays = { 20, 30, 50, 80, 100, 150, 200, 250, 300, 400, 500, 600, 800, 1000 }
    for _, ms in ipairs(delays) do
        ipc.sleep_ms(ms)
        conn, st = M.try_connect(ss_root, 300)
        if conn then
            return conn, st
        end
    end

    -- Retry once if initial spawn never came up cleanly
    cleanup_stale_files(ss_root, true)
    assert(ipc.spawn_daemon(exe, { "--daemon" }))
    for _, ms in ipairs({ 40, 80, 150, 300, 500, 800 }) do
        ipc.sleep_ms(ms)
        conn, st = M.try_connect(ss_root, 300)
        if conn then return conn, st end
    end

    error("Timed out waiting for ss daemon HTTP server on 127.0.0.1")
end

---------------------------------------------------------------------------
-- Daemon Backend Handlers (shared by HTTP server & in-process tests)
---------------------------------------------------------------------------
function M.new_http_handlers(ss_root, script_dir)
    local chat = require("chat")
    local pkg  = require("pkg")

    local sessions = {}
    local default_os = chat.detect_os()

    local function get_session_obj(req)
        req = req or {}
        local sid = (type(req.session_id) == "string" and req.session_id ~= "")
            and req.session_id or "default"
        local sess = sessions[sid]
        if not sess then
            local os_name = (type(req.os) == "string" and req.os ~= "")
                and req.os or default_os
            local cfg = chat.load_config(ss_root, req)
            sess = chat.new_backend_session(ss_root, os_name, cfg, sid)
            sessions[sid] = sess
        else
            if type(req.model) == "string" and req.model ~= "" then
                sess.cfg.model = req.model
            end
            if type(req.base_url) == "string" and req.base_url ~= "" then
                sess.cfg.base_url = req.base_url
            end
            if type(req.os) == "string" and req.os ~= "" then
                sess.os_name = req.os
            end
        end
        return sess
    end

    local function get_installed_packages()
        local out = {}
        local inst_dir = sys.join(ss_root, "pkg", "installed")
        if sys.is_dir(inst_dir) then
            local entries = sys.listdir(inst_dir)
            table.sort(entries, function(a, b) return a.name < b.name end)
            for _, ent in ipairs(entries) do
                if not ent.is_dir and ent.name:match("%.json$") then
                    local raw = read_file(sys.join(inst_dir, ent.name))
                    local ok_j, obj = pcall(json.decode, raw or "")
                    if ok_j and type(obj) == "table" then
                        out[#out + 1] = {
                            name = obj.name or ent.name:gsub("%.json$", ""),
                            version = obj.version or "",
                            os = obj.os or default_os,
                        }
                    else
                        out[#out + 1] = {
                            name = ent.name:gsub("%.json$", ""),
                            version = "",
                            os = default_os,
                        }
                    end
                end
            end
        end
        return out
    end

    local function get_packages_catalog(target_os)
        local os_ns = (type(target_os) == "string" and target_os ~= "") and target_os or default_os
        local pkgs_dir = sys.join(ss_root, "pkg", "packages", os_ns)
        local inst_dir = sys.join(ss_root, "pkg", "installed")
        local out = {}
        if sys.is_dir(pkgs_dir) then
            local entries = sys.listdir(pkgs_dir)
            table.sort(entries, function(a, b) return a.name < b.name end)
            for _, ent in ipairs(entries) do
                if ent.is_dir then
                    local raw_meta = read_file(sys.join(pkgs_dir, ent.name, "package.json"))
                    local ok_m, meta = pcall(json.decode, raw_meta or "")
                    if ok_m and type(meta) == "table" then
                        local receipt_raw = read_file(sys.join(inst_dir, ent.name .. ".json"))
                        local ok_r, rec = pcall(json.decode, receipt_raw or "")
                        local installed = ok_r and type(rec) == "table"
                        local scripts = (type(meta.install) == "table" and type(meta.install.scripts) == "table")
                            and meta.install.scripts or {}
                        out[#out + 1] = {
                            name              = meta.name or ent.name,
                            default_version   = meta.default_version or "",
                            description       = meta.description or "",
                            os                = os_ns,
                            installed         = installed,
                            installed_version = installed and tostring(rec.version or "") or "",
                            scripts           = scripts,
                        }
                    end
                end
            end
        end
        return out, os_ns
    end

    local function get_available_tools(os_name)
        local names = {}
        if type(chat.discover_tools) == "function" then
            local ok_t, _, schemas = pcall(chat.discover_tools, ss_root, os_name or default_os)
            if ok_t and type(schemas) == "table" then
                for _, s in ipairs(schemas) do
                    if s["function"] and s["function"].name then
                        names[#names + 1] = s["function"].name
                    end
                end
            end
        end
        return names
    end

    local function append_transcript(sess, line)
        if line and line ~= "" then
            sess.transcript[#sess.transcript + 1] = line
            while #sess.transcript > 2000 do
                table.remove(sess.transcript, 1)
            end
        end
    end

    local function make_sse_ui(sess, emit)
        return {
            is_tui = true,
            on_token = function(tok)
                local last = sess.transcript[#sess.transcript]
                if last and last:sub(1, 12) == "[assistant] " then
                    sess.transcript[#sess.transcript] = last .. tok
                else
                    append_transcript(sess, "[assistant] " .. tok)
                end
                emit("token", { text = tok })
            end,
            on_token_end = function()
                emit("token_end", {})
            end,
            on_reasoning_start = function()
                emit("reasoning_start", {})
            end,
            on_reasoning = function(tok)
                local last = sess.transcript[#sess.transcript]
                if last and last:sub(1, 11) == "[thinking] " then
                    sess.transcript[#sess.transcript] = last .. tok
                else
                    append_transcript(sess, "[thinking] " .. tok)
                end
                emit("reasoning", { text = tok })
            end,
            on_reasoning_end = function()
                emit("reasoning_end", {})
            end,
            on_log = function(kind, text)
                append_transcript(sess, string.format("[%s] %s", tostring(kind or "info"), tostring(text)))
                emit("log", { kind = kind or "info", text = tostring(text) })
            end,
            on_tokens = function(summary_line, header_badge)
                append_transcript(sess, summary_line)
                emit("tokens", {
                    summary = summary_line,
                    badge = header_badge or "",
                    usage = sess.session_state.usage,
                })
            end,
        }
    end

    return {
        get_status = function(sid)
            local sess = get_session_obj({ session_id = sid or "default" })
            local slist = {}
            for s_id, s in pairs(sessions) do
                slist[#slist + 1] = {
                    id = s_id,
                    model = s.cfg.model,
                    messages = #s.messages,
                    tokens_total = s.session_state.usage.total,
                }
            end
            table.sort(slist, function(a, b) return a.id < b.id end)
            local catalog = get_packages_catalog(sess.os_name)
            return {
                session_id       = sess.id,
                model            = sess.cfg.model,
                base_url         = sess.cfg.base_url,
                os               = sess.os_name,
                badge            = chat.format_usage_badge(sess.cfg, sess.messages, sess.session_state),
                usage            = sess.session_state.usage,
                sessions         = slist,
                tools            = get_available_tools(sess.os_name),
                tool_states      = chat.get_tools_info(sess),
                skills           = chat.get_skills_info(sess),
                packages         = get_installed_packages(),
                packages_catalog = catalog,
            }
        end,

        get_session = function(sid)
            local sess = get_session_obj({ session_id = sid or "default" })
            return {
                session_id    = sess.id,
                model         = sess.cfg.model,
                base_url      = sess.cfg.base_url,
                os            = sess.os_name,
                badge         = chat.format_usage_badge(sess.cfg, sess.messages, sess.session_state),
                message_count = #sess.messages,
                messages      = sess.messages,
                transcript    = sess.transcript,
                journal       = chat.get_journal(sess),
                tool_states   = chat.get_tools_info(sess),
                skills        = chat.get_skills_info(sess),
                usage         = sess.session_state.usage,
            }
        end,

        get_tools = function(sid)
            local sess = get_session_obj({ session_id = sid or "default" })
            return chat.get_tools_info(sess)
        end,

        set_tools = function(body)
            local sess = get_session_obj(body)
            local ok_s, res_or_err = chat.set_tools_state(sess, body)
            if not ok_s then
                return { ok = false, error = tostring(res_or_err) }
            end
            return { ok = true, session_id = sess.id, tools = res_or_err }
        end,

        exec_tool = function(body)
            local sess = get_session_obj(body)
            local tname = body.tool or body.name
            local targs = body.arguments or body.args or {}
            local res = chat.exec_tool(sess, tname, targs)
            if type(res) == "table" then
                if res.ok == nil then res.ok = true end
                return res
            end
            return { ok = true, output = tostring(res or "") }
        end,

        get_skills = function(sid)
            local sess = get_session_obj({ session_id = sid or "default" })
            return chat.get_skills_info(sess)
        end,

        mutate_skills = function(body)
            local sess = get_session_obj(body)
            local prev_cwd = sys.getcwd()
            if type(body.cwd) == "string" and body.cwd ~= "" and sys.is_dir(body.cwd) then
                pcall(sys.chdir, body.cwd)
            end
            local ok_c, res = xpcall(function()
                return chat.mutate_skills(sess, body)
            end, debug.traceback)
            pcall(sys.chdir, prev_cwd)
            if not ok_c then
                return { ok = false, session_id = sess.id, error = tostring(res) }
            end
            res.session_id = sess.id
            return res
        end,

        get_packages = function(target_os)
            local catalog, resolved_os = get_packages_catalog(target_os)
            return { os = resolved_os, packages = catalog }
        end,

        get_journal = function(sid)
            local sess = get_session_obj({ session_id = sid or "default" })
            return chat.get_journal(sess)
        end,

        mutate_journal = function(body)
            local sess = get_session_obj(body)
            local ok_m, res_or_err = chat.mutate_journal(sess, body)
            if not ok_m then
                return { ok = false, error = tostring(res_or_err) }
            end
            return { ok = true, session_id = sess.id, journal = res_or_err }
        end,

        run_chat_task = function(task, emit)
            local sess = get_session_obj(task)
            local prompt = tostring(task.prompt or "")
            local first = prompt:sub(1, 1)
            local ui = make_sse_ui(sess, emit)

            emit("user", {
                session_id = sess.id,
                request_id = task.request_id,
                text       = prompt,
            })

            if first == "/" or first == ":" then
                append_transcript(sess, "[cmd] " .. prompt)
                local ok_s, cont_or_err = xpcall(function()
                    return chat.backend_slash(sess, prompt, task.cwd, ui)
                end, debug.traceback)
                if prompt:match("^[:/]skills") then
                    emit("skills_updated", { session_id = sess.id, skills = chat.get_skills_info(sess) })
                elseif prompt:match("^[:/]tools") then
                    emit("tools_updated", { session_id = sess.id, tools = chat.get_tools_info(sess) })
                end
                emit("done", {
                    ok         = ok_s,
                    quit       = ok_s and (cont_or_err == false) or false,
                    error      = ok_s and nil or tostring(cont_or_err),
                    model      = sess.cfg.model,
                    base_url   = sess.cfg.base_url,
                    badge      = chat.format_usage_badge(sess.cfg, sess.messages, sess.session_state),
                    usage      = sess.session_state.usage,
                })
            else
                if prompt:match("%S") then
                    append_transcript(sess, "[user] " .. prompt)
                end
                local ok_t, err_t = xpcall(function()
                    chat.backend_turn(sess, prompt, task.cwd, ui)
                end, debug.traceback)
                emit("done", {
                    ok       = ok_t,
                    error    = ok_t and nil or tostring(err_t),
                    model    = sess.cfg.model,
                    base_url = sess.cfg.base_url,
                    badge    = chat.format_usage_badge(sess.cfg, sess.messages, sess.session_state),
                    usage    = sess.session_state.usage,
                })
            end
        end,

        update_session = function(body)
            local sid = (type(body.session_id) == "string" and body.session_id ~= "") and body.session_id or "default"
            local sess = get_session_obj({ session_id = sid })
            if type(body.provider) == "table" then
                if type(body.provider.model) == "string" and body.provider.model ~= "" then sess.cfg.model = body.provider.model end
                if type(body.provider.url) == "string" and body.provider.url ~= "" then sess.cfg.base_url = body.provider.url end
                if type(body.provider.token) == "string" then sess.cfg.api_key = body.provider.token end
            end
            if type(body.persona) == "table" then sess.cfg.persona = body.persona end
            if type(body.sampling) == "table" then sess.cfg.sampling = body.sampling end
            if body.clear_history == true then
                for i = #sess.messages, 2, -1 do sess.messages[i] = nil end
                sess.transcript = {}
                sess.session_state.task_entry = nil
            end
            return { ok = true, session_id = sess.id, message_count = #sess.messages }
        end,
        reload_all_configs = function()
            for _, sess in pairs(sessions) do
                local fresh = chat.load_config(ss_root, {})
                for k, v in pairs(fresh) do sess.cfg[k] = v end
            end
            return true
        end,
        run_pkg = function(body)
            local lines = {}
            local prev_cwd = sys.getcwd()
            local orig_print = _G.print
            _G.print = function(...)
                local parts = {}
                for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
                lines[#lines + 1] = table.concat(parts, "\t")
            end
            local io_hooks = {
                print = function(line)
                    lines[#lines + 1] = tostring(line)
                end,
                prompt = function(prompt_text)
                    error("__SS_PKG_NEEDS_CONFIRM__:" .. tostring(prompt_text))
                end,
            }
            if type(body.cwd) == "string" and body.cwd ~= "" and sys.is_dir(body.cwd) then
                pcall(sys.chdir, body.cwd)
            end
            local ok_p, err_p = xpcall(function()
                pkg.run(body.script_dir or script_dir, body.argv or {}, io_hooks)
            end, debug.traceback)
            _G.print = orig_print
            pcall(sys.chdir, prev_cwd)

            local err_str = (not ok_p) and tostring(err_p) or nil
            local needs_confirm = false
            local confirm_prompt = nil
            if err_str then
                local cp = err_str:match("__SS_PKG_NEEDS_CONFIRM__:([^\r\n]+)")
                if cp then
                    needs_confirm = true
                    confirm_prompt = cp
                end
            end

            local sid = (type(body.session_id) == "string" and body.session_id ~= "") and body.session_id or "default"
            local sess = get_session_obj({ session_id = sid })
            return {
                ok             = ok_p,
                output         = lines,
                needs_confirm  = needs_confirm,
                confirm_prompt = confirm_prompt,
                error          = err_str,
                packages       = ok_p and get_packages_catalog(sess.os_name) or nil,
                tools          = ok_p and chat.get_tools_info(sess) or nil,
            }
        end,
    }
end

function M.serve(script_dir)
    local ss_root = sys.ss_root()
    local existing = M.try_connect(ss_root, 200)
    if existing then
        return
    end

    remove_daemon_state_files(ss_root)

    local chat = require("chat")
    local cfg = chat.load_config(ss_root, {})
    local port_req = tonumber(sys.getenv("SS_DAEMON_PORT")) or tonumber(cfg.daemon_port) or 7742
    local listen_fd, bound_port, lerr = net.listen("127.0.0.1", port_req)
    assert(listen_fd, "Failed binding daemon HTTP server on 127.0.0.1:" .. tostring(port_req) .. " (" .. tostring(lerr) .. ")")

    local token = net.random_hex(24)
    local pid_path, meta_path, token_path = daemon_paths(ss_root)
    local my_pid = ipc.getpid()
    write_file(token_path, token .. "\n")
    net.chmod_private(token_path)
    write_file(pid_path, tostring(my_pid) .. "\n")
    write_file(meta_path, json.encode({
        pid = my_pid,
        host = "127.0.0.1",
        port = bound_port,
        started_utc = utc_iso(),
    }, 0) .. "\n")

    local handlers = M.new_http_handlers(ss_root, script_dir or ss_root)
    local srv = http_server.new({
        ss_root    = ss_root,
        web_dir    = sys.join(script_dir or ss_root, "web"),
        token      = token,
        host       = "127.0.0.1",
        port       = bound_port,
        listen_fd  = listen_fd,
        pid        = my_pid,
        handlers   = handlers,
    })

    local ok_loop, err_loop = xpcall(function()
        srv:run_loop()
    end, debug.traceback)

    net.close(listen_fd)
    local cur_pid_raw = read_file(pid_path)
    if not cur_pid_raw or tonumber(cur_pid_raw:match("(%d+)")) == my_pid then
        remove_daemon_state_files(ss_root)
    end
    if not ok_loop then
        error(err_loop)
    end
end

---------------------------------------------------------------------------
-- Thin Client Helpers (HTTP + SSE over 127.0.0.1)
---------------------------------------------------------------------------
local function client_http_json(conn, method, path, payload, timeout_ms)
    if type(conn.request) == "function" then
        return conn.request(method, path, payload)
    end
    return http_client.json_request(method, conn.host, conn.port, path, conn.token, payload, timeout_ms or 10000)
end

function M.pkg_client(script_dir, raw_args)
    for _, a in ipairs(raw_args or {}) do
        if a == "-h" or a == "--help" then
            local pkg = require("pkg")
            pkg.run(script_dir, raw_args)
            return
        end
    end

    local ss_root = sys.ss_root()
    local conn = M.ensure_running(ss_root, { script_dir = script_dir })

    local argv_copy = {}
    for i, v in ipairs(raw_args or {}) do argv_copy[i] = v end

    local function invoke(argv)
        local resp, err = client_http_json(conn, "POST", "/api/pkg", {
            argv       = argv,
            script_dir = script_dir,
            cwd        = sys.getcwd(),
        }, 120000)
        if not resp then
            error("Daemon HTTP error during pkg: " .. tostring(err))
        end
        local data = resp.json or {}
        for _, line in ipairs(data.output or {}) do
            print(line)
        end
        return resp.status, data
    end

    local status, data = invoke(argv_copy)
    if not data.ok and data.needs_confirm then
        io.write(tostring(data.confirm_prompt or "Proceed? [y/N]: "))
        io.flush()
        local ans = (io.read("*l") or ""):match("^%s*(.-)%s*$"):lower()
        if ans == "y" or ans == "yes" then
            argv_copy[#argv_copy + 1] = "--yes"
            status, data = invoke(argv_copy)
        else
            print("    Skipped by user.")
            return
        end
    end
    if status >= 400 or not data.ok then
        error(data.error or ("pkg command failed (HTTP " .. tostring(status) .. ")"))
    end
end

function M.open_chat_client(ss_root, attach_opts)
    attach_opts = attach_opts or {}
    local conn, st = M.ensure_running(ss_root, attach_opts)
    local sid = (type(attach_opts.session_id) == "string" and attach_opts.session_id ~= "")
        and attach_opts.session_id or "default"

    local sess_resp, serr = client_http_json(conn, "GET", "/api/session?session_id=" .. url_encode(sid), nil, 5000)
    if not sess_resp or sess_resp.status ~= 200 or not sess_resp.json then
        error("Failed fetching daemon session: " .. tostring(serr or (sess_resp and sess_resp.body)))
    end
    local sess_info = sess_resp.json

    local sse_stream = nil
    local function ensure_sse()
        if type(conn.request) == "function" then return nil end
        if sse_stream and not sse_stream.closed then return sse_stream end
        local stream, cerr = http_client.sse_connect(conn.host, conn.port, "/events?session_id=" .. url_encode(sid), conn.token, 5000)
        if stream then
            sse_stream = stream
        end
        return sse_stream, cerr
    end
    ensure_sse()

    local tail = {}
    local tr = sess_info.transcript or {}
    local start_i = math.max(1, #tr - 11)
    for i = start_i, #tr do
        tail[#tail + 1] = tr[i]
    end

    local client = {
        conn            = conn,
        daemon_pid      = (st and st.pid) or conn.pid,
        session_id      = sess_info.session_id or sid,
        model           = attach_opts.model or sess_info.model,
        base_url        = attach_opts.base_url or sess_info.base_url,
        os_name         = attach_opts.os or sess_info.os,
        badge           = sess_info.badge or (st and st.badge) or "",
        transcript_tail = tail,
    }

    local function dispatch_sse_event(ev, ui, target_req_id)
        if not ev or not ev.json then return nil end
        local d = ev.json
        if d.session_id and d.session_id ~= client.session_id then
            return nil
        end
        if target_req_id and d.request_id and d.request_id ~= target_req_id then
            -- Event belongs to a concurrent turn (still safe to ignore for this turn completion)
            if ev.event == "done" then return nil end
        end

        if ev.event == "token" then
            if ui and ui.on_token then ui.on_token(d.text or "") end
        elseif ev.event == "token_end" then
            if ui and ui.on_token_end then ui.on_token_end() end
        elseif ev.event == "reasoning_start" then
            if ui and ui.on_reasoning_start then ui.on_reasoning_start() end
        elseif ev.event == "reasoning" then
            if ui and ui.on_reasoning then ui.on_reasoning(d.text or "") end
        elseif ev.event == "reasoning_end" then
            if ui and ui.on_reasoning_end then ui.on_reasoning_end() end
        elseif ev.event == "log" then
            if ui and ui.on_log then ui.on_log(d.kind or "info", d.text or "") end
        elseif ev.event == "tokens" then
            client.badge = d.badge or client.badge
            if ui and ui.on_tokens then ui.on_tokens(d.summary, d.badge) end
        elseif ev.event == "user" then
            if ui and ui.on_user then ui.on_user(d.text or "") end
        elseif ev.event == "done" then
            client.model = d.model or client.model
            client.badge = d.badge or client.badge
            if ui and ui.on_done then ui.on_done(d) end
            return d
        end
        return nil
    end

    function client:poll_idle(ui)
        if type(conn.poll_events) == "function" then
            local evs = conn.poll_events()
            for _, ev in ipairs(evs or {}) do
                dispatch_sse_event(ev, ui, nil)
            end
            return
        end
        local stream = ensure_sse()
        if not stream then return end
        local evs, perr = http_client.sse_poll(stream, 0)
        if evs then
            for _, ev in ipairs(evs) do
                dispatch_sse_event(ev, ui, nil)
            end
        end
        if perr == "eof" or perr == "closed" then
            http_client.sse_close(stream)
            sse_stream = nil
        end
    end

    local function submit_and_stream(prompt_text, cwd, ui)
        local stream, serr_sse = ensure_sse()
        local resp, err = client_http_json(conn, "POST", "/api/chat", {
            session_id = client.session_id,
            prompt     = prompt_text,
            cwd        = cwd or sys.getcwd(),
            model      = client.model,
            base_url   = client.base_url,
            os         = client.os_name,
        }, 5000)
        if not resp or (resp.status ~= 200 and resp.status ~= 202) or not resp.json or not resp.json.ok then
            error("Daemon rejected /api/chat: " .. tostring(err or (resp and resp.body)))
        end
        local req_id = resp.json.request_id

        -- In-process synchronous mock mode (sandboxed unit tests)
        if type(conn.drain_request) == "function" then
            local evs = conn.drain_request(req_id)
            local done_res = { ok = true }
            for _, ev in ipairs(evs or {}) do
                local dr = dispatch_sse_event(ev, ui, req_id)
                if dr then done_res = dr end
            end
            return done_res
        end

        if not stream then
            error("Failed opening daemon SSE /events stream: " .. tostring(serr_sse))
        end

        while true do
            local evs, perr = http_client.sse_poll(stream, 25)
            for _, ev in ipairs(evs or {}) do
                local done_res = dispatch_sse_event(ev, ui, req_id)
                if done_res then
                    return done_res
                end
            end
            if perr == "eof" or perr == "closed" then
                http_client.sse_close(stream)
                sse_stream = nil
                error("Lost SSE /events connection to ss daemon")
            end
        end
    end

    function client:send_prompt(prompt, cwd, ui)
        local res = submit_and_stream(prompt, cwd, ui)
        if not res.ok then
            error(res.error or "chat turn failed in daemon")
        end
        return res
    end

    function client:send_slash(line, cwd, ui)
        local res = submit_and_stream(line, cwd, ui)
        if not res.ok then
            error(res.error or "slash command failed in daemon")
        end
        return not res.quit
    end

    function client:get_transcript()
        local resp, err = client_http_json(conn, "GET", "/api/session?session_id=" .. url_encode(client.session_id), nil, 5000)
        if not resp or resp.status ~= 200 or not resp.json then
            error("Failed fetching transcript: " .. tostring(err or (resp and resp.body)))
        end
        return table.concat(resp.json.transcript or {}, "\n")
    end

    function client:close()
        if sse_stream then
            http_client.sse_close(sse_stream)
            sse_stream = nil
        end
    end

    return client
end

---------------------------------------------------------------------------
-- Web UI Launcher (`ss web`)
---------------------------------------------------------------------------
function M.web_client(script_dir, raw_args)
    local opts = argparse.parse({
        prog = "ss web",
        description = "Open the ss daemon Web UI in your default browser.",
        usage = {
            "ss web [--no-open] [-s <session>]",
        },
        options = {
            { short = "s", long = "session", type = "string", help = "Session ID to open (default: default)" },
            {              long = "no-open", type = "bool",   help = "Print URL only without launching a browser" },
        },
    }, raw_args or {})

    local ss_root = sys.ss_root()
    local conn = M.ensure_running(ss_root, { script_dir = script_dir })
    local url = string.format("http://%s:%d/?token=%s", conn.host or "127.0.0.1", conn.port, url_encode(conn.token))
    if opts.session and opts.session ~= "" and opts.session ~= "default" then
        url = url .. "&session=" .. url_encode(opts.session)
    end

    local is_ssh = (sys.getenv("SSH_CONNECTION") ~= nil)
        or (sys.getenv("SSH_CLIENT") ~= nil)
        or (sys.getenv("SSH_TTY") ~= nil)

    print(string.format("[ss web] %s (daemon pid=%s)", url, tostring(conn.pid or "?")))
    if opts.no_open or is_ssh then
        return url
    end

    if sys.is_windows then
        os.execute(string.format('cmd /c start "" "%s"', url))
    elseif require("ffi").os == "OSX" then
        os.execute(string.format('open "%s" >/dev/null 2>&1 &', url))
    else
        os.execute(string.format('xdg-open "%s" >/dev/null 2>&1 &', url))
    end
    return url
end

---------------------------------------------------------------------------
-- Daemon CLI (`ss daemon [status|stop|restart|start]`)
---------------------------------------------------------------------------
function M.cli(script_dir, raw_args)
    local _, pos = argparse.parse({
        prog = "ss daemon",
        description = "Manage the single-instance ss background daemon.",
        usage = {
            "ss daemon <status|stop|restart|start>",
        },
        epilog = "Actions:\n"
              .. "  status    Show daemon PID, port, uptime, and active sessions\n"
              .. "  start     Start background daemon if not running\n"
              .. "  stop      Gracefully stop the running daemon\n"
              .. "  restart   Stop and restart the background daemon",
        options = {},
    }, raw_args or {})

    local ss_root = sys.ss_root()
    local action = (pos[1] or "status"):lower()

    if action == "status" then
        local conn, st = M.try_connect(ss_root, 400)
        if not conn or not st then
            cleanup_stale_files(ss_root, false)
            print("[ss daemon] not running")
            return
        end
        print(string.format("[ss daemon] running: pid=%d url=http://%s:%d uptime=%ds sessions=%d",
            st.pid, conn.host, conn.port, st.uptime_sec or 0, #(st.sessions or {})))
        for _, s in ipairs(st.sessions or {}) do
            print(string.format("  - session=%s model=%s messages=%d tokens=%d",
                s.id, s.model, s.messages, s.tokens_total))
        end
        return

    elseif action == "start" then
        local conn, st = M.ensure_running(ss_root, { script_dir = script_dir })
        local tok = conn.token or M.read_token(ss_root) or ""
        print(string.format("[ss daemon] running: pid=%d url=http://%s:%d token=%s",
            st.pid or conn.pid or 0, conn.host, conn.port, tok))
        return

    elseif action == "stop" then
        local meta = M.read_meta(ss_root)
        local conn = M.try_connect(ss_root, 400)
        local pid = (conn and conn.pid) or (meta and meta.pid) or nil

        if conn then
            pcall(client_http_json, conn, "POST", "/api/shutdown", {}, 1500)
        end

        if pid then
            for _ = 1, 25 do
                if not ipc.is_pid_alive(pid) then break end
                ipc.sleep_ms(100)
            end
            if ipc.is_pid_alive(pid) then
                force_kill_pid(pid)
                for _ = 1, 10 do
                    if not ipc.is_pid_alive(pid) then break end
                    ipc.sleep_ms(100)
                end
            end
        end

        cleanup_stale_files(ss_root, true)
        if not pid and not conn then
            print("[ss daemon] not running")
        else
            print(string.format("[ss daemon] stopped (pid=%s)", tostring(pid or "?")))
        end
        return

    elseif action == "restart" then
        M.cli(script_dir, { "stop" })
        M.cli(script_dir, { "start" })
        return
    else
        error("Unknown 'ss daemon' action: " .. tostring(action))
    end
end

return M