-- lib/tb.lua — Zero-allocation LuaJIT FFI binding for statically linked termbox2 (32-bit TrueColor)
local ffi = require("ffi")
local bit = require("bit")

local M = {}

pcall(ffi.cdef, [[
    typedef uint32_t uintattr_t;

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

    int tb_init(void);
    int tb_init_file(const char *path);
    int tb_shutdown(void);

    int tb_width(void);
    int tb_height(void);

    int tb_clear(void);
    int tb_set_clear_attrs(uintattr_t fg, uintattr_t bg);
    int tb_present(void);
    int tb_invalidate(void);

    int tb_set_cursor(int cx, int cy);
    int tb_hide_cursor(void);

    int tb_set_cell(int x, int y, uint32_t ch, uintattr_t fg, uintattr_t bg);
    int tb_print(int x, int y, uintattr_t fg, uintattr_t bg, const char *str);

    int tb_set_input_mode(int mode);
    int tb_set_output_mode(int mode);

    int tb_peek_event(struct tb_event *event, int timeout_ms);
    int tb_poll_event(struct tb_event *event);

    int tb_utf8_char_to_unicode(uint32_t *out, const char *c);
    int tb_utf8_unicode_to_char(char *out, uint32_t c);

    int tb_last_errno(void);
    const char *tb_strerror(int err);
    int tb_has_truecolor(void);
    const char *tb_version(void);
]])

local C = ffi.C

-- Return codes
M.OK               = 0
M.ERR              = -1
M.ERR_NO_EVENT     = -6
M.ERR_NOT_INIT     = -8
M.ERR_OUT_OF_BOUNDS = -9
M.ERR_POLL         = -14

-- Event types
M.EVENT_KEY    = 1
M.EVENT_RESIZE = 2
M.EVENT_MOUSE  = 3

-- Modifiers
M.MOD_ALT    = 1
M.MOD_CTRL   = 2
M.MOD_SHIFT  = 4
M.MOD_MOTION = 8

-- Input modes
M.INPUT_CURRENT = 0
M.INPUT_ESC     = 1
M.INPUT_ALT     = 2
M.INPUT_MOUSE   = 4

-- Output modes
M.OUTPUT_CURRENT   = 0
M.OUTPUT_NORMAL    = 1
M.OUTPUT_256       = 2
M.OUTPUT_216       = 3
M.OUTPUT_GRAYSCALE = 4
M.OUTPUT_TRUECOLOR = 5

-- Colors & attributes (TB_OPT_ATTR_W == 32)
M.DEFAULT   = 0x00000000
M.BLACK     = 0x00000001
M.RED       = 0x00000002
M.GREEN     = 0x00000003
M.YELLOW    = 0x00000004
M.BLUE      = 0x00000005
M.MAGENTA   = 0x00000006
M.CYAN      = 0x00000007
M.WHITE     = 0x00000008

M.BOLD      = 0x01000000
M.UNDERLINE = 0x02000000
M.REVERSE   = 0x04000000
M.ITALIC    = 0x08000000
M.BLINK     = 0x10000000
M.HI_BLACK  = 0x20000000
M.BRIGHT    = 0x40000000
M.DIM       = 0x80000000

-- Keys
M.KEY_CTRL_C      = 0x03
M.KEY_CTRL_D      = 0x04
M.KEY_BACKSPACE   = 0x08
M.KEY_TAB         = 0x09
M.KEY_ENTER       = 0x0d
M.KEY_CTRL_Q      = 0x11
M.KEY_ESC         = 0x1b
M.KEY_SPACE       = 0x20
M.KEY_BACKSPACE2  = 0x7f
M.KEY_F1          = 0xffff - 0
M.KEY_F2          = 0xffff - 1
M.KEY_F3          = 0xffff - 2
M.KEY_F4          = 0xffff - 3
M.KEY_F5          = 0xffff - 4
M.KEY_F6          = 0xffff - 5
M.KEY_F7          = 0xffff - 6
M.KEY_F8          = 0xffff - 7
M.KEY_F9          = 0xffff - 8
M.KEY_F10         = 0xffff - 9
M.KEY_F11         = 0xffff - 10
M.KEY_F12         = 0xffff - 11
M.KEY_INSERT      = 0xffff - 12
M.KEY_DELETE      = 0xffff - 13
M.KEY_HOME        = 0xffff - 14
M.KEY_END         = 0xffff - 15
M.KEY_PGUP        = 0xffff - 16
M.KEY_PGDN        = 0xffff - 17
M.KEY_ARROW_UP    = 0xffff - 18
M.KEY_ARROW_DOWN  = 0xffff - 19
M.KEY_ARROW_LEFT  = 0xffff - 20
M.KEY_ARROW_RIGHT = 0xffff - 21
M.KEY_BACK_TAB    = 0xffff - 22
M.KEY_MOUSE_LEFT       = 0xffff - 23
M.KEY_MOUSE_RIGHT      = 0xffff - 24
M.KEY_MOUSE_MIDDLE     = 0xffff - 25
M.KEY_MOUSE_RELEASE    = 0xffff - 26
M.KEY_MOUSE_WHEEL_UP   = 0xffff - 27
M.KEY_MOUSE_WHEEL_DOWN = 0xffff - 28

