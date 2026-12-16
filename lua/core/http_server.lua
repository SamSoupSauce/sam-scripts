-- BEGIN SS_API_CONFIG_HANDLER
local function ss_api_config_path(ss_root)
  local base = ss_root or ((os.getenv("HOME") or os.getenv("USERPROFILE") or ".") .. "/.ss")
  local p = base .. "/config.lua"
  local f = io.open(p, "r")
  if f then f:close(); return p end
  local f2 = io.open("./config.lua", "r")
  if f2 then f2:close(); return "./config.lua" end
  return p
end

local function ss_handle_api_config(method, body, ss_root)
  local p = ss_api_config_path(ss_root)
  if method == "GET" then
    local f = io.open(p, "r")
    if not f then
      f = io.open((ss_root or ".") .. "/config.lua.default", "r")
    end
    if not f then
      return 404, { ok = false, error = "config.lua not found", path = p }
    end
    local raw = f:read("*a")
    f:close()
    return 200, { ok = true, raw = raw, path = p }
  elseif method == "POST" then
    local raw_to_write = body or ""
    local json_raw = raw_to_write:match('"raw"%s*:%s*"(.-)"')
    if raw_to_write:match("^%s*%{") and json_raw then
      raw_to_write = json_raw
        :gsub("\\n", "\n")
        :gsub("\\r", "\r")
        :gsub("\\t", "\t")
        :gsub('\\"', '"')
        :gsub("\\\\", "\\")
    end
    if #raw_to_write == 0 then
      return 400, { ok = false, error = "empty config payload" }
    end
    local f, err = io.open(p, "w")
    if not f then
      return 500, { ok = false, error = tostring(err), path = p }
    end
    f:write(raw_to_write)
    f:close()
    return 200, { ok = true, path = p }
  end
  return 405, { ok = false, error = "method not allowed" }
end
-- END SS_API_CONFIG_HANDLER

-- lib/http_server.lua — Coroutine-driven non-blocking HTTP/1.1 + SSE daemon server
local sys  = require("sys")
local json = require("json")
local net  = require("net")
local bit  = require("bit")

local M = {}

local MIME_TYPES = {
    html = "text/html; charset=utf-8",
    htm  = "text/html; charset=utf-8",
    js   = "application/javascript; charset=utf-8",
    css  = "text/css; charset=utf-8",
    json = "application/json; charset=utf-8",
    svg  = "image/svg+xml",
    png  = "image/png",
    ico  = "image/x-icon",
    txt  = "text/plain; charset=utf-8",
}

local STATUS_TEXT = {
    [200] = "OK",
    [202] = "Accepted",
    [400] = "Bad Request",
    [401] = "Unauthorized",
    [403] = "Forbidden",
    [404] = "Not Found",
    [405] = "Method Not Allowed",
    [413] = "Payload Too Large",
    [500] = "Internal Server Error",
}

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local d = f:read("*a")
    f:close()
    return d
end

local function write_file_private(path, data)
    local parent = path:match("^(.*)[/\\][^/\\]+$")
    if parent and parent ~= "" then sys.mkdir_p(parent) end
    local f, err = io.open(path, "wb")
    if not f then return false, err end
    f:write(data)
    f:close()
    net.chmod_private(path)
    return true
end

