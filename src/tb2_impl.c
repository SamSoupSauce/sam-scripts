/* src/tb2_impl.c — Static termbox2 implementation (32-bit TrueColor attrs).
 * On POSIX (Linux/macOS/Android), compiles upstream include/termbox2.h directly.
 * On Windows (_WIN32), provides a native Win32 Console + VT TrueColor backend
 * matching the exact termbox2 TB_OPT_ATTR_W=32 ABI.
 */

#ifndef _WIN32

#define TB_IMPL
#define TB_OPT_ATTR_W 32
#include "termbox2.h"

#else /* _WIN32 */

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <errno.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define TB_VERSION_STR "3.0.0-dev"
#define TB_OPT_ATTR_W 32
#define TB_OPT_PRINTF_BUF 4096

/* Key constants */
#define TB_KEY_CTRL_TILDE       0x00
#define TB_KEY_CTRL_2           0x00
#define TB_KEY_CTRL_A           0x01
#define TB_KEY_CTRL_B           0x02
#define TB_KEY_CTRL_C           0x03
#define TB_KEY_CTRL_D           0x04
#define TB_KEY_CTRL_E           0x05
#define TB_KEY_CTRL_F           0x06
#define TB_KEY_CTRL_G           0x07
#define TB_KEY_BACKSPACE        0x08
#define TB_KEY_CTRL_H           0x08
#define TB_KEY_TAB              0x09
#define TB_KEY_CTRL_I           0x09
#define TB_KEY_CTRL_J           0x0a
#define TB_KEY_CTRL_K           0x0b
#define TB_KEY_CTRL_L           0x0c
#define TB_KEY_ENTER            0x0d
#define TB_KEY_CTRL_M           0x0d
#define TB_KEY_CTRL_N           0x0e
#define TB_KEY_CTRL_O           0x0f
#define TB_KEY_CTRL_P           0x10
#define TB_KEY_CTRL_Q           0x11
#define TB_KEY_CTRL_R           0x12
#define TB_KEY_CTRL_S           0x13
#define TB_KEY_CTRL_T           0x14
#define TB_KEY_CTRL_U           0x15
#define TB_KEY_CTRL_V           0x16
#define TB_KEY_CTRL_W           0x17
#define TB_KEY_CTRL_X           0x18
#define TB_KEY_CTRL_Y           0x19
#define TB_KEY_CTRL_Z           0x1a
#define TB_KEY_ESC              0x1b
#define TB_KEY_CTRL_LSQ_BRACKET 0x1b
#define TB_KEY_CTRL_3           0x1b
#define TB_KEY_CTRL_4           0x1c
#define TB_KEY_CTRL_BACKSLASH   0x1c
#define TB_KEY_CTRL_5           0x1d
#define TB_KEY_CTRL_RSQ_BRACKET 0x1d
#define TB_KEY_CTRL_6           0x1e
#define TB_KEY_CTRL_7           0x1f
#define TB_KEY_CTRL_SLASH       0x1f
#define TB_KEY_CTRL_UNDERSCORE  0x1f
#define TB_KEY_SPACE            0x20
#define TB_KEY_BACKSPACE2       0x7f
#define TB_KEY_CTRL_8           0x7f

#define TB_KEY_F1               (0xffff - 0)
#define TB_KEY_F2               (0xffff - 1)
#define TB_KEY_F3               (0xffff - 2)
#define TB_KEY_F4               (0xffff - 3)
#define TB_KEY_F5               (0xffff - 4)
#define TB_KEY_F6               (0xffff - 5)
#define TB_KEY_F7               (0xffff - 6)
#define TB_KEY_F8               (0xffff - 7)
#define TB_KEY_F9               (0xffff - 8)
#define TB_KEY_F10              (0xffff - 9)
#define TB_KEY_F11              (0xffff - 10)
#define TB_KEY_F12              (0xffff - 11)
#define TB_KEY_INSERT           (0xffff - 12)
#define TB_KEY_DELETE           (0xffff - 13)
#define TB_KEY_HOME             (0xffff - 14)
#define TB_KEY_END              (0xffff - 15)
#define TB_KEY_PGUP             (0xffff - 16)
#define TB_KEY_PGDN             (0xffff - 17)
#define TB_KEY_ARROW_UP         (0xffff - 18)
#define TB_KEY_ARROW_DOWN       (0xffff - 19)
#define TB_KEY_ARROW_LEFT       (0xffff - 20)
#define TB_KEY_ARROW_RIGHT      (0xffff - 21)
#define TB_KEY_BACK_TAB         (0xffff - 22)
#define TB_KEY_MOUSE_LEFT       (0xffff - 23)
#define TB_KEY_MOUSE_RIGHT      (0xffff - 24)
#define TB_KEY_MOUSE_MIDDLE     (0xffff - 25)
#define TB_KEY_MOUSE_RELEASE    (0xffff - 26)
#define TB_KEY_MOUSE_WHEEL_UP   (0xffff - 27)
#define TB_KEY_MOUSE_WHEEL_DOWN (0xffff - 28)

