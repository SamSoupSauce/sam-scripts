/* src/net.c — Cross-platform non-blocking TCP socket shim, poll(), random hex,
 * and non-blocking async process helpers exported for LuaJIT ffi.C.
 */
#ifdef _WIN32
  #define WIN32_LEAN_AND_MEAN
  #include <winsock2.h>
  #include <ws2tcpip.h>
  #include <windows.h>
  #include <wincrypt.h>
  #define SS_WOULDBLOCK(e) ((e) == WSAEWOULDBLOCK)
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
  #include <sys/stat.h>
  #include <sys/types.h>
  #include <sys/wait.h>
  #include <unistd.h>
  #define SS_WOULDBLOCK(e) ((e) == EAGAIN || (e) == EWOULDBLOCK)
#endif

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SS_POLLIN  1
#define SS_POLLOUT 2
#define SS_POLLERR 4
#define SS_POLLHUP 8

typedef struct ss_pollfd {
    int64_t fd;
    int16_t events;
    int16_t revents;
} ss_pollfd_t;

static int g_last_err = 0;

static void net_ensure_init(void) {
#ifdef _WIN32
    static int inited = 0;
    if (!inited) {
        WSADATA wsa;
        WSAStartup(MAKEWORD(2, 2), &wsa);
        inited = 1;
    }
#else
    static int sig_ignored = 0;
    if (!sig_ignored) {
        signal(SIGPIPE, SIG_IGN);
        sig_ignored = 1;
    }
#endif
}

static int set_nonblocking(int64_t fd) {
#ifdef _WIN32
    u_long mode = 1;
    if (ioctlsocket((SOCKET)fd, FIONBIO, &mode) != 0) {
        g_last_err = WSAGetLastError();
        return -1;
    }
    return 0;
#else
    int flags = fcntl((int)fd, F_GETFL, 0);
    if (flags < 0) {
        g_last_err = errno;
        return -1;
    }
    if (fcntl((int)fd, F_SETFL, flags | O_NONBLOCK) != 0) {
        g_last_err = errno;
        return -1;
    }
    return 0;
#endif
}

int tcp_last_error(void) {
    return g_last_err;
}

int64_t tcp_listen(const char *host, int port) {
    net_ensure_init();
    const char *bind_host = (host && host[0]) ? host : "127.0.0.1";

#ifdef _WIN32
    SOCKET fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd == INVALID_SOCKET) {
        g_last_err = WSAGetLastError();
        return -1;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof(yes));
#else
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        g_last_err = errno;
        return -1;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
#endif

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, bind_host, &addr.sin_addr) != 1) {
#ifdef _WIN32
        closesocket(fd);
#else
        close(fd);
#endif
        return -1;
    }

    if (bind((int)fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 ||
        listen((int)fd, 64) != 0) {
#ifdef _WIN32
        g_last_err = WSAGetLastError();
        closesocket(fd);
#else
        g_last_err = errno;
        close(fd);
#endif
        return -1;
    }

    if (set_nonblocking((int64_t)fd) != 0) {
#ifdef _WIN32
        closesocket(fd);
#else
        close(fd);
#endif
        return -1;
    }
    return (int64_t)fd;
}

int tcp_port(int64_t fd) {
    struct sockaddr_in addr;
    socklen_t len = (socklen_t)sizeof(addr);
#ifdef _WIN32
    if (getsockname((SOCKET)fd, (struct sockaddr *)&addr, &len) != 0) return -1;
#else
    if (getsockname((int)fd, (struct sockaddr *)&addr, &len) != 0) return -1;
#endif
    return (int)ntohs(addr.sin_port);
}

