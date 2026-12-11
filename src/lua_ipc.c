/* src/lua_ipc.c — Cross-platform TCP loopback IPC + detached daemon spawner for LuaJIT */
#ifdef _WIN32
  #define WIN32_LEAN_AND_MEAN
  #include <winsock2.h>
  #include <ws2tcpip.h>
  #include <windows.h>
  typedef SOCKET sock_t;
  #define BAD_SOCK INVALID_SOCKET
  #define CLOSESOCK(s) closesocket(s)
#else
  #ifndef _POSIX_C_SOURCE
  #define _POSIX_C_SOURCE 200809L
  #endif
  #include <arpa/inet.h>
  #include <errno.h>
  #include <fcntl.h>
  #include <netinet/in.h>
  #include <poll.h>
  #include <signal.h>
  #include <sys/socket.h>
  #include <sys/types.h>
  #include <sys/wait.h>
  #include <time.h>
  #include <unistd.h>
  #ifdef __APPLE__
    #include <mach-o/dyld.h>
  #endif
  typedef int sock_t;
  #define BAD_SOCK (-1)
  #define CLOSESOCK(s) close(s)
#endif

#include <lua.h>
#include <lauxlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define IPC_SOCK_MT "ss.ipc.socket"
#define IPC_MAX_LINE (16 * 1024 * 1024)

typedef struct {
    sock_t fd;
    int closed;
    char *rbuf;
    size_t rlen;
    size_t rcap;
} ipc_sock_t;

static void ensure_wsa(void) {
#ifdef _WIN32
    static int inited = 0;
    if (!inited) {
        WSADATA wsa;
        WSAStartup(MAKEWORD(2, 2), &wsa);
        inited = 1;
    }
#endif
}

static ipc_sock_t *push_sock(lua_State *L, sock_t fd) {
    ipc_sock_t *s = (ipc_sock_t *)lua_newuserdata(L, sizeof(ipc_sock_t));
    s->fd = fd;
    s->closed = 0;
    s->rbuf = NULL;
    s->rlen = 0;
    s->rcap = 0;
    luaL_getmetatable(L, IPC_SOCK_MT);
    lua_setmetatable(L, -2);
    return s;
}

static ipc_sock_t *check_sock(lua_State *L, int idx) {
    return (ipc_sock_t *)luaL_checkudata(L, idx, IPC_SOCK_MT);
}

static void close_sock_internal(ipc_sock_t *s) {
    if (!s->closed && s->fd != BAD_SOCK) {
        CLOSESOCK(s->fd);
        s->fd = BAD_SOCK;
    }
    s->closed = 1;
    free(s->rbuf);
    s->rbuf = NULL;
    s->rlen = 0;
    s->rcap = 0;
}

static int l_sock_gc(lua_State *L) {
    ipc_sock_t *s = check_sock(L, 1);
    close_sock_internal(s);
    return 0;
}

static int l_sock_close(lua_State *L) {
    ipc_sock_t *s = check_sock(L, 1);
    close_sock_internal(s);
    lua_pushboolean(L, 1);
    return 1;
}

static int wait_readable(sock_t fd, int timeout_ms) {
#ifdef _WIN32
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(fd, &rfds);
    struct timeval tv;
    struct timeval *ptv = NULL;
    if (timeout_ms >= 0) {
        tv.tv_sec = timeout_ms / 1000;
        tv.tv_usec = (timeout_ms % 1000) * 1000;
        ptv = &tv;
    }
    int rc = select(0, &rfds, NULL, NULL, ptv);
    if (rc == SOCKET_ERROR) return -1;
    return rc;
#else
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    int rc;
    do {
        rc = poll(&pfd, 1, timeout_ms);
    } while (rc < 0 && errno == EINTR);
    return rc;
#endif
}