/* Colors & attributes (TB_OPT_ATTR_W == 32) */
#define TB_DEFAULT   0x00000000U
#define TB_BLACK     0x00000001U
#define TB_RED       0x00000002U
#define TB_GREEN     0x00000003U
#define TB_YELLOW    0x00000004U
#define TB_BLUE      0x00000005U
#define TB_MAGENTA   0x00000006U
#define TB_CYAN      0x00000007U
#define TB_WHITE     0x00000008U

#define TB_BOLD      0x01000000U
#define TB_UNDERLINE 0x02000000U
#define TB_REVERSE   0x04000000U
#define TB_ITALIC    0x08000000U
#define TB_BLINK     0x10000000U
#define TB_HI_BLACK  0x20000000U
#define TB_BRIGHT    0x40000000U
#define TB_DIM       0x80000000U

/* Event types */
#define TB_EVENT_KEY    1
#define TB_EVENT_RESIZE 2
#define TB_EVENT_MOUSE  3

/* Modifiers */
#define TB_MOD_ALT    1
#define TB_MOD_CTRL   2
#define TB_MOD_SHIFT  4
#define TB_MOD_MOTION 8

/* Input modes */
#define TB_INPUT_CURRENT 0
#define TB_INPUT_ESC     1
#define TB_INPUT_ALT     2
#define TB_INPUT_MOUSE   4

/* Output modes */
#define TB_OUTPUT_CURRENT   0
#define TB_OUTPUT_NORMAL    1
#define TB_OUTPUT_256       2
#define TB_OUTPUT_216       3
#define TB_OUTPUT_GRAYSCALE 4
#define TB_OUTPUT_TRUECOLOR 5

/* Return codes */
#define TB_OK               0
#define TB_ERR             -1
#define TB_ERR_NEED_MORE   -2
#define TB_ERR_INIT_ALREADY -3
#define TB_ERR_INIT_OPEN   -4
#define TB_ERR_MEM         -5
#define TB_ERR_NO_EVENT    -6
#define TB_ERR_NO_TERM     -7
#define TB_ERR_NOT_INIT    -8
#define TB_ERR_OUT_OF_BOUNDS -9
#define TB_ERR_READ        -10

typedef uint32_t uintattr_t;

struct tb_cell {
    uint32_t ch;
    uintattr_t fg;
    uintattr_t bg;
};

struct tb_event {
    uint8_t type;
    uint8_t mod;
    uint16_t key;
    uint32_t ch;
    int32_t w;
    int32_t h;
    int32_t x;
    int32_t y;
};

struct tb_init_opts {
    size_t size;
    const char *ttypath;
    int ttyfd;
    int rfd, wfd;
    uintmax_t reserved;
};

static struct {
    int initialized;
    int is_tty;
    HANDLE h_in;
    HANDLE h_out;
    int own_handles;
    DWORD orig_in_mode;
    DWORD orig_out_mode;
    UINT orig_out_cp;
    UINT orig_in_cp;
    int width;
    int height;
    struct tb_cell *back;
    struct tb_cell *front;
    uintattr_t clear_fg;
    uintattr_t clear_bg;
    int cursor_x;
    int cursor_y;
    int input_mode;
    int output_mode;
    int last_errno;
    DWORD prev_mouse_buttons;
    uint16_t pending_high_surrogate;
    char *out_buf;
    size_t out_len;
    size_t out_cap;
} g_tb = {0};

static int out_reserve(size_t extra) {
    if (g_tb.out_len + extra <= g_tb.out_cap) return 1;
    size_t new_cap = g_tb.out_cap ? g_tb.out_cap * 2 : 16384;
    while (new_cap < g_tb.out_len + extra) new_cap *= 2;
    char *p = (char *)realloc(g_tb.out_buf, new_cap);
    if (!p) return 0;
    g_tb.out_buf = p;
    g_tb.out_cap = new_cap;
    return 1;
}

static void out_append(const char *s, size_t n) {
    if (n == 0 || !out_reserve(n)) return;
    memcpy(g_tb.out_buf + g_tb.out_len, s, n);
    g_tb.out_len += n;
}

static void out_append_str(const char *s) {
    out_append(s, strlen(s));
}

static void out_append_fmt(const char *fmt, ...) {
    char tmp[128];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    if (n > 0) {
        size_t len = (size_t)n < sizeof(tmp) ? (size_t)n : sizeof(tmp) - 1;
        out_append(tmp, len);
    }
}

static void out_flush(void) {
    if (g_tb.out_len == 0) return;
    if (g_tb.is_tty && g_tb.h_out != INVALID_HANDLE_VALUE) {
        DWORD written = 0;
        WriteFile(g_tb.h_out, g_tb.out_buf, (DWORD)g_tb.out_len, &written, NULL);
    }
    g_tb.out_len = 0;
}

int tb_utf8_char_length(char c) {
    unsigned char u = (unsigned char)c;
    if (u < 0x80) return 1;
    if ((u & 0xE0) == 0xC0) return 2;
    if ((u & 0xF0) == 0xE0) return 3;
    if ((u & 0xF8) == 0xF0) return 4;
    if ((u & 0xFC) == 0xF8) return 5;
    if ((u & 0xFE) == 0xFC) return 6;
    return 1;
}