int64_t tcp_accept(int64_t server_fd) {
#ifdef _WIN32
    SOCKET cfd = accept((SOCKET)server_fd, NULL, NULL);
    if (cfd == INVALID_SOCKET) {
        int e = WSAGetLastError();
        g_last_err = e;
        return SS_WOULDBLOCK(e) ? -2 : -1;
    }
#else
    int cfd = accept((int)server_fd, NULL, NULL);
    if (cfd < 0) {
        int e = errno;
        g_last_err = e;
        return SS_WOULDBLOCK(e) ? -2 : -1;
    }
#endif
    if (set_nonblocking((int64_t)cfd) != 0) {
#ifdef _WIN32
        closesocket(cfd);
#else
        close(cfd);
#endif
        return -1;
    }
    return (int64_t)cfd;
}

int64_t tcp_connect(const char *host, int port) {
    net_ensure_init();
    const char *dst_host = (host && host[0]) ? host : "127.0.0.1";
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, dst_host, &addr.sin_addr) != 1) {
        return -1;
    }

#ifdef _WIN32
    SOCKET fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd == INVALID_SOCKET) {
        g_last_err = WSAGetLastError();
        return -1;
    }
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        g_last_err = WSAGetLastError();
        closesocket(fd);
        return -1;
    }
#else
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        g_last_err = errno;
        return -1;
    }
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        g_last_err = errno;
        close(fd);
        return -1;
    }
#endif

    if (set_nonblocking((int64_t)fd) != 0) {
#ifdef _WIN32
        closesocket(fd);
#else
        close(fd);
#endif
        return -1;
    }
    return (int64_t)fd;
}

int tcp_read(int64_t fd, char *buf, int len) {
#ifdef _WIN32
    int n = recv((SOCKET)fd, buf, len, 0);
    if (n < 0) {
        int e = WSAGetLastError();
        g_last_err = e;
        return SS_WOULDBLOCK(e) ? -2 : -1;
    }
    return n;
#else
    ssize_t n = recv((int)fd, buf, (size_t)len, 0);
    if (n < 0) {
        int e = errno;
        g_last_err = e;
        return SS_WOULDBLOCK(e) ? -2 : -1;
    }
    return (int)n;
#endif
}

int tcp_write(int64_t fd, const char *buf, int len) {
#ifdef _WIN32
    int n = send((SOCKET)fd, buf, len, 0);
    if (n < 0) {
        int e = WSAGetLastError();
        g_last_err = e;
        return SS_WOULDBLOCK(e) ? -2 : -1;
    }
    return n;
#else
    ssize_t n = send((int)fd, buf, (size_t)len, 0);
    if (n < 0) {
        int e = errno;
        g_last_err = e;
        return SS_WOULDBLOCK(e) ? -2 : -1;
    }
    return (int)n;
#endif
}

