-- lib/net.lua — LuaJIT FFI binding for non-blocking TCP sockets, poll(),
-- crypto-random token generation, and async process capture (src/net.c).
local ffi = require("ffi")

local M = {}

pcall(ffi.cdef, [[
    typedef struct ss_pollfd {
        int64_t fd;
        int16_t events;
        int16_t revents;
    } ss_pollfd_t;

    int tcp_last_error(void);
    int64_t tcp_listen(const char *host, int port);
    int tcp_port(int64_t fd);
    int64_t tcp_accept(int64_t server_fd);
    int64_t tcp_connect(const char *host, int port);
    int tcp_read(int64_t fd, char *buf, int len);
    int tcp_write(int64_t fd, const char *buf, int len);
    int tcp_poll(ss_pollfd_t *fds, int count, int timeout_ms);
    int tcp_close(int64_t fd);

    int ss_random_hex(char *out, int hex_len);
    int ss_chmod_private(const char *path);

    int64_t ss_proc_spawn(const char *cmd, const char *stdout_path, const char *stderr_path);
    int ss_proc_poll(int64_t proc_handle, int *exit_code);
    void ss_proc_close(int64_t proc_handle);
]])

local C = ffi.C

M.POLLIN  = 1
M.POLLOUT = 2
M.POLLERR = 4
M.POLLHUP = 8

M.ERR_WOULDBLOCK = -2

function M.last_error()
    return C.tcp_last_error()
end

function M.listen(host, port)
    local fd = tonumber(C.tcp_listen(host or "127.0.0.1", port or 0))
    if fd < 0 then
        return nil, nil, "tcp_listen failed (err=" .. tostring(C.tcp_last_error()) .. ")"
    end
    local actual_port = C.tcp_port(fd)
    return fd, actual_port
end

function M.port(fd)
    return C.tcp_port(fd)
end

function M.accept(server_fd)
    local cfd = tonumber(C.tcp_accept(server_fd))
    if cfd == -2 then return nil, "wouldblock" end
    if cfd < 0 then return nil, "error" end
    return cfd
end

function M.connect(host, port)
    local fd = tonumber(C.tcp_connect(host or "127.0.0.1", port))
    if fd < 0 then
        return nil, "tcp_connect failed (err=" .. tostring(C.tcp_last_error()) .. ")"
    end
    return fd
end

local read_scratch = ffi.new("char[16384]")
function M.read(fd, max_len)
    local want = math.min(16384, max_len or 16384)
    local n = C.tcp_read(fd, read_scratch, want)
    if n > 0 then
        return ffi.string(read_scratch, n)
    elseif n == 0 then
        return nil, "eof"
    elseif n == -2 then
        return nil, "wouldblock"
    else
        return nil, "error"
    end
end

function M.write(fd, data, offset)
    offset = offset or 1
    local len = #data - offset + 1
    if len <= 0 then return 0 end
    local ptr = ffi.cast("const char *", data) + (offset - 1)
    local n = C.tcp_write(fd, ptr, len)
    if n >= 0 then
        return n
    elseif n == -2 then
        return nil, "wouldblock"
    else
        return nil, "error"
    end
end

function M.poll(items, timeout_ms)
    local n = #items
    if n == 0 then
        C.tcp_poll(nil, 0, timeout_ms or 0)
        return 0
    end
    local fds = ffi.new("ss_pollfd_t[?]", n)
    for i = 1, n do
        fds[i - 1].fd = items[i].fd
        fds[i - 1].events = items[i].events
        fds[i - 1].revents = 0
    end
    local rc = C.tcp_poll(fds, n, timeout_ms or 0)
    for i = 1, n do
        items[i].revents = fds[i - 1].revents
    end
    return rc
end

function M.close(fd)
    if fd and fd >= 0 then
        return C.tcp_close(fd) == 0
    end
    return true
end

function M.random_hex(nbytes)
    local hex_len = (nbytes or 32) * 2
    local buf = ffi.new("char[?]", hex_len + 1)
    if C.ss_random_hex(buf, hex_len) ~= 0 then
        error("ss_random_hex failed")
    end
    return ffi.string(buf, hex_len)
end

function M.chmod_private(path)
    return C.ss_chmod_private(tostring(path)) == 0
end

-- Async process handle wrapper
local ec_buf = ffi.new("int[1]")
function M.proc_spawn(cmd, stdout_path, stderr_path)
    local h = tonumber(C.ss_proc_spawn(cmd, stdout_path, stderr_path))
    if h <= 0 then return nil end
    return h
end

function M.proc_poll(h)
    local rc = C.ss_proc_poll(h, ec_buf)
    if rc == 1 then return true, nil end
    if rc == 0 then return false, ec_buf[0] end
    return false, -1
end

function M.proc_close(h)
    if h and h > 0 then
        C.ss_proc_close(h)
    end
end

return M