int tb_utf8_char_to_unicode(uint32_t *out, const char *c) {
    if (!c || *c == '\0') return 0;
    const unsigned char *s = (const unsigned char *)c;
    unsigned char u = s[0];
    if (u < 0x80) {
        *out = u;
        return 1;
    }
    int len = tb_utf8_char_length(c[0]);
    uint32_t cp = 0;
    if (len == 2) cp = u & 0x1F;
    else if (len == 3) cp = u & 0x0F;
    else if (len == 4) cp = u & 0x07;
    else {
        *out = 0xFFFD;
        return 1;
    }
    for (int i = 1; i < len; i++) {
        if (s[i] == '\0') return -i;
        if ((s[i] & 0xC0) != 0x80) {
            *out = 0xFFFD;
            return 1;
        }
        cp = (cp << 6) | (s[i] & 0x3F);
    }
    *out = cp;
    return len;
}

int tb_utf8_unicode_to_char(char *out, uint32_t c) {
    int len = 0;
    if (c < 0x80) {
        out[0] = (char)c;
        len = 1;
    } else if (c < 0x800) {
        out[0] = (char)(0xC0 | (c >> 6));
        out[1] = (char)(0x80 | (c & 0x3F));
        len = 2;
    } else if (c < 0x10000) {
        out[0] = (char)(0xE0 | (c >> 12));
        out[1] = (char)(0x80 | ((c >> 6) & 0x3F));
        out[2] = (char)(0x80 | (c & 0x3F));
        len = 3;
    } else {
        out[0] = (char)(0xF0 | (c >> 18));
        out[1] = (char)(0x80 | ((c >> 12) & 0x3F));
        out[2] = (char)(0x80 | ((c >> 6) & 0x3F));
        out[3] = (char)(0x80 | (c & 0x3F));
        len = 4;
    }
    out[len] = '\0';
    return len;
}

static int query_console_size(int *w, int *h) {
    if (!g_tb.is_tty || g_tb.h_out == INVALID_HANDLE_VALUE) {
        *w = g_tb.width > 0 ? g_tb.width : 80;
        *h = g_tb.height > 0 ? g_tb.height : 24;
        return 1;
    }
    CONSOLE_SCREEN_BUFFER_INFO csbi;
    if (!GetConsoleScreenBufferInfo(g_tb.h_out, &csbi)) {
        return 0;
    }
    int cw = (int)(csbi.srWindow.Right - csbi.srWindow.Left + 1);
    int ch = (int)(csbi.srWindow.Bottom - csbi.srWindow.Top + 1);
    if (cw < 1) cw = 1;
    if (ch < 1) ch = 1;
    *w = cw;
    *h = ch;
    return 1;
}

static int alloc_cells(int w, int h) {
    size_t count = (size_t)w * (size_t)h;
    struct tb_cell *nb = (struct tb_cell *)calloc(count, sizeof(struct tb_cell));
    struct tb_cell *nf = (struct tb_cell *)calloc(count, sizeof(struct tb_cell));
    if (!nb || !nf) {
        free(nb);
        free(nf);
        return 0;
    }
    free(g_tb.back);
    free(g_tb.front);
    g_tb.back = nb;
    g_tb.front = nf;
    g_tb.width = w;
    g_tb.height = h;
    for (size_t i = 0; i < count; i++) {
        g_tb.back[i].ch = ' ';
        g_tb.back[i].fg = g_tb.clear_fg;
        g_tb.back[i].bg = g_tb.clear_bg;
        g_tb.front[i].ch = 0xFFFFFFFFU; /* force full redraw */
    }
    return 1;
}

static int update_size_if_needed(void) {
    int nw = 0, nh = 0;
    if (!query_console_size(&nw, &nh)) return TB_ERR;
    if (nw != g_tb.width || nh != g_tb.height) {
        if (!alloc_cells(nw, nh)) return TB_ERR_MEM;
    }
    return TB_OK;
}