int tcp_poll(ss_pollfd_t *fds, int count, int timeout_ms) {
    if (count <= 0 || !fds) {
        if (timeout_ms > 0) {
#ifdef _WIN32
            Sleep((DWORD)timeout_ms);
#else
            poll(NULL, 0, timeout_ms);
#endif
        }
        return 0;
    }

#ifdef _WIN32
    WSAPOLLFD stack_fds[64];
    WSAPOLLFD *pfds = (count <= 64) ? stack_fds : (WSAPOLLFD *)malloc((size_t)count * sizeof(WSAPOLLFD));
    if (!pfds) return -1;
    for (int i = 0; i < count; i++) {
        pfds[i].fd = (SOCKET)fds[i].fd;
        pfds[i].events = 0;
        if (fds[i].events & SS_POLLIN)  pfds[i].events |= POLLRDNORM;
        if (fds[i].events & SS_POLLOUT) pfds[i].events |= POLLWRNORM;
        pfds[i].revents = 0;
    }
    int rc = WSAPoll(pfds, (ULONG)count, timeout_ms);
    if (rc < 0) {
        g_last_err = WSAGetLastError();
        if (pfds != stack_fds) free(pfds);
        return -1;
    }
    for (int i = 0; i < count; i++) {
        short rev = 0;
        if (pfds[i].revents & (POLLRDNORM | POLLRDBAND)) rev |= SS_POLLIN;
        if (pfds[i].revents & POLLWRNORM) rev |= SS_POLLOUT;
        if (pfds[i].revents & POLLERR)    rev |= SS_POLLERR;
        if (pfds[i].revents & POLLHUP)    rev |= SS_POLLHUP;
        if (pfds[i].revents & POLLNVAL)   rev |= SS_POLLERR;
        fds[i].revents = rev;
    }
    if (pfds != stack_fds) free(pfds);
    return rc;
#else
    struct pollfd stack_fds[64];
    struct pollfd *pfds = (count <= 64) ? stack_fds : (struct pollfd *)malloc((size_t)count * sizeof(struct pollfd));
    if (!pfds) return -1;
    for (int i = 0; i < count; i++) {
        pfds[i].fd = (int)fds[i].fd;
        pfds[i].events = 0;
        if (fds[i].events & SS_POLLIN)  pfds[i].events |= POLLIN;
        if (fds[i].events & SS_POLLOUT) pfds[i].events |= POLLOUT;
        pfds[i].revents = 0;
    }
    int rc;
    do {
        rc = poll(pfds, (nfds_t)count, timeout_ms);
    } while (rc < 0 && errno == EINTR);
    if (rc < 0) {
        g_last_err = errno;
        if (pfds != stack_fds) free(pfds);
        return -1;
    }
    for (int i = 0; i < count; i++) {
        short rev = 0;
        if (pfds[i].revents & POLLIN)  rev |= SS_POLLIN;
        if (pfds[i].revents & POLLOUT) rev |= SS_POLLOUT;
        if (pfds[i].revents & (POLLERR | POLLNVAL)) rev |= SS_POLLERR;
        if (pfds[i].revents & POLLHUP) rev |= SS_POLLHUP;
        fds[i].revents = rev;
    }
    if (pfds != stack_fds) free(pfds);
    return rc;
#endif
}

int tcp_close(int64_t fd) {
    if (fd < 0) return 0;
#ifdef _WIN32
    return closesocket((SOCKET)fd) == 0 ? 0 : -1;
#else
    return close((int)fd) == 0 ? 0 : -1;
#endif
}

int ss_random_hex(char *out, int hex_len) {
    if (!out || hex_len <= 0 || (hex_len % 2) != 0) return -1;
    int nbytes = hex_len / 2;
    unsigned char *raw = (unsigned char *)malloc((size_t)nbytes);
    if (!raw) return -1;

    int ok = 0;
#ifdef _WIN32
    HCRYPTPROV hProv = 0;
    if (CryptAcquireContextA(&hProv, NULL, NULL, PROV_RSA_FULL, CRYPT_VERIFYCONTEXT | CRYPT_SILENT)) {
        ok = CryptGenRandom(hProv, (DWORD)nbytes, raw) ? 1 : 0;
        CryptReleaseContext(hProv, 0);
    }
#else
    FILE *f = fopen("/dev/urandom", "rb");
    if (f) {
        ok = (fread(raw, 1, (size_t)nbytes, f) == (size_t)nbytes) ? 1 : 0;
        fclose(f);
    }
#endif
    if (!ok) {
        free(raw);
        return -1;
    }
    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < nbytes; i++) {
        out[i * 2]     = hex[(raw[i] >> 4) & 0x0F];
        out[i * 2 + 1] = hex[raw[i] & 0x0F];
    }
    out[hex_len] = '\0';
    free(raw);
    return 0;
}

int ss_chmod_private(const char *path) {
    if (!path) return -1;
#ifdef _WIN32
    (void)path;
    return 0;
#else
    return chmod(path, 0600);
#endif
}

/* -------------------------------------------------------------------------
 * Non-blocking async process capture (for coroutine-driven curl SSE)
 * ------------------------------------------------------------------------- */