/* ipc.listen(host, port) -> (server_sock, bound_port) | (nil, err) */
static int l_listen(lua_State *L) {
    ensure_wsa();
    const char *host = luaL_optstring(L, 1, "127.0.0.1");
    int port = (int)luaL_optinteger(L, 2, 0);

    sock_t fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd == BAD_SOCK) {
        lua_pushnil(L);
        lua_pushstring(L, "socket() failed");
        return 2;
    }

    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((unsigned short)port);
    if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) {
        CLOSESOCK(fd);
        lua_pushnil(L);
        lua_pushstring(L, "invalid IPv4 host");
        return 2;
    }

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        CLOSESOCK(fd);
        lua_pushnil(L);
        lua_pushstring(L, "bind() failed");
        return 2;
    }

    if (listen(fd, 16) != 0) {
        CLOSESOCK(fd);
        lua_pushnil(L);
        lua_pushstring(L, "listen() failed");
        return 2;
    }

    struct sockaddr_in bound;
    socklen_t blen = (socklen_t)sizeof(bound);
    if (getsockname(fd, (struct sockaddr *)&bound, &blen) != 0) {
        CLOSESOCK(fd);
        lua_pushnil(L);
        lua_pushstring(L, "getsockname() failed");
        return 2;
    }

    push_sock(L, fd);
    lua_pushinteger(L, (lua_Integer)ntohs(bound.sin_port));
    return 2;
}

/* ipc.accept(server_sock, timeout_ms) -> client_sock | (nil, "timeout"|"error") */
static int l_accept(lua_State *L) {
    ipc_sock_t *srv = check_sock(L, 1);
    int timeout_ms = (int)luaL_optinteger(L, 2, -1);
    if (srv->closed || srv->fd == BAD_SOCK) {
        lua_pushnil(L);
        lua_pushstring(L, "closed");
        return 2;
    }

    int wr = wait_readable(srv->fd, timeout_ms);
    if (wr == 0) {
        lua_pushnil(L);
        lua_pushstring(L, "timeout");
        return 2;
    }
    if (wr < 0) {
        lua_pushnil(L);
        lua_pushstring(L, "poll failed");
        return 2;
    }

    sock_t cfd = accept(srv->fd, NULL, NULL);
    if (cfd == BAD_SOCK) {
        lua_pushnil(L);
        lua_pushstring(L, "accept failed");
        return 2;
    }
    push_sock(L, cfd);
    return 1;
}

/* ipc.connect(host, port, timeout_ms) -> client_sock | (nil, err) */
static int l_connect(lua_State *L) {
    ensure_wsa();
    const char *host = luaL_optstring(L, 1, "127.0.0.1");
    int port = (int)luaL_checkinteger(L, 2);
    int timeout_ms = (int)luaL_optinteger(L, 3, 1000);
    (void)timeout_ms;

    sock_t fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd == BAD_SOCK) {
        lua_pushnil(L);
        lua_pushstring(L, "socket() failed");
        return 2;
    }

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((unsigned short)port);
    if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) {
        CLOSESOCK(fd);
        lua_pushnil(L);
        lua_pushstring(L, "invalid host");
        return 2;
    }

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        CLOSESOCK(fd);
        lua_pushnil(L);
        lua_pushstring(L, "connect() failed");
        return 2;
    }

    push_sock(L, fd);
    return 1;
}

/* ipc.send_line(sock, line) -> true | (nil, err) */
static int l_send_line(lua_State *L) {
    ipc_sock_t *s = check_sock(L, 1);
    size_t len = 0;
    const char *data = luaL_checklstring(L, 2, &len);
    if (s->closed || s->fd == BAD_SOCK) {
        lua_pushnil(L);
        lua_pushstring(L, "closed");
        return 2;
    }

    size_t sent = 0;
    while (sent < len) {
        int n = (int)send(s->fd, data + sent, (int)(len - sent), 0);
        if (n <= 0) {
            lua_pushnil(L);
            lua_pushstring(L, "send failed");
            return 2;
        }
        sent += (size_t)n;
    }
    if (len == 0 || data[len - 1] != '\n') {
        char nl = '\n';
        if (send(s->fd, &nl, 1, 0) != 1) {
            lua_pushnil(L);
            lua_pushstring(L, "send newline failed");
            return 2;
        }
    }
    lua_pushboolean(L, 1);
    return 1;
}