int tb_init_ex(const struct tb_init_opts *o) {
    if (g_tb.initialized) return TB_ERR_INIT_ALREADY;
    memset(&g_tb, 0, sizeof(g_tb));
    g_tb.h_in = INVALID_HANDLE_VALUE;
    g_tb.h_out = INVALID_HANDLE_VALUE;
    g_tb.cursor_x = -1;
    g_tb.cursor_y = -1;
    g_tb.input_mode = TB_INPUT_ESC;
    g_tb.output_mode = TB_OUTPUT_NORMAL;

    int allow_non_tty = (o && o->ttypath && o->ttypath[0] != '\0');
    if (allow_non_tty && _stricmp(o->ttypath, "NUL") == 0) {
        /* Explicit headless virtual terminal mode for testing */
        g_tb.is_tty = 0;
        g_tb.width = 80;
        g_tb.height = 24;
        if (!alloc_cells(80, 24)) return TB_ERR_MEM;
        g_tb.initialized = 1;
        return TB_OK;
    }

    if (!allow_non_tty) {
        HANDLE std_in = GetStdHandle(STD_INPUT_HANDLE);
        HANDLE std_out = GetStdHandle(STD_OUTPUT_HANDLE);
        DWORD sm_in = 0, sm_out = 0;
        if (std_in == INVALID_HANDLE_VALUE || std_out == INVALID_HANDLE_VALUE ||
            GetFileType(std_in) != FILE_TYPE_CHAR || GetFileType(std_out) != FILE_TYPE_CHAR ||
            !GetConsoleMode(std_in, &sm_in) || !GetConsoleMode(std_out, &sm_out)) {
            return TB_ERR_NO_TERM;
        }
    }

    HANDLE hin = CreateFileW(L"CONIN$", GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    HANDLE hout = CreateFileW(L"CONOUT$", GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);

    if (hin != INVALID_HANDLE_VALUE && hout != INVALID_HANDLE_VALUE) {
        g_tb.h_in = hin;
        g_tb.h_out = hout;
        g_tb.own_handles = 1;
    } else {
        if (hin != INVALID_HANDLE_VALUE) CloseHandle(hin);
        if (hout != INVALID_HANDLE_VALUE) CloseHandle(hout);
        g_tb.h_in = GetStdHandle(STD_INPUT_HANDLE);
        g_tb.h_out = GetStdHandle(STD_OUTPUT_HANDLE);
        g_tb.own_handles = 0;
    }

    DWORD tmp_in = 0, tmp_out = 0;
    CONSOLE_SCREEN_BUFFER_INFO csbi;
    if (g_tb.h_in == INVALID_HANDLE_VALUE || g_tb.h_out == INVALID_HANDLE_VALUE ||
        !GetConsoleMode(g_tb.h_in, &tmp_in) || !GetConsoleMode(g_tb.h_out, &tmp_out) ||
        !GetConsoleScreenBufferInfo(g_tb.h_out, &csbi)) {
        if (allow_non_tty) {
            if (g_tb.own_handles) {
                if (g_tb.h_in != INVALID_HANDLE_VALUE) CloseHandle(g_tb.h_in);
                if (g_tb.h_out != INVALID_HANDLE_VALUE) CloseHandle(g_tb.h_out);
            }
            g_tb.h_in = INVALID_HANDLE_VALUE;
            g_tb.h_out = INVALID_HANDLE_VALUE;
            g_tb.own_handles = 0;
            g_tb.is_tty = 0;
            if (!alloc_cells(80, 24)) return TB_ERR_MEM;
            g_tb.initialized = 1;
            return TB_OK;
        }
        g_tb.last_errno = (int)GetLastError();
        if (g_tb.own_handles) {
            if (g_tb.h_in != INVALID_HANDLE_VALUE) CloseHandle(g_tb.h_in);
            if (g_tb.h_out != INVALID_HANDLE_VALUE) CloseHandle(g_tb.h_out);
        }
        return TB_ERR_NO_TERM;
    }

    g_tb.is_tty = 1;
    g_tb.orig_in_mode = tmp_in;
    g_tb.orig_out_mode = tmp_out;
    g_tb.orig_out_cp = GetConsoleOutputCP();
    g_tb.orig_in_cp = GetConsoleCP();

    SetConsoleOutputCP(CP_UTF8);
    SetConsoleCP(CP_UTF8);

    DWORD new_out = tmp_out | ENABLE_VIRTUAL_TERMINAL_PROCESSING | DISABLE_NEWLINE_AUTO_RETURN;
    SetConsoleMode(g_tb.h_out, new_out);

    DWORD new_in = (tmp_in & ~(ENABLE_PROCESSED_INPUT | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_QUICK_EDIT_MODE))
                 | ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS;
    SetConsoleMode(g_tb.h_in, new_in);

    int w = 80, h = 24;
    query_console_size(&w, &h);
    if (!alloc_cells(w, h)) {
        SetConsoleMode(g_tb.h_in, g_tb.orig_in_mode);
        SetConsoleMode(g_tb.h_out, g_tb.orig_out_mode);
        if (g_tb.own_handles) {
            CloseHandle(g_tb.h_in);
            CloseHandle(g_tb.h_out);
        }
        return TB_ERR_MEM;
    }

    out_append_str("\x1b[?1049h\x1b[0m\x1b[2J\x1b[H\x1b[?25l");
    out_flush();

    g_tb.initialized = 1;
    return TB_OK;
}

int tb_init(void) {
    struct tb_init_opts o = { sizeof(struct tb_init_opts), NULL, -1, -1, -1, 0 };
    return tb_init_ex(&o);
}

int tb_init_file(const char *path) {
    struct tb_init_opts o = { sizeof(struct tb_init_opts), path, -1, -1, -1, 0 };
    return tb_init_ex(&o);
}

int tb_init_fd(int ttyfd) {
    struct tb_init_opts o = { sizeof(struct tb_init_opts), NULL, ttyfd, -1, -1, 0 };
    return tb_init_ex(&o);
}

int tb_init_rwfd(int rfd, int wfd) {
    struct tb_init_opts o = { sizeof(struct tb_init_opts), NULL, -1, rfd, wfd, 0 };
    return tb_init_ex(&o);
}

int tb_shutdown(void) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;

    if (g_tb.is_tty) {
        out_append_str("\x1b[0m\x1b[?25h\x1b[?1049l");
        out_flush();
        SetConsoleMode(g_tb.h_in, g_tb.orig_in_mode);
        SetConsoleMode(g_tb.h_out, g_tb.orig_out_mode);
        SetConsoleOutputCP(g_tb.orig_out_cp);
        SetConsoleCP(g_tb.orig_in_cp);
        if (g_tb.own_handles) {
            CloseHandle(g_tb.h_in);
            CloseHandle(g_tb.h_out);
        }
    }

    free(g_tb.back);
    free(g_tb.front);
    free(g_tb.out_buf);
    memset(&g_tb, 0, sizeof(g_tb));
    return TB_OK;
}