local function url_decode(s)
    s = tostring(s or ""):gsub("+", " ")
    return (s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function parse_query(qs)
    local out = {}
    if not qs or qs == "" then return out end
    for pair in qs:gmatch("[^&]+") do
        local k, v = pair:match("^([^=]*)=?(.*)$")
        if k and k ~= "" then
            out[url_decode(k)] = url_decode(v or "")
        end
    end
    return out
end

local function parse_http_request(buf)
    local hdr_end = buf:find("\r\n\r\n", 1, true)
    local sep_len = 4
    if not hdr_end then
        hdr_end = buf:find("\n\n", 1, true)
        sep_len = 2
    end
    if not hdr_end then
        if #buf > 65536 then
            return nil, "headers_too_large"
        end
        return nil, "need_more"
    end

    local hdr_block = buf:sub(1, hdr_end - 1)
    local lines = {}
    for line in hdr_block:gmatch("[^\r\n]+") do
        lines[#lines + 1] = line
    end
    if #lines == 0 then return nil, "bad_request" end

    local method, raw_target, version = lines[1]:match("^(%S+)%s+(%S+)%s+(HTTP/%S+)$")
    if not method then return nil, "bad_request" end

    local path, qs = raw_target:match("^([^?]+)%??(.*)$")
    local headers = {}
    for i = 2, #lines do
        local k, v = lines[i]:match("^([^:]+):%s*(.*)$")
        if k then
            headers[k:lower()] = v
        end
    end

    local content_len = tonumber(headers["content-length"]) or 0
    if content_len > 4 * 1024 * 1024 then
        return nil, "payload_too_large"
    end

    local body_start = hdr_end + sep_len
    if #buf < body_start + content_len - 1 then
        return nil, "need_more"
    end

    local body = (content_len > 0) and buf:sub(body_start, body_start + content_len - 1) or ""
    local consumed = body_start + content_len - 1
    return {
        method = method:upper(),
        raw_target = raw_target,
        path = path,
        query = parse_query(qs),
        version = version,
        headers = headers,
        body = body,
    }, consumed
end

local function format_http_response(status, headers, body)
    local reason = STATUS_TEXT[status] or "OK"
    local out = { string.format("HTTP/1.1 %d %s", status, reason) }
    local has_cl = false
    for k, v in pairs(headers or {}) do
        if k:lower() == "content-length" then has_cl = true end
        out[#out + 1] = string.format("%s: %s", k, tostring(v))
    end
    if body ~= nil and not has_cl and not (headers and headers["Transfer-Encoding"]) then
        out[#out + 1] = "Content-Length: " .. tostring(#body)
    end
    out[#out + 1] = "Connection: close"
    out[#out + 1] = ""
    out[#out + 1] = body or ""
    return table.concat(out, "\r\n")
end

local function format_sse_event(event_name, data_tbl)
    local payload = (type(data_tbl) == "string") and data_tbl or json.encode(data_tbl)
    local lines = {}
    if event_name and event_name ~= "" then
        lines[#lines + 1] = "event: " .. tostring(event_name)
    end
    for ln in payload:gmatch("[^\r\n]+") do
        lines[#lines + 1] = "data: " .. ln
    end
    if #lines == (event_name and 1 or 0) then
        lines[#lines + 1] = "data: "
    end
    return table.concat(lines, "\n") .. "\n\n"
end

function M.new(opts)
    opts = opts or {}
    local ss_root = opts.ss_root or sys.ss_root()
    local web_root = opts.web_root or sys.join(ss_root, "web")
    local token = opts.token or net.random_hex(32)
    local token_path = sys.join(ss_root, "daemon.token")
    if not opts.skip_token_file then
        assert(write_file_private(token_path, token .. "\n"))
    end

    local srv = {
        ss_root      = ss_root,
        web_root     = web_root,
        token        = token,
        token_path   = token_path,
        pid          = opts.pid or 0,
        port         = opts.port or 0,
        host         = opts.host or "127.0.0.1",
        started_at   = os.time(),
        started_utc  = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        listen_fd    = opts.listen_fd or -1,
        running      = true,
        clients      = {}, -- fd -> { fd, rbuf, wbuf, is_sse, close_after_write }
        task_queue   = {},
        active_co    = nil,
        active_task  = nil,
        req_seq      = 0,
        last_ping_at = os.time(),
        handlers     = opts.handlers or {},
    }

    function srv:is_authorized(req)
        local auth = req.headers and req.headers["authorization"] or ""
        local bearer = auth:match("^[Bb][Ee][Aa][Rr][Ee][Rr]%s+(.+)$")
        if bearer and bearer:match("^%s*(.-)%s*$") == self.token then
            return true
        end
        if req.query and req.query.token == self.token then
            return true
        end
        return false
    end

    function srv:broadcast_sse(event_name, data_tbl)
        local frame = format_sse_event(event_name, data_tbl)
        for _, c in pairs(self.clients) do
            if c.is_sse and not c.closing then
                c.wbuf = c.wbuf .. frame
            end
        end
        self:flush_writable()
    end

    function srv:flush_writable()
        for fd, c in pairs(self.clients) do
            if type(fd) == "number" and fd >= 0 then
                if #c.wbuf > 0 then
                    local n, err = net.write(fd, c.wbuf, 1)
                    if n and n > 0 then
                        c.wbuf = c.wbuf:sub(n + 1)
                    elseif err == "error" then
                        c.closing = true
                    end
                end
                if c.closing or (c.close_after_write and #c.wbuf == 0) then
                    net.close(fd)
                    self.clients[fd] = nil
                end
            end
        end
    end

    local function json_resp(status, tbl)
        return format_http_response(status, {
            ["Content-Type"] = "application/json; charset=utf-8",
            ["Cache-Control"] = "no-store",
        }, json.encode(tbl))
    end

    function srv:serve_static(rel_path)
        local clean = rel_path:gsub("^/+", "")
        if clean == "" then clean = "index.html" end
        if clean:find("..", 1, true) or clean:find("\\", 1, true) then
            return format_http_response(403, { ["Content-Type"] = "text/plain" }, "Forbidden")
        end
        local full = sys.join(self.web_root, clean)
        local data = read_file(full)
        if not data then
            return format_http_response(404, { ["Content-Type"] = "text/plain" }, "Not Found: " .. clean)
        end
        local ext = (clean:match("%.([^.]+)$") or "html"):lower()
        return format_http_response(200, {
            ["Content-Type"] = MIME_TYPES[ext] or "application/octet-stream",
            ["Cache-Control"] = "no-cache",
        }, data)
    end

    function srv:dispatch_http(req, client)
        local path = req.path

        -- Static Web UI routes (GET / and GET /web/*)
        if req.method == "GET" and (path == "/" or path == "/index.html") then
            return self:serve_static("index.html")
        end
        if req.method == "GET" and path == "/app.js" then
            return self:serve_static("app.js")
        end
        if req.method == "GET" and path == "/favicon.ico" then
            return format_http_response(204, { ["Content-Length"] = "0" }, "")
        end
        if req.method == "GET" and path:sub(1, 5) == "/web/" then
            return self:serve_static(path:sub(6))
        end

        -- All /api/* and /events require local bearer token auth
        if not self:is_authorized(req) then
            return json_resp(401, { ok = false, error = "Unauthorized" })
        end

        if req.method == "GET" and path == "/api/status" then
            local sid = (req.query and req.query.session_id) or "default"
            local st = self.handlers.get_status and self.handlers.get_status(sid) or {}
            st.ok = true
            st.pid = self.pid
            st.port = self.port
            st.host = self.host
            st.started_utc = self.started_utc
            st.uptime_sec = os.time() - self.started_at
            st.busy = (self.active_co ~= nil or #self.task_queue > 0)
            return json_resp(200, st)

        elseif req.method == "GET" and path == "/api/session" then
            local sid = (req.query and req.query.session_id) or "default"
            local sess_data = self.handlers.get_session and self.handlers.get_session(sid) or { session_id = sid }
            sess_data.ok = true
            sess_data.busy = (self.active_co ~= nil or #self.task_queue > 0)
            return json_resp(200, sess_data)

        elseif req.method == "POST" and path == "/api/session" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local res = self.handlers.update_session and self.handlers.update_session(body) or { ok = true }
            return json_resp(200, res)

        elseif req.method == "POST" and path == "/api/chat" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local prompt = tostring(body.prompt or "")
            if not prompt:match("%S") then
                return json_resp(400, { ok = false, error = "prompt is required" })
            end

            self.req_seq = self.req_seq + 1
            local req_id = string.format("req_%d_%d", os.time(), self.req_seq)
            local sid = (type(body.session_id) == "string" and body.session_id ~= "") and body.session_id or "default"
            self.task_queue[#self.task_queue + 1] = {
                request_id = req_id,
                session_id = sid,
                prompt     = prompt,
                model      = body.model,
                base_url   = body.base_url,
                os         = body.os,
                cwd        = body.cwd,
            }
            return json_resp(202, {
                ok = true,
                queued = true,
                request_id = req_id,
                session_id = sid,
            })

        elseif req.method == "GET" and path == "/api/tools" then
            local sid = (req.query and req.query.session_id) or "default"
            local tools = self.handlers.get_tools and self.handlers.get_tools(sid) or {}
            return json_resp(200, { ok = true, session_id = sid, tools = tools })

        elseif req.method == "POST" and path == "/api/tools" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local sid = (type(body.session_id) == "string" and body.session_id ~= "") and body.session_id or "default"
            local res = self.handlers.set_tools and self.handlers.set_tools(body) or { ok = false, error = "tools handler unavailable" }
            if res.ok then
                self:broadcast_sse("tools_updated", { session_id = sid, tools = res.tools })
            end
            return json_resp(res.ok and 200 or 400, res)

        elseif req.method == "POST" and path == "/api/tools/exec" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local res = self.handlers.exec_tool and self.handlers.exec_tool(body) or { ok = false, error = "exec_tool handler unavailable" }
            return json_resp(res.ok == false and 400 or 200, res)

        elseif req.method == "GET" and path == "/api/skills" then
            local sid = (req.query and req.query.session_id) or "default"
            local skills = self.handlers.get_skills and self.handlers.get_skills(sid) or {}
            return json_resp(200, { ok = true, session_id = sid, skills = skills })

        elseif req.method == "POST" and path == "/api/skills" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local sid = (type(body.session_id) == "string" and body.session_id ~= "") and body.session_id or "default"
            local res = self.handlers.mutate_skills and self.handlers.mutate_skills(body) or { ok = false, error = "skills handler unavailable" }
            if res.skills then
                self:broadcast_sse("skills_updated", { session_id = sid, skills = res.skills, check = res.check })
            end
            return json_resp(res.ok and 200 or 400, res)

        elseif req.method == "GET" and path == "/api/packages" then
            local target_os = req.query and req.query.os
            local res = self.handlers.get_packages and self.handlers.get_packages(target_os) or { ok = true, packages = {} }
            res.ok = true
            return json_resp(200, res)

        elseif req.method == "POST" and path == "/api/pkg" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local res = self.handlers.run_pkg and self.handlers.run_pkg(body) or { ok = false, error = "pkg handler unavailable" }
            if res.ok then
                self:broadcast_sse("packages_updated", {
                    packages = res.packages,
                    tools    = res.tools,
                })
            end
            local code = (res.ok or res.needs_confirm) and 200 or 500
            return json_resp(code, res)

        elseif req.method == "GET" and path == "/api/journal" then
            local sid = (req.query and req.query.session_id) or "default"
            local entries = self.handlers.get_journal and self.handlers.get_journal(sid) or {}
            return json_resp(200, { ok = true, session_id = sid, journal = entries })

        elseif req.method == "GET" and path == "/api/config" then
            local code, payload = ss_handle_api_config("GET", "", self.ss_root)
            return json_resp(code, payload)
        elseif req.method == "POST" and path == "/api/config" then
            local code, payload = ss_handle_api_config("POST", req.body or "", self.ss_root)
            return json_resp(code, payload)
        elseif req.method == "POST" and path == "/api/journal" then
            local ok_b, body = pcall(json.decode, req.body ~= "" and req.body or "{}")
            if not ok_b or type(body) ~= "table" then
                return json_resp(400, { ok = false, error = "Invalid JSON body" })
            end
            local sid = (type(body.session_id) == "string" and body.session_id ~= "") and body.session_id or "default"
            local res = self.handlers.mutate_journal and self.handlers.mutate_journal(body) or { ok = false, error = "journal handler unavailable" }
            if res.ok then
                self:broadcast_sse("journal_updated", { session_id = sid, journal = res.journal })
            end
            return json_resp(res.ok and 200 or 400, res)

        elseif req.method == "POST" and path == "/api/shutdown" then
            self.running = false
            return json_resp(200, { ok = true, pid = self.pid })

        elseif req.method == "GET" and path == "/events" then
            if not client then
                return format_http_response(200, { ["Content-Type"] = "text/event-stream" }, "")
            end
            local sid = (req.query and req.query.session_id) or "default"
            local st = self.handlers.get_status and self.handlers.get_status(sid) or {}
            st.busy = (self.active_co ~= nil or #self.task_queue > 0)
            st.pid = self.pid
            client.is_sse = true
            client.close_after_write = false
            local hdr = table.concat({
                "HTTP/1.1 200 OK",
                "Content-Type: text/event-stream",
                "Cache-Control: no-cache",
                "Connection: keep-alive",
                "",
                ": connected",
                "",
            }, "\r\n") .. "\n"
            client.wbuf = client.wbuf .. hdr .. format_sse_event("state", st)
            return nil -- SSE stays open

        else
            return json_resp(404, { ok = false, error = "Not Found" })
        end
    end

    function srv:step_coroutines()
        if not self.active_co and #self.task_queue > 0 then
            local task = table.remove(self.task_queue, 1)
            self.active_task = task
            self.active_co = coroutine.create(function()
                if self.handlers.run_chat_task then
                    self.handlers.run_chat_task(task, function(ev_name, data_tbl)
                        if type(data_tbl) == "table" then
                            if data_tbl.request_id == nil then data_tbl.request_id = task.request_id end
                            if data_tbl.session_id == nil then data_tbl.session_id = task.session_id end
                        end
                        self:broadcast_sse(ev_name, data_tbl)
                    end)
                end
            end)
        end

        if self.active_co then
            local ok_c, err_c = coroutine.resume(self.active_co)
            if not ok_c or coroutine.status(self.active_co) == "dead" then
                if not ok_c and self.active_task then
                    self:broadcast_sse("done", {
                        ok = false,
                        error = tostring(err_c),
                        request_id = self.active_task.request_id,
                        session_id = self.active_task.session_id,
                    })
                end
                self.active_co = nil
                self.active_task = nil
            end
        end
    end

    function srv:pump_once(timeout_ms)
        local poll_items = {}
        if self.listen_fd and self.listen_fd >= 0 then
            poll_items[#poll_items + 1] = { fd = self.listen_fd, events = net.POLLIN }
        end
        for fd, c in pairs(self.clients) do
            local ev = 0
            if not c.is_sse and not c.close_after_write then
                ev = ev + net.POLLIN
            end
            if #c.wbuf > 0 then
                ev = ev + net.POLLOUT
            end
            if ev > 0 then
                poll_items[#poll_items + 1] = { fd = fd, events = ev }
            end
        end

        net.poll(poll_items, timeout_ms or 25)

        for _, item in ipairs(poll_items) do
            local fd = item.fd
            local rev = item.revents or 0
            if fd == self.listen_fd then
                if bit.band(rev, net.POLLIN) ~= 0 then
                    while true do
                        local cfd = net.accept(self.listen_fd)
                        if not cfd then break end
                        self.clients[cfd] = {
                            fd = cfd,
                            rbuf = "",
                            wbuf = "",
                            is_sse = false,
                            close_after_write = false,
                            closing = false,
                        }
                    end
                end
            else
                local c = self.clients[fd]
                if c then
                    if not c.closing and bit.band(rev, net.POLLIN) ~= 0 and not c.is_sse then
                        while true do
                            local chunk, rerr = net.read(fd, 16384)
                            if chunk then
                                c.rbuf = c.rbuf .. chunk
                            else
                                if rerr == "eof" or rerr == "error" then
                                    if #c.rbuf == 0 and #c.wbuf == 0 then
                                        c.closing = true
                                    end
                                end
                                break
                            end
                        end
                        if #c.rbuf > 0 and not c.close_after_write then
                            local req, res_or_err = parse_http_request(c.rbuf)
                            if req then
                                c.rbuf = c.rbuf:sub(res_or_err + 1)
                                local resp = self:dispatch_http(req, c)
                                if resp then
                                    c.wbuf = c.wbuf .. resp
                                    c.close_after_write = true
                                end
                            elseif res_or_err == "headers_too_large" or res_or_err == "payload_too_large" then
                                c.wbuf = format_http_response(413, { ["Content-Type"] = "text/plain" }, "Payload Too Large")
                                c.close_after_write = true
                            elseif res_or_err == "bad_request" then
                                c.wbuf = format_http_response(400, { ["Content-Type"] = "text/plain" }, "Bad Request")
                                c.close_after_write = true
                            end
                        end
                    end
                    if bit.band(rev, net.POLLERR + net.POLLHUP) ~= 0 and #c.wbuf == 0 then
                        c.closing = true
                    end
                end
            end
        end

        -- Periodic SSE keepalive ping every 15 seconds
        local now = os.time()
        if now - self.last_ping_at >= 15 then
            self.last_ping_at = now
            for _, c in pairs(self.clients) do
                if c.is_sse and not c.closing then
                    c.wbuf = c.wbuf .. ": ping\n\n"
                end
            end
        end

        self:flush_writable()
    end

    function srv:run_loop()
        while self.running do
            self:step_coroutines()
            local wait_ms = (self.active_co or #self.task_queue > 0) and 15 or 40
            self:pump_once(wait_ms)
        end
        -- Drain any pending final responses (e.g. /api/shutdown)
        for _ = 1, 5 do
            local any_pending = false
            for _, c in pairs(self.clients) do
                if #c.wbuf > 0 then any_pending = true; break end
            end
            if not any_pending then break end
            self:flush_writable()
            net.poll({}, 10)
        end
        for fd, _ in pairs(self.clients) do
            net.close(fd)
        end
        self.clients = {}
    end

    return srv
end

return M
