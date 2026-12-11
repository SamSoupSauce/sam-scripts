local M = {}

local function read_all(path)
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local data = f:read("*a")
    f:close()
    return data
end

local function write_all(path, data)
    local f, err = io.open(path, "wb")
    if not f then return false, err end
    f:write(data)
    f:close()
    return true
end

function M.install(ctx)
    local sep = package.config:sub(1, 1)
    local pkg_dir = ctx.pkg_dir or "."
    local headers_dir = ctx.headers_dir or (ctx.artifacts_dir .. sep .. "headers")

    if ctx.ensure_dir then
        ctx.ensure_dir(headers_dir)
    else
        os.execute((sep == "\\") and ('mkdir "' .. headers_dir .. '" 2>nul') or ('mkdir -p "' .. headers_dir .. '"'))
    end

    local src = pkg_dir .. sep .. "src" .. sep .. "termbox2.h"
    local dst = headers_dir .. sep .. "termbox2.h"

    local data, rerr = read_all(src)
    assert(data, "libtermbox2: failed to read " .. src .. ": " .. tostring(rerr))

    local ok, werr = write_all(dst, data)
    assert(ok, "libtermbox2: failed to write " .. dst .. ": " .. tostring(werr))

    return {
        headers = { "termbox2.h" },
        defines = { "TB_OPT_ATTR_W=32" },
    }
end

return M