int tb_width(void) {
    return g_tb.initialized ? g_tb.width : TB_ERR_NOT_INIT;
}

int tb_height(void) {
    return g_tb.initialized ? g_tb.height : TB_ERR_NOT_INIT;
}

int tb_clear(void) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    int rc = update_size_if_needed();
    if (rc != TB_OK) return rc;
    size_t count = (size_t)g_tb.width * (size_t)g_tb.height;
    for (size_t i = 0; i < count; i++) {
        g_tb.back[i].ch = ' ';
        g_tb.back[i].fg = g_tb.clear_fg;
        g_tb.back[i].bg = g_tb.clear_bg;
    }
    return TB_OK;
}

int tb_set_clear_attrs(uintattr_t fg, uintattr_t bg) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    g_tb.clear_fg = fg;
    g_tb.clear_bg = bg;
    return TB_OK;
}

int tb_invalidate(void) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    size_t count = (size_t)g_tb.width * (size_t)g_tb.height;
    for (size_t i = 0; i < count; i++) {
        g_tb.front[i].ch = 0xFFFFFFFFU;
    }
    return TB_OK;
}

static void emit_sgr_color(uintattr_t attr, int is_bg) {
    uintattr_t col = attr & 0x00FFFFFFU;
    if (is_bg && (attr & TB_BRIGHT)) {
        /* Handled below for normal mode */
    }
    if (g_tb.output_mode == TB_OUTPUT_TRUECOLOR) {
        if (col == 0 && !(attr & TB_HI_BLACK)) {
            out_append_str(is_bg ? "\x1b[49m" : "\x1b[39m");
        } else {
            uint8_t r = (uint8_t)((col >> 16) & 0xFF);
            uint8_t g = (uint8_t)((col >> 8) & 0xFF);
            uint8_t b = (uint8_t)(col & 0xFF);
            out_append_fmt(is_bg ? "\x1b[48;2;%u;%u;%um" : "\x1b[38;2;%u;%u;%um", r, g, b);
        }
        return;
    }

    if (g_tb.output_mode == TB_OUTPUT_256 || g_tb.output_mode == TB_OUTPUT_216 || g_tb.output_mode == TB_OUTPUT_GRAYSCALE) {
        if (col == 0 && !(attr & TB_HI_BLACK)) {
            out_append_str(is_bg ? "\x1b[49m" : "\x1b[39m");
        } else {
            uint32_t idx = col & 0xFFU;
            if (attr & TB_HI_BLACK) idx = 0;
            else if (g_tb.output_mode == TB_OUTPUT_216) idx = 16 + (idx > 0 ? idx - 1 : 0);
            else if (g_tb.output_mode == TB_OUTPUT_GRAYSCALE) idx = 232 + (idx > 0 ? idx - 1 : 0);
            else if (idx > 0 && idx <= 8) idx = idx - 1;
            out_append_fmt(is_bg ? "\x1b[48;5;%um" : "\x1b[38;5;%um", idx);
        }
        return;
    }

    /* TB_OUTPUT_NORMAL */
    if (col == TB_DEFAULT) {
        out_append_str(is_bg ? "\x1b[49m" : "\x1b[39m");
    } else if (col >= TB_BLACK && col <= TB_WHITE) {
        int base = (is_bg ? 40 : 30) + (int)(col - 1);
        if (attr & TB_BRIGHT) base += 60;
        out_append_fmt("\x1b[%dm", base);
    } else {
        out_append_str(is_bg ? "\x1b[49m" : "\x1b[39m");
    }
}

static void emit_attrs(uintattr_t fg, uintattr_t bg) {
    out_append_str("\x1b[0m");
    if (fg & TB_BOLD)      out_append_str("\x1b[1m");
    if (fg & TB_DIM)       out_append_str("\x1b[2m");
    if (fg & TB_ITALIC)    out_append_str("\x1b[3m");
    if (fg & TB_UNDERLINE) out_append_str("\x1b[4m");
    if (fg & TB_BLINK)     out_append_str("\x1b[5m");
    if ((fg & TB_REVERSE) || (bg & TB_REVERSE)) out_append_str("\x1b[7m");
    emit_sgr_color(fg, 0);
    emit_sgr_color(bg, 1);
}