-- Pre-allocated event buffers for zero-allocation event reads
local ev_cdata = ffi.new("struct tb_event")
local cp_tmp   = ffi.new("uint32_t[1]")
local ev_out   = { type = 0, mod = 0, key = 0, ch = 0, w = 0, h = 0, x = 0, y = 0 }

local active = false
local EINTR = 4

local function check_rc(rc, context)
    if rc ~= M.OK then
        error(string.format("termbox2 %s failed (%d: %s)", context, rc, ffi.string(C.tb_strerror(rc))))
    end
end

function M.strerror(rc)
    return ffi.string(C.tb_strerror(rc))
end

function M.version()
    return ffi.string(C.tb_version())
end

function M.is_active()
    return active
end

function M.init()
    local rc = C.tb_init()
    check_rc(rc, "tb_init")
    active = true
    return M
end

function M.init_file(path)
    local rc = C.tb_init_file(tostring(path))
    check_rc(rc, "tb_init_file")
    active = true
    return M
end

function M.shutdown()
    if not active then return M.OK end
    active = false
    return C.tb_shutdown()
end

function M.width()
    return C.tb_width()
end

function M.height()
    return C.tb_height()
end

function M.set_clear_attrs(fg, bg)
    return C.tb_set_clear_attrs(fg or M.DEFAULT, bg or M.DEFAULT)
end

function M.clear(fg, bg)
    if fg ~= nil or bg ~= nil then
        C.tb_set_clear_attrs(fg or M.DEFAULT, bg or M.DEFAULT)
    end
    return C.tb_clear()
end

function M.present()
    return C.tb_present()
end

function M.invalidate()
    return C.tb_invalidate()
end

function M.set_cursor(x, y)
    return C.tb_set_cursor(x, y)
end

function M.hide_cursor()
    return C.tb_hide_cursor()
end

function M.set_input_mode(mode)
    return C.tb_set_input_mode(mode)
end

function M.set_output_mode(mode)
    return C.tb_set_output_mode(mode)
end

function M.has_truecolor()
    return C.tb_has_truecolor() ~= 0
end

function M.rgb(r, g, b, attrs)
    local cr = math.max(0, math.min(255, math.floor(tonumber(r) or 0)))
    local cg = math.max(0, math.min(255, math.floor(tonumber(g) or 0)))
    local cb = math.max(0, math.min(255, math.floor(tonumber(b) or 0)))
    local col = bit.bor(bit.lshift(cr, 16), bit.lshift(cg, 8), cb)
    if col == 0 then
        -- 0x000000 means TB_DEFAULT in termbox2; TB_HI_BLACK selects true black
        col = M.HI_BLACK
    end
    if attrs and attrs ~= 0 then
        col = bit.bor(col, attrs)
    end
    return col
end

function M.set_cell(x, y, ch, fg, bg)
    local cp
    if type(ch) == "number" then
        cp = ch
    elseif type(ch) == "string" then
        if #ch == 0 then
            cp = 32
        else
            C.tb_utf8_char_to_unicode(cp_tmp, ch)
            cp = cp_tmp[0]
        end
    else
        cp = 32
    end
    return C.tb_set_cell(x, y, cp, fg or M.DEFAULT, bg or M.DEFAULT)
end

function M.print(x, y, fg, bg, str)
    return C.tb_print(x, y, fg or M.DEFAULT, bg or M.DEFAULT, tostring(str or ""))
end

function M.poll(timeout_ms)
    while true do
        local rc
        if timeout_ms == nil then
            rc = C.tb_poll_event(ev_cdata)
        else
            rc = C.tb_peek_event(ev_cdata, tonumber(timeout_ms) or 0)
        end

        if rc == M.OK then
            ev_out.type = ev_cdata.type
            ev_out.mod  = ev_cdata.mod
            ev_out.key  = ev_cdata.key
            ev_out.ch   = ev_cdata.ch
            ev_out.w    = ev_cdata.w
            ev_out.h    = ev_cdata.h
            ev_out.x    = ev_cdata.x
            ev_out.y    = ev_cdata.y
            return ev_out
        elseif rc == M.ERR_NO_EVENT then
            return nil
        elseif rc == M.ERR_POLL and C.tb_last_errno() == EINTR then
            -- Interrupted by signal (e.g. SIGWINCH resize); retry
        else
            return nil, rc, M.strerror(rc)
        end
    end
end

-- Panic-safe lifecycle runner: always restores terminal on normal exit or Lua error.
function M.run(fn, opts)
    opts = opts or {}
    if opts.tty_file then
        M.init_file(opts.tty_file)
    else
        M.init()
    end

    if opts.output_mode then
        M.set_output_mode(opts.output_mode)
    elseif opts.truecolor ~= false then
        M.set_output_mode(M.OUTPUT_TRUECOLOR)
    end
    if opts.input_mode then
        M.set_input_mode(opts.input_mode)
    end

    local ok, res = xpcall(function()
        return fn(M)
    end, debug.traceback)

    M.shutdown()

    if not ok then
        error(res)
    end
    return res
end

return M