/* ipc.recv_line(sock, timeout_ms) -> line | (nil, "timeout"|"eof"|"error") */
static int l_recv_line(lua_State *L) {
    ipc_sock_t *s = check_sock(L, 1);
    int timeout_ms = (int)luaL_optinteger(L, 2, -1);
    if (s->closed || s->fd == BAD_SOCK) {
        lua_pushnil(L);
        lua_pushstring(L, "closed");
        return 2;
    }

    while (1) {
        if (s->rbuf && s->rlen > 0) {
            char *nl = (char *)memchr(s->rbuf, '\n', s->rlen);
            if (nl) {
                size_t idx = (size_t)(nl - s->rbuf);
                size_t line_len = idx;
                if (line_len > 0 && s->rbuf[line_len - 1] == '\r') {
                    line_len--;
                }
                lua_pushlstring(L, s->rbuf, line_len);
                size_t rem = s->rlen - (idx + 1);
                if (rem > 0) {
                    memmove(s->rbuf, s->rbuf + idx + 1, rem);
                }
                s->rlen = rem;
                return 1;
            }
        }

        int wr = wait_readable(s->fd, timeout_ms);
        if (wr == 0) {
            lua_pushnil(L);
            lua_pushstring(L, "timeout");
            return 2;
        }
        if (wr < 0) {
            lua_pushnil(L);
            lua_pushstring(L, "poll failed");
            return 2;
        }

        char tmp[4096];
        int n = (int)recv(s->fd, tmp, (int)sizeof(tmp), 0);
        if (n == 0) {
            if (s->rlen > 0) {
                size_t line_len = s->rlen;
                if (line_len > 0 && s->rbuf[line_len - 1] == '\r') line_len--;
                lua_pushlstring(L, s->rbuf, line_len);
                s->rlen = 0;
                return 1;
            }
            lua_pushnil(L);
            lua_pushstring(L, "eof");
            return 2;
        }
        if (n < 0) {
            lua_pushnil(L);
            lua_pushstring(L, "recv failed");
            return 2;
        }

        if (s->rlen + (size_t)n > IPC_MAX_LINE) {
            lua_pushnil(L);
            lua_pushstring(L, "line too large");
            return 2;
        }
        if (s->rlen + (size_t)n > s->rcap) {
            size_t ncap = s->rcap ? s->rcap * 2 : 8192;
            while (ncap < s->rlen + (size_t)n) ncap *= 2;
            char *nb = (char *)realloc(s->rbuf, ncap);
            if (!nb) {
                lua_pushnil(L);
                lua_pushstring(L, "out of memory");
                return 2;
            }
            s->rbuf = nb;
            s->rcap = ncap;
        }
        memcpy(s->rbuf + s->rlen, tmp, (size_t)n);
        s->rlen += (size_t)n;
    }
}

static int l_getpid(lua_State *L) {
#ifdef _WIN32
    lua_pushinteger(L, (lua_Integer)GetCurrentProcessId());
#else
    lua_pushinteger(L, (lua_Integer)getpid());
#endif
    return 1;
}

static int l_is_pid_alive(lua_State *L) {
    long long pid = (long long)luaL_checkinteger(L, 1);
    if (pid <= 0) {
        lua_pushboolean(L, 0);
        return 1;
    }
#ifdef _WIN32
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
    if (!h) {
        lua_pushboolean(L, 0);
        return 1;
    }
    DWORD code = 0;
    BOOL ok = GetExitCodeProcess(h, &code);
    CloseHandle(h);
    lua_pushboolean(L, ok && code == STILL_ACTIVE);
#else
    int rc = kill((pid_t)pid, 0);
    lua_pushboolean(L, (rc == 0 || errno == EPERM) ? 1 : 0);
#endif
    return 1;
}

static int l_sleep_ms(lua_State *L) {
    int ms = (int)luaL_optinteger(L, 1, 0);
    if (ms > 0) {
#ifdef _WIN32
        Sleep((DWORD)ms);
#else
        struct timespec ts;
        ts.tv_sec = ms / 1000;
        ts.tv_nsec = (long)(ms % 1000) * 1000000L;
        nanosleep(&ts, NULL);
#endif
    }
    return 0;
}

static int l_exe_path(lua_State *L) {
    char buf[4096];
#ifdef _WIN32
    DWORD n = GetModuleFileNameA(NULL, buf, (DWORD)sizeof(buf));
    if (n > 0 && n < sizeof(buf)) {
        lua_pushlstring(L, buf, (size_t)n);
        return 1;
    }
#elif defined(__APPLE__)
    uint32_t sz = (uint32_t)sizeof(buf);
    if (_NSGetExecutablePath(buf, &sz) == 0) {
        lua_pushstring(L, buf);
        return 1;
    }
#else
    ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
    if (n > 0) {
        buf[n] = '\0';
        lua_pushstring(L, buf);
        return 1;
    }
#endif
    lua_pushnil(L);
    return 1;
}