int tb_present(void) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    int rc = update_size_if_needed();
    if (rc != TB_OK) return rc;

    uintattr_t cur_fg = 0xFFFFFFFFU;
    uintattr_t cur_bg = 0xFFFFFFFFU;
    int last_x = -2;
    int last_y = -2;

    for (int y = 0; y < g_tb.height; y++) {
        for (int x = 0; x < g_tb.width; x++) {
            size_t idx = (size_t)y * (size_t)g_tb.width + (size_t)x;
            struct tb_cell *b = &g_tb.back[idx];
            struct tb_cell *f = &g_tb.front[idx];
            if (b->ch == f->ch && b->fg == f->fg && b->bg == f->bg) {
                continue;
            }
            if (y != last_y || x != last_x + 1) {
                out_append_fmt("\x1b[%d;%dH", y + 1, x + 1);
            }
            if (b->fg != cur_fg || b->bg != cur_bg) {
                emit_attrs(b->fg, b->bg);
                cur_fg = b->fg;
                cur_bg = b->bg;
            }
            uint32_t ch = b->ch;
            if (ch < 0x20 || ch == 0x7F) ch = ' ';
            char utf8[8];
            int ulen = tb_utf8_unicode_to_char(utf8, ch);
            out_append(utf8, (size_t)ulen);
            *f = *b;
            last_x = x;
            last_y = y;
        }
    }

    if (g_tb.cursor_x >= 0 && g_tb.cursor_y >= 0 &&
        g_tb.cursor_x < g_tb.width && g_tb.cursor_y < g_tb.height) {
        out_append_fmt("\x1b[%d;%dH\x1b[?25h", g_tb.cursor_y + 1, g_tb.cursor_x + 1);
    } else {
        out_append_str("\x1b[?25l");
    }

    out_flush();
    return TB_OK;
}

int tb_set_cursor(int cx, int cy) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    g_tb.cursor_x = cx;
    g_tb.cursor_y = cy;
    return TB_OK;
}

int tb_hide_cursor(void) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    g_tb.cursor_x = -1;
    g_tb.cursor_y = -1;
    return TB_OK;
}

int tb_set_cell(int x, int y, uint32_t ch, uintattr_t fg, uintattr_t bg) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (x < 0 || x >= g_tb.width || y < 0 || y >= g_tb.height) {
        return TB_ERR_OUT_OF_BOUNDS;
    }
    size_t idx = (size_t)y * (size_t)g_tb.width + (size_t)x;
    g_tb.back[idx].ch = ch;
    g_tb.back[idx].fg = fg;
    g_tb.back[idx].bg = bg;
    return TB_OK;
}

int tb_set_cell_ex(int x, int y, uint32_t *ch, size_t nch, uintattr_t fg, uintattr_t bg) {
    if (!ch || nch == 0) return TB_ERR;
    return tb_set_cell(x, y, ch[0], fg, bg);
}

int tb_extend_cell(int x, int y, uint32_t ch) {
    (void)x; (void)y; (void)ch;
    return TB_OK;
}

int tb_get_cell(int x, int y, int back, struct tb_cell **cell) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (!cell) return TB_ERR;
    if (x < 0 || x >= g_tb.width || y < 0 || y >= g_tb.height) {
        return TB_ERR_OUT_OF_BOUNDS;
    }
    size_t idx = (size_t)y * (size_t)g_tb.width + (size_t)x;
    *cell = back ? &g_tb.back[idx] : &g_tb.front[idx];
    return TB_OK;
}

int tb_set_input_mode(int mode) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (mode == TB_INPUT_CURRENT) return g_tb.input_mode;
    if ((mode & (TB_INPUT_ESC | TB_INPUT_ALT)) == 0) mode |= TB_INPUT_ESC;
    if ((mode & TB_INPUT_ESC) && (mode & TB_INPUT_ALT)) mode &= ~TB_INPUT_ALT;
    g_tb.input_mode = mode;
    if (g_tb.is_tty) {
        DWORD m = (g_tb.orig_in_mode & ~(ENABLE_PROCESSED_INPUT | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_QUICK_EDIT_MODE))
                | ENABLE_WINDOW_INPUT | ENABLE_EXTENDED_FLAGS;
        if (mode & TB_INPUT_MOUSE) m |= ENABLE_MOUSE_INPUT;
        SetConsoleMode(g_tb.h_in, m);
    }
    return g_tb.input_mode;
}

int tb_set_output_mode(int mode) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (mode == TB_OUTPUT_CURRENT) return g_tb.output_mode;
    g_tb.output_mode = mode;
    return g_tb.output_mode;
}

static uint8_t translate_mods(DWORD state) {
    uint8_t mod = 0;
    if (state & (LEFT_ALT_PRESSED | RIGHT_ALT_PRESSED)) mod |= TB_MOD_ALT;
    if (state & (LEFT_CTRL_PRESSED | RIGHT_CTRL_PRESSED)) mod |= TB_MOD_CTRL;
    if (state & SHIFT_PRESSED) mod |= TB_MOD_SHIFT;
    return mod;
}

