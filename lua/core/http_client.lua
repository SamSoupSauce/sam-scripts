-- lib/http_client.lua — Minimal HTTP/1.1 & non-blocking SSE client over lib/net.lua
local net  = require("net")
local json = require("json")
local bit  = require("bit")

local M = {}

local function write_all(fd, data, timeout_ms)
    local deadline = os.time() + math.max(1, math.ceil((timeout_ms or 5000) / 1000))
    local pos = 1
    while pos <= #data do
        local n, werr = net.write(fd, data, pos)
        if n and n > 0 then
            pos = pos + n
        elseif werr == "wouldblock" then
            if os.time() > deadline then
                return false, "write timeout"
            end
            net.poll({ { fd = fd, events = net.POLLOUT } }, 25)
        else
            return false, werr or "write error"
        end
    end
    return true
end

local function parse_http_headers(raw_hdr)
    local lines = {}
    for ln in raw_hdr:gmatch("([^\r\n]+)") do
        lines[#lines + 1] = ln
    end
    local status_line = lines[1] or ""
    local status = tonumber(status_line:match("^HTTP/[%d%.]+%s+(%d%d%d)")) or 0
    local headers = {}
    for i = 2, #lines do
        local k, v = lines[i]:match("^([^:]+):%s*(.*)$")
        if k then
            headers[k:lower()] = v
        end
    end
    return status, headers
end

function M.request(method, host, port, path, headers, body, timeout_ms)
    timeout_ms = timeout_ms or 5000
    local fd, err = net.connect(host or "127.0.0.1", port)
    if not fd then
        return nil, err or "connect failed"
    end

    local hdrs = {}
    if type(headers) == "table" then
        for k, v in pairs(headers) do
            hdrs[k] = v
        end
    end
    local body_str = body or ""
    if not hdrs["Host"] and not hdrs["host"] then
        hdrs["Host"] = string.format("%s:%d", host or "127.0.0.1", port)
    end
    hdrs["Connection"] = "close"
    if #body_str > 0 or method == "POST" or method == "PUT" then
        hdrs["Content-Length"] = tostring(#body_str)
    end

    local lines = { string.format("%s %s HTTP/1.1", method or "GET", path or "/") }
    for k, v in pairs(hdrs) do
        lines[#lines + 1] = string.format("%s: %s", k, tostring(v))
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = ""
    local raw_req = table.concat(lines, "\r\n") .. body_str

    local ok_w, werr = write_all(fd, raw_req, timeout_ms)
    if not ok_w then
        net.close(fd)
        return nil, werr
    end

    local chunks = {}
    local deadline = os.time() + math.max(1, math.ceil(timeout_ms / 1000))
    local pitems = { { fd = fd, events = net.POLLIN, revents = 0 } }
    while true do
        pitems[1].revents = 0
        net.poll(pitems, 50)
        local rev = pitems[1].revents or 0
        if bit.band(rev, net.POLLIN) ~= 0 then
            while true do
                local chunk, rerr = net.read(fd, 16384)
                if chunk then
                    chunks[#chunks + 1] = chunk
                else
                    if rerr == "eof" then
                        net.close(fd)
                        goto done_read
                    elseif rerr == "wouldblock" then
                        break
                    else
                        net.close(fd)
                        return nil, "read error"
                    end
                end
            end
        elseif bit.band(rev, net.POLLERR + net.POLLHUP) ~= 0 then
            -- Drain any trailing bytes before EOF
            while true do
                local chunk = net.read(fd, 16384)
                if not chunk then break end
                chunks[#chunks + 1] = chunk
            end
            net.close(fd)
            break
        end
        if os.time() > deadline then
            net.close(fd)
            return nil, "read timeout"
        end
    end

    ::done_read::
    local raw = table.concat(chunks)
    local sep = raw:find("\r\n\r\n", 1, true)
    local sep_len = 4
    if not sep then
        sep = raw:find("\n\n", 1, true)
        sep_len = 2
    end
    if not sep then
        return nil, "invalid HTTP response"
    end

    local status, resp_hdrs = parse_http_headers(raw:sub(1, sep - 1))
    local resp_body = raw:sub(sep + sep_len)
    return {
        status = status,
        headers = resp_hdrs,
        body = resp_body,
    }
end

function M.json_request(method, host, port, path, token, payload, timeout_ms)
    local hdrs = {}
    if token and token ~= "" then
        hdrs["Authorization"] = "Bearer " .. token
    end
    local body_str = ""
    if payload ~= nil then
        hdrs["Content-Type"] = "application/json"
        body_str = type(payload) == "string" and payload or json.encode(payload)
    end
    local resp, err = M.request(method, host, port, path, hdrs, body_str, timeout_ms)
    if not resp then return nil, err end
    local ok_j, parsed = pcall(json.decode, resp.body)
    if ok_j and type(parsed) == "table" then
        resp.json = parsed
    end
    return resp
end

function M.sse_connect(host, port, path, token, timeout_ms)
    timeout_ms = timeout_ms or 5000
    local fd, err = net.connect(host or "127.0.0.1", port)
    if not fd then
        return nil, err or "connect failed"
    end

    local hdr_lines = {
        string.format("GET %s HTTP/1.1", path or "/events"),
        string.format("Host: %s:%d", host or "127.0.0.1", port),
        "Accept: text/event-stream",
        "Cache-Control: no-cache",
        "Connection: keep-alive",
    }
    if token and token ~= "" then
        hdr_lines[#hdr_lines + 1] = "Authorization: Bearer " .. token
    end
    hdr_lines[#hdr_lines + 1] = ""
    hdr_lines[#hdr_lines + 1] = ""

    local ok_w, werr = write_all(fd, table.concat(hdr_lines, "\r\n"), timeout_ms)
    if not ok_w then
        net.close(fd)
        return nil, werr
    end

    local buf = ""
    local deadline = os.time() + math.max(1, math.ceil(timeout_ms / 1000))
    while true do
        local sep = buf:find("\r\n\r\n", 1, true)
        local sep_len = 4
        if not sep then
            sep = buf:find("\n\n", 1, true)
            sep_len = 2
        end
        if sep then
            local status, resp_hdrs = parse_http_headers(buf:sub(1, sep - 1))
            if status ~= 200 then
                net.close(fd)
                return nil, string.format("SSE HTTP %d", status)
            end
            return {
                fd = fd,
                buf = buf:sub(sep + sep_len),
                headers = resp_hdrs,
                ev_name = "message",
                data_lines = {},
                closed = false,
            }
        end
        local pitems = { { fd = fd, events = net.POLLIN, revents = 0 } }
        net.poll(pitems, 25)
        local rev = pitems[1].revents or 0
        if bit.band(rev, net.POLLIN) ~= 0 then
            local chunk, rerr = net.read(fd, 8192)
            if chunk then
                buf = buf .. chunk
            elseif rerr == "eof" or rerr == "error" then
                net.close(fd)
                return nil, "SSE closed before headers"
            end
        elseif bit.band(rev, net.POLLERR + net.POLLHUP) ~= 0 then
            net.close(fd)
            return nil, "SSE error before headers"
        end
        if os.time() > deadline then
            net.close(fd)
            return nil, "SSE header timeout"
        end
    end
end

local function drain_sse_events(stream)
    local out = {}
    while true do
        local nl = stream.buf:find("\n", 1, true)
        if not nl then break end
        local line = stream.buf:sub(1, nl - 1):gsub("\r$", "")
        stream.buf = stream.buf:sub(nl + 1)
        if line == "" then
            if #stream.data_lines > 0 then
                local raw_data = table.concat(stream.data_lines, "\n")
                local ev_name = stream.ev_name or "message"
                stream.ev_name = "message"
                stream.data_lines = {}
                local ok_j, obj = pcall(json.decode, raw_data)
                out[#out + 1] = {
                    event = ev_name,
                    data  = raw_data,
                    json  = (ok_j and type(obj) == "table") and obj or nil,
                }
            else
                stream.ev_name = "message"
            end
        elseif line:sub(1, 1) == ":" then
            -- comment / keepalive
        elseif line:sub(1, 6) == "event:" then
            local v = line:sub(7):gsub("^%s+", "")
            stream.ev_name = v ~= "" and v or "message"
        elseif line:sub(1, 5) == "data:" then
            local v = line:sub(6)
            if v:sub(1, 1) == " " then v = v:sub(2) end
            stream.data_lines[#stream.data_lines + 1] = v
        end
    end
    return out
end

function M.sse_poll(stream, timeout_ms)
    if not stream or stream.closed then
        return {}, "closed"
    end
    -- Process any bytes already buffered first
    if stream.buf:find("\n", 1, true) then
        local pre = drain_sse_events(stream)
        if #pre > 0 then
            return pre, nil
        end
    end

    local eof_hit = false
    local pitems = { { fd = stream.fd, events = net.POLLIN, revents = 0 } }
    net.poll(pitems, timeout_ms or 25)
    local rev = pitems[1].revents or 0
    if bit.band(rev, net.POLLIN) ~= 0 then
        while true do
            local chunk, rerr = net.read(stream.fd, 16384)
            if chunk then
                stream.buf = stream.buf .. chunk
            else
                if rerr == "eof" or rerr == "error" then
                    eof_hit = true
                end
                break
            end
        end
    end
    if bit.band(rev, net.POLLERR + net.POLLHUP) ~= 0 then
        eof_hit = true
    end

    local events = drain_sse_events(stream)
    if eof_hit then
        stream.closed = true
        return events, "eof"
    end
    return events, nil
end

function M.sse_close(stream)
    if stream and not stream.closed and stream.fd then
        net.close(stream.fd)
        stream.closed = true
    end
end

return M