/* ipc.spawn_daemon(exe_path, args_array) -> true | (nil, err) */
static int l_spawn_daemon(lua_State *L) {
    const char *exe = luaL_checkstring(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    size_t argc = lua_objlen(L, 2);

#ifdef _WIN32
    /* Build quoted command line for CreateProcessA */
    size_t cap = strlen(exe) + 32;
    for (size_t i = 1; i <= argc; i++) {
        lua_rawgeti(L, 2, (int)i);
        const char *a = lua_tostring(L, -1);
        cap += (a ? strlen(a) : 0) + 8;
        lua_pop(L, 1);
    }
    char *cmd = (char *)malloc(cap);
    if (!cmd) {
        lua_pushnil(L);
        lua_pushstring(L, "out of memory");
        return 2;
    }
    size_t pos = (size_t)snprintf(cmd, cap, "\"%s\"", exe);
    for (size_t i = 1; i <= argc; i++) {
        lua_rawgeti(L, 2, (int)i);
        const char *a = lua_tostring(L, -1);
        if (a) {
            pos += (size_t)snprintf(cmd + pos, cap - pos, " \"%s\"", a);
        }
        lua_pop(L, 1);
    }

    SECURITY_ATTRIBUTES sa;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE hNul = CreateFileA("NUL", GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);

    STARTUPINFOA si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    if (hNul != INVALID_HANDLE_VALUE) {
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdInput = hNul;
        si.hStdOutput = hNul;
        si.hStdError = hNul;
    }

    DWORD flags = DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW;
    BOOL ok = CreateProcessA(exe, cmd, NULL, NULL, (hNul != INVALID_HANDLE_VALUE) ? TRUE : FALSE,
        flags, NULL, NULL, &si, &pi);

    free(cmd);
    if (hNul != INVALID_HANDLE_VALUE) CloseHandle(hNul);
    if (!ok) {
        lua_pushnil(L);
        lua_pushfstring(L, "CreateProcessA failed (%d)", (int)GetLastError());
        return 2;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    lua_pushboolean(L, 1);
    return 1;
#else
    char **argv = (char **)calloc(argc + 2, sizeof(char *));
    if (!argv) {
        lua_pushnil(L);
        lua_pushstring(L, "out of memory");
        return 2;
    }
    argv[0] = (char *)exe;
    for (size_t i = 1; i <= argc; i++) {
        lua_rawgeti(L, 2, (int)i);
        argv[i] = (char *)lua_tostring(L, -1);
        lua_pop(L, 1);
    }
    argv[argc + 1] = NULL;

    pid_t p1 = fork();
    if (p1 < 0) {
        free(argv);
        lua_pushnil(L);
        lua_pushstring(L, "fork() failed");
        return 2;
    }
    if (p1 == 0) {
        if (setsid() < 0) _exit(127);
        pid_t p2 = fork();
        if (p2 < 0) _exit(127);
        if (p2 > 0) _exit(0);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        execvp(exe, argv);
        _exit(127);
    }
    int st = 0;
    waitpid(p1, &st, 0);
    free(argv);
    lua_pushboolean(L, 1);
    return 1;
#endif
}

static const luaL_Reg sock_methods[] = {
    { "close", l_sock_close },
    { NULL, NULL }
};

static const luaL_Reg ipc_funcs[] = {
    { "listen",       l_listen },
    { "accept",       l_accept },
    { "connect",      l_connect },
    { "send_line",    l_send_line },
    { "recv_line",    l_recv_line },
    { "close",        l_sock_close },
    { "getpid",       l_getpid },
    { "is_pid_alive", l_is_pid_alive },
    { "sleep_ms",     l_sleep_ms },
    { "exe_path",     l_exe_path },
    { "spawn_daemon", l_spawn_daemon },
    { NULL, NULL }
};

int luaopen_ipc(lua_State *L) {
    luaL_newmetatable(L, IPC_SOCK_MT);
    lua_pushcfunction(L, l_sock_gc);
    lua_setfield(L, -2, "__gc");
    lua_pushvalue(L, -1);
    lua_setfield(L, -2, "__index");
    luaL_register(L, NULL, sock_methods);
    lua_pop(L, 1);

    luaL_register(L, "ipc", ipc_funcs);
    return 1;
}