static int process_input_record(const INPUT_RECORD *rec, struct tb_event *event) {
    memset(event, 0, sizeof(*event));

    if (rec->EventType == WINDOW_BUFFER_SIZE_EVENT) {
        int nw = (int)rec->Event.WindowBufferSizeEvent.dwSize.X;
        int nh = (int)rec->Event.WindowBufferSizeEvent.dwSize.Y;
        query_console_size(&nw, &nh);
        if (nw > 0 && nh > 0) {
            alloc_cells(nw, nh);
            event->type = TB_EVENT_RESIZE;
            event->w = nw;
            event->h = nh;
            return 1;
        }
        return 0;
    }

    if (rec->EventType == MOUSE_EVENT && (g_tb.input_mode & TB_INPUT_MOUSE)) {
        const MOUSE_EVENT_RECORD *me = &rec->Event.MouseEvent;
        event->type = TB_EVENT_MOUSE;
        event->x = me->dwMousePosition.X;
        event->y = me->dwMousePosition.Y;
        event->mod = translate_mods(me->dwControlKeyState);
        if (me->dwEventFlags == MOUSE_WHEELED) {
            short delta = (short)HIWORD(me->dwButtonState);
            event->key = (delta > 0) ? TB_KEY_MOUSE_WHEEL_UP : TB_KEY_MOUSE_WHEEL_DOWN;
            return 1;
        }
        if (me->dwEventFlags == MOUSE_MOVED) {
            event->mod |= TB_MOD_MOTION;
        }
        DWORD btn = me->dwButtonState;
        if ((btn & FROM_LEFT_1ST_BUTTON_PRESSED) && !(g_tb.prev_mouse_buttons & FROM_LEFT_1ST_BUTTON_PRESSED)) {
            event->key = TB_KEY_MOUSE_LEFT;
        } else if ((btn & RIGHTMOST_BUTTON_PRESSED) && !(g_tb.prev_mouse_buttons & RIGHTMOST_BUTTON_PRESSED)) {
            event->key = TB_KEY_MOUSE_RIGHT;
        } else if ((btn & FROM_LEFT_2ND_BUTTON_PRESSED) && !(g_tb.prev_mouse_buttons & FROM_LEFT_2ND_BUTTON_PRESSED)) {
            event->key = TB_KEY_MOUSE_MIDDLE;
        } else if (btn == 0 && g_tb.prev_mouse_buttons != 0) {
            event->key = TB_KEY_MOUSE_RELEASE;
        } else if (me->dwEventFlags == MOUSE_MOVED) {
            if (btn & FROM_LEFT_1ST_BUTTON_PRESSED) event->key = TB_KEY_MOUSE_LEFT;
            else if (btn & RIGHTMOST_BUTTON_PRESSED) event->key = TB_KEY_MOUSE_RIGHT;
            else if (btn & FROM_LEFT_2ND_BUTTON_PRESSED) event->key = TB_KEY_MOUSE_MIDDLE;
            else event->key = TB_KEY_MOUSE_RELEASE;
        } else {
            g_tb.prev_mouse_buttons = btn;
            return 0;
        }
        g_tb.prev_mouse_buttons = btn;
        return 1;
    }

    if (rec->EventType == KEY_EVENT && rec->Event.KeyEvent.bKeyDown) {
        const KEY_EVENT_RECORD *ke = &rec->Event.KeyEvent;
        WORD vk = ke->wVirtualKeyCode;
        WCHAR wch = ke->uChar.UnicodeChar;
        uint8_t mod = translate_mods(ke->dwControlKeyState);

        /* Handle UTF-16 surrogate pairs */
        if (wch >= 0xD800 && wch <= 0xDBFF) {
            g_tb.pending_high_surrogate = wch;
            return 0;
        }
        if (wch >= 0xDC00 && wch <= 0xDFFF && g_tb.pending_high_surrogate) {
            uint32_t hi = g_tb.pending_high_surrogate - 0xD800;
            uint32_t lo = wch - 0xDC00;
            g_tb.pending_high_surrogate = 0;
            event->type = TB_EVENT_KEY;
            event->mod = mod;
            event->ch = 0x10000 + (hi << 10) + lo;
            return 1;
        }
        g_tb.pending_high_surrogate = 0;

        event->type = TB_EVENT_KEY;
        event->mod = mod;

        if (vk >= VK_F1 && vk <= VK_F12) {
            event->key = (uint16_t)(TB_KEY_F1 - (vk - VK_F1));
            return 1;
        }
        switch (vk) {
            case VK_INSERT: event->key = TB_KEY_INSERT; return 1;
            case VK_DELETE: event->key = TB_KEY_DELETE; return 1;
            case VK_HOME:   event->key = TB_KEY_HOME; return 1;
            case VK_END:    event->key = TB_KEY_END; return 1;
            case VK_PRIOR:  event->key = TB_KEY_PGUP; return 1;
            case VK_NEXT:   event->key = TB_KEY_PGDN; return 1;
            case VK_UP:     event->key = TB_KEY_ARROW_UP; return 1;
            case VK_DOWN:   event->key = TB_KEY_ARROW_DOWN; return 1;
            case VK_LEFT:   event->key = TB_KEY_ARROW_LEFT; return 1;
            case VK_RIGHT:  event->key = TB_KEY_ARROW_RIGHT; return 1;
            case VK_ESCAPE: event->key = TB_KEY_ESC; return 1;
            case VK_RETURN: event->key = TB_KEY_ENTER; return 1;
            case VK_BACK:   event->key = TB_KEY_BACKSPACE2; return 1;
            case VK_TAB:    event->key = (mod & TB_MOD_SHIFT) ? TB_KEY_BACK_TAB : TB_KEY_TAB; return 1;
            default: break;
        }

        if (wch == 0) {
            /* Bare modifier key press */
            return 0;
        }
        if (wch <= 0x1F || wch == 0x7F) {
            event->key = (uint16_t)wch;
            return 1;
        }
        if (wch == ' ') {
            event->key = TB_KEY_SPACE;
            event->ch = ' ';
            return 1;
        }
        event->ch = (uint32_t)wch;
        return 1;
    }

    return 0;
}