int64_t ss_proc_spawn(const char *cmd, const char *stdout_path, const char *stderr_path) {
    if (!cmd || !stdout_path || !stderr_path) return -1;
#ifdef _WIN32
    SECURITY_ATTRIBUTES sa;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;

    HANDLE hOut = CreateFileA(stdout_path, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
        &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    HANDLE hErr = CreateFileA(stderr_path, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
        &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    HANDLE hNul = CreateFileA("NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
        &sa, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);

    if (hOut == INVALID_HANDLE_VALUE || hErr == INVALID_HANDLE_VALUE) {
        if (hOut != INVALID_HANDLE_VALUE) CloseHandle(hOut);
        if (hErr != INVALID_HANDLE_VALUE) CloseHandle(hErr);
        if (hNul != INVALID_HANDLE_VALUE) CloseHandle(hNul);
        return -1;
    }

    size_t clen = strlen(cmd) + 16;
    char *cmdline = (char *)malloc(clen);
    if (!cmdline) {
        CloseHandle(hOut);
        CloseHandle(hErr);
        if (hNul != INVALID_HANDLE_VALUE) CloseHandle(hNul);
        return -1;
    }
    snprintf(cmdline, clen, "cmd /c %s", cmd);

    STARTUPINFOA si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = (hNul != INVALID_HANDLE_VALUE) ? hNul : GetStdHandle(STD_INPUT_HANDLE);
    si.hStdOutput = hOut;
    si.hStdError = hErr;

    BOOL ok = CreateProcessA(NULL, cmdline, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
    free(cmdline);
    CloseHandle(hOut);
    CloseHandle(hErr);
    if (hNul != INVALID_HANDLE_VALUE) CloseHandle(hNul);
    if (!ok) return -1;

    CloseHandle(pi.hThread);
    return (int64_t)(intptr_t)pi.hProcess;
#else
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        int fd_in = open("/dev/null", O_RDONLY);
        int fd_out = open(stdout_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        int fd_err = open(stderr_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd_in >= 0) { dup2(fd_in, STDIN_FILENO); if (fd_in > 2) close(fd_in); }
        if (fd_out >= 0) { dup2(fd_out, STDOUT_FILENO); if (fd_out > 2) close(fd_out); }
        if (fd_err >= 0) { dup2(fd_err, STDERR_FILENO); if (fd_err > 2) close(fd_err); }
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
    return (int64_t)pid;
#endif
}

int ss_proc_poll(int64_t proc_handle, int *exit_code) {
    if (proc_handle <= 0) return -1;
#ifdef _WIN32
    HANDLE h = (HANDLE)(intptr_t)proc_handle;
    DWORD wr = WaitForSingleObject(h, 0);
    if (wr == WAIT_TIMEOUT) return 1;
    if (wr == WAIT_OBJECT_0) {
        DWORD code = 0;
        GetExitCodeProcess(h, &code);
        if (exit_code) *exit_code = (int)code;
        return 0;
    }
    return -1;
#else
    int st = 0;
    pid_t r = waitpid((pid_t)proc_handle, &st, WNOHANG);
    if (r == 0) return 1;
    if (r > 0) {
        if (exit_code) {
            *exit_code = WIFEXITED(st) ? WEXITSTATUS(st) : 128;
        }
        return 0;
    }
    return -1;
#endif
}

void ss_proc_close(int64_t proc_handle) {
    if (proc_handle <= 0) return;
#ifdef _WIN32
    HANDLE h = (HANDLE)(intptr_t)proc_handle;
    if (WaitForSingleObject(h, 0) == WAIT_TIMEOUT) {
        TerminateProcess(h, 1);
        WaitForSingleObject(h, 500);
    }
    CloseHandle(h);
#else
    pid_t pid = (pid_t)proc_handle;
    int st = 0;
    if (waitpid(pid, &st, WNOHANG) == 0) {
        kill(pid, SIGTERM);
        waitpid(pid, &st, 0);
    }
#endif
}
