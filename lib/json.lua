-- lib/json.lua — Self-contained RFC 8259 JSON parser and serializer for LuaJIT
local bit = require("bit")
local M = {}

local function utf8_encode(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(
            0xC0 + bit.rshift(cp, 6),
            0x80 + bit.band(cp, 0x3F)
        )
    elseif cp < 0x10000 then
        return string.char(
            0xE0 + bit.rshift(cp, 12),
            0x80 + bit.band(bit.rshift(cp, 6), 0x3F),
            0x80 + bit.band(cp, 0x3F)
        )
    else
        return string.char(
            0xF0 + bit.rshift(cp, 18),
            0x80 + bit.band(bit.rshift(cp, 12), 0x3F),
            0x80 + bit.band(bit.rshift(cp, 6), 0x3F),
            0x80 + bit.band(cp, 0x3F)
        )
    end
end

local function skip_ws(s, i)
    local _, j = s:find("^[ \t\r\n]*", i)
    return j + 1
end

local parse_value

local function parse_hex4(s, i)
    local hex = s:sub(i, i + 3)
    if #hex ~= 4 or not hex:match("^[0-9a-fA-F]+$") then
        error("JSON: invalid unicode escape at pos " .. i)
    end
    return tonumber(hex, 16)
end

local function parse_string(s, i)
    i = i + 1 -- skip opening '"'
    local out = {}
    local start = i
    local len = #s
    while i <= len do
        local b = s:byte(i)
        if b == 34 then -- '"'
            if i > start then
                out[#out + 1] = s:sub(start, i - 1)
            end
            return table.concat(out), i + 1
        elseif b == 92 then -- '\\'
            if i > start then
                out[#out + 1] = s:sub(start, i - 1)
            end
            local esc = s:sub(i + 1, i + 1)
            local map = {
                ['"'] = '"', ['\\'] = '\\', ['/'] = '/',
                b = "\b", f = "\f", n = "\n", r = "\r", t = "\t"
            }
            if map[esc] then
                out[#out + 1] = map[esc]
                i = i + 2
            elseif esc == "u" then
                local cp = parse_hex4(s, i + 2)
                i = i + 6
                if cp >= 0xD800 and cp <= 0xDBFF then
                    -- UTF-16 high surrogate: consume paired low surrogate if present
                    if s:sub(i, i + 1) == "\\u" then
                        local low = parse_hex4(s, i + 2)
                        if low >= 0xDC00 and low <= 0xDFFF then
                            cp = 0x10000 + bit.lshift(cp - 0xD800, 10) + (low - 0xDC00)
                            i = i + 6
                        else
                            cp = 0xFFFD
                        end
                    else
                        cp = 0xFFFD
                    end
                elseif cp >= 0xDC00 and cp <= 0xDFFF then
                    cp = 0xFFFD
                end
                out[#out + 1] = utf8_encode(cp)
            elseif esc ~= "" then
                out[#out + 1] = esc
                i = i + 2
            else
                error("JSON: unterminated escape at pos " .. i)
            end
            start = i
        else
            i = i + 1
        end
    end
    error("JSON: unterminated string")
end

local function parse_number(s, i)
    local num_str = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
    if not num_str or num_str == "" then
        error("JSON: invalid number at pos " .. i)
    end
    local n = tonumber(num_str)
    if not n then
        error("JSON: malformed number '" .. num_str .. "' at pos " .. i)
    end
    return n, i + #num_str
end

local function parse_array(s, i)
    i = skip_ws(s, i + 1)
    local arr = {}
    if s:sub(i, i) == "]" then return arr, i + 1 end
    while true do
        local val
        val, i = parse_value(s, i)
        arr[#arr + 1] = val
        i = skip_ws(s, i)
        local c = s:sub(i, i)
        if c == "]" then return arr, i + 1 end
        if c ~= "," then error("JSON: expected ',' or ']' at pos " .. i) end
        i = skip_ws(s, i + 1)
    end
end

local function parse_object(s, i)
    i = skip_ws(s, i + 1)
    local obj = {}
    if s:sub(i, i) == "}" then return obj, i + 1 end
    while true do
        if s:sub(i, i) ~= '"' then error("JSON: expected string key at pos " .. i) end
        local key
        key, i = parse_string(s, i)
        i = skip_ws(s, i)
        if s:sub(i, i) ~= ":" then error("JSON: expected ':' at pos " .. i) end
        i = skip_ws(s, i + 1)
        local val
        val, i = parse_value(s, i)
        obj[key] = val
        i = skip_ws(s, i)
        local c = s:sub(i, i)
        if c == "}" then return obj, i + 1 end
        if c ~= "," then error("JSON: expected ',' or '}' at pos " .. i) end
        i = skip_ws(s, i + 1)
    end
end

parse_value = function(s, i)
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == '"' then return parse_string(s, i)
    elseif c == "{" then return parse_object(s, i)
    elseif c == "[" then return parse_array(s, i)
    elseif c == "t" and s:sub(i, i + 3) == "true" then return true, i + 4
    elseif c == "f" and s:sub(i, i + 4) == "false" then return false, i + 5
    elseif c == "n" and s:sub(i, i + 3) == "null" then return nil, i + 4
    else return parse_number(s, i) end
end

function M.decode(str)
    assert(type(str) == "string", "JSON.decode expects a string")
    if str:sub(1, 3) == "\239\187\191" then
        str = str:sub(4)
    end
    local val, pos = parse_value(str, 1)
    pos = skip_ws(str, pos)
    if pos <= #str then
        error("JSON: trailing characters at pos " .. pos)
    end
    return val
end

local function escape_str(s)
    local rep = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
    return '"' .. s:gsub('[%z\1-\31\\"]', function(c) return rep[c] or string.format("\\u%04x", c:byte()) end) .. '"'
end

local function is_array(t)
    if t.__empty_object then return false end
    local max = 0
    local count = 0
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then return false end
        if k > max then max = k end
        count = count + 1
    end
    return max == count
end

function M.empty_object()
    return { __empty_object = true }
end

function M.encode(val, indent)
    local t = type(val)
    if val == nil then
        return "null"
    elseif t == "boolean" then
        return val and "true" or "false"
    elseif t == "number" then
        if val ~= val or val == math.huge or val == -math.huge then
            return "null"
        end
        return tostring(val)
    elseif t == "string" then
        return escape_str(val)
    elseif t == "table" then
        if val.__empty_object then return "{}" end
        local pretty = (indent ~= nil)
        if is_array(val) then
            if #val == 0 then return "[]" end
            local items = {}
            if pretty then
                local pad = string.rep("  ", indent)
                local pad_in = string.rep("  ", indent + 1)
                for i = 1, #val do
                    items[#items + 1] = pad_in .. M.encode(val[i], indent + 1)
                end
                return "[\n" .. table.concat(items, ",\n") .. "\n" .. pad .. "]"
            else
                for i = 1, #val do
                    items[#items + 1] = M.encode(val[i], nil)
                end
                return "[" .. table.concat(items, ",") .. "]"
            end
        else
            local keys = {}
            for k, v in pairs(val) do
                if type(k) == "string" and v ~= nil then
                    keys[#keys + 1] = k
                end
            end
            table.sort(keys)
            if #keys == 0 then return "{}" end
            local items = {}
            if pretty then
                local pad = string.rep("  ", indent)
                local pad_in = string.rep("  ", indent + 1)
                for _, k in ipairs(keys) do
                    items[#items + 1] = pad_in .. escape_str(k) .. ": " .. M.encode(val[k], indent + 1)
                end
                return "{\n" .. table.concat(items, ",\n") .. "\n" .. pad .. "}"
            else
                for _, k in ipairs(keys) do
                    items[#items + 1] = escape_str(k) .. ":" .. M.encode(val[k], nil)
                end
                return "{" .. table.concat(items, ",") .. "}"
            end
        end
    end
    error("JSON.encode: unsupported type " .. t)
end

return M