int tb_peek_event(struct tb_event *event, int timeout_ms) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (!event) return TB_ERR;
    if (!g_tb.is_tty) return TB_ERR_NO_EVENT;

    ULONGLONG start = GetTickCount64();
    while (1) {
        DWORD wait_ms = 0;
        if (timeout_ms < 0) {
            wait_ms = INFINITE;
        } else {
            ULONGLONG elapsed = GetTickCount64() - start;
            if (elapsed >= (ULONGLONG)timeout_ms) {
                wait_ms = 0;
            } else {
                wait_ms = (DWORD)((ULONGLONG)timeout_ms - elapsed);
            }
        }

        DWORD wr = WaitForSingleObject(g_tb.h_in, wait_ms);
        if (wr == WAIT_TIMEOUT) return TB_ERR_NO_EVENT;
        if (wr != WAIT_OBJECT_0) {
            g_tb.last_errno = (int)GetLastError();
            return TB_ERR_READ;
        }

        DWORD avail = 0;
        if (!GetNumberOfConsoleInputEvents(g_tb.h_in, &avail)) {
            g_tb.last_errno = (int)GetLastError();
            return TB_ERR_READ;
        }
        if (avail == 0) {
            if (timeout_ms == 0) return TB_ERR_NO_EVENT;
            continue;
        }

        INPUT_RECORD rec;
        DWORD nread = 0;
        if (!ReadConsoleInputW(g_tb.h_in, &rec, 1, &nread) || nread == 0) {
            g_tb.last_errno = (int)GetLastError();
            return TB_ERR_READ;
        }
        if (process_input_record(&rec, event)) {
            return TB_OK;
        }
        if (timeout_ms >= 0) {
            ULONGLONG elapsed = GetTickCount64() - start;
            if (elapsed >= (ULONGLONG)timeout_ms) return TB_ERR_NO_EVENT;
        }
    }
}

int tb_poll_event(struct tb_event *event) {
    return tb_peek_event(event, -1);
}

int tb_get_fds(int *ttyfd, int *resizefd) {
    if (ttyfd) *ttyfd = -1;
    if (resizefd) *resizefd = -1;
    return TB_ERR;
}

int tb_print_ex(int x, int y, uintattr_t fg, uintattr_t bg, size_t *out_w, const char *str) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (!str) return TB_ERR;
    if (x < 0 || x >= g_tb.width || y < 0 || y >= g_tb.height) return TB_ERR_OUT_OF_BOUNDS;

    int cx = x;
    int cy = y;
    size_t w = 0;
    const char *p = str;
    while (*p) {
        if (*p == '\n') {
            cx = x;
            cy++;
            p++;
            continue;
        }
        uint32_t cp = 0;
        int len = tb_utf8_char_to_unicode(&cp, p);
        if (len <= 0) break;
        p += len;
        if (cx >= 0 && cx < g_tb.width && cy >= 0 && cy < g_tb.height) {
            tb_set_cell(cx, cy, cp, fg, bg);
        }
        cx++;
        w++;
    }
    if (out_w) *out_w = w;
    return TB_OK;
}

int tb_print(int x, int y, uintattr_t fg, uintattr_t bg, const char *str) {
    return tb_print_ex(x, y, fg, bg, NULL, str);
}

int tb_printf_ex(int x, int y, uintattr_t fg, uintattr_t bg, size_t *out_w, const char *fmt, ...) {
    char buf[TB_OPT_PRINTF_BUF];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return TB_ERR;
    return tb_print_ex(x, y, fg, bg, out_w, buf);
}

int tb_printf(int x, int y, uintattr_t fg, uintattr_t bg, const char *fmt, ...) {
    char buf[TB_OPT_PRINTF_BUF];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return TB_ERR;
    return tb_print_ex(x, y, fg, bg, NULL, buf);
}

int tb_send(const char *buf, size_t nbuf) {
    if (!g_tb.initialized) return TB_ERR_NOT_INIT;
    if (!buf) return TB_ERR;
    out_append(buf, nbuf);
    out_flush();
    return TB_OK;
}

int tb_sendf(const char *fmt, ...) {
    char buf[TB_OPT_PRINTF_BUF];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n < 0) return TB_ERR;
    size_t len = (size_t)n < sizeof(buf) ? (size_t)n : sizeof(buf) - 1;
    return tb_send(buf, len);
}

int tb_last_errno(void) {
    return g_tb.last_errno;
}

const char *tb_strerror(int err) {
    switch (err) {
        case TB_OK:                return "Success";
        case TB_ERR:               return "Error";
        case TB_ERR_NEED_MORE:     return "Need more input";
        case TB_ERR_INIT_ALREADY:  return "Already initialized";
        case TB_ERR_INIT_OPEN:     return "Failed to open terminal";
        case TB_ERR_MEM:           return "Out of memory";
        case TB_ERR_NO_EVENT:      return "No event";
        case TB_ERR_NO_TERM:       return "No terminal attached";
        case TB_ERR_NOT_INIT:      return "Not initialized";
        case TB_ERR_OUT_OF_BOUNDS: return "Out of bounds";
        case TB_ERR_READ:          return "Console read error";
        default:                   return "Unknown termbox2 error";
    }
}

int tb_has_truecolor(void) {
    return 1;
}

int tb_has_egc(void) {
    return 0;
}

const char *tb_version(void) {
    return TB_VERSION_STR;
}

#endif /* _WIN32 */
