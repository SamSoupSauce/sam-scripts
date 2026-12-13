-- lib/sys.lua — Cross-platform OS & filesystem primitives via LuaJIT FFI
local ffi = require("ffi")
local bit = require("bit")

local M = {}
M.os = ffi.os       -- "Windows", "Linux", "OSX", etc.
M.arch = ffi.arch   -- "x64", "arm64", etc.
M.is_windows = (ffi.os == "Windows")
M.sep = M.is_windows and "\\" or "/"

if M.is_windows then
    ffi.cdef[[
        typedef unsigned long DWORD;
        typedef int BOOL;
        typedef void* HANDLE;
        typedef struct {
            DWORD dwLowDateTime;
            DWORD dwHighDateTime;
        } FILETIME;
        typedef struct {
            DWORD    dwFileAttributes;
            FILETIME ftCreationTime;
            FILETIME ftLastAccessTime;
            FILETIME ftLastWriteTime;
            DWORD    nFileSizeHigh;
            DWORD    nFileSizeLow;
            DWORD    dwReserved0;
            DWORD    dwReserved1;
            char     cFileName[260];
            char     cAlternateFileName[14];
        } WIN32_FIND_DATAA;

        DWORD GetFileAttributesA(const char* lpFileName);
        BOOL CreateDirectoryA(const char* lpPathName, void* lpSecurityAttributes);
        BOOL CopyFileA(const char* lpExistingFileName, const char* lpNewFileName, BOOL bFailIfExists);
        BOOL DeleteFileA(const char* lpFileName);
        BOOL RemoveDirectoryA(const char* lpPathName);
        HANDLE FindFirstFileA(const char* lpFileName, WIN32_FIND_DATAA* lpFindFileData);
        BOOL FindNextFileA(HANDLE hFindFile, WIN32_FIND_DATAA* lpFindFileData);
        BOOL FindClose(HANDLE hFindFile);
        DWORD GetFullPathNameA(const char* lpFileName, DWORD nBufferLength, char* lpBuffer, char** lpFilePart);
        DWORD GetEnvironmentVariableA(const char* lpName, char* lpBuffer, DWORD nSize);
        BOOL SetEnvironmentVariableA(const char* lpName, const char* lpValue);
        DWORD GetCurrentDirectoryA(DWORD nBufferLength, char* lpBuffer);
        BOOL SetCurrentDirectoryA(const char* lpPathName);
        void Sleep(DWORD dwMilliseconds);
    ]]
else
    ffi.cdef[[
        typedef struct DIR DIR;
        struct dirent {
            uint64_t       d_ino;
            int64_t        d_off;
            unsigned short d_reclen;
            unsigned char  d_type;
            char           d_name[256];
        };

        int mkdir(const char* pathname, unsigned int mode);
        int unlink(const char* pathname);
        int rmdir(const char* pathname);
        int access(const char* pathname, int mode);
        DIR* opendir(const char* name);
        struct dirent* readdir(DIR* dirp);
        int closedir(DIR* dirp);
        char* realpath(const char* path, char* resolved_path);
        char* getenv(const char* name);
        int setenv(const char* name, const char* value, int overwrite);
        char* getcwd(char* buf, size_t size);
        int chdir(const char* path);
        unsigned int sleep(unsigned int seconds);
	char* realpath(const char* path, char* resolved_path);
	void free(void* ptr);
    ]]
end

function M.join(...)
    local parts = { ... }
    local out = {}
    for i, p in ipairs(parts) do
        if p and p ~= "" then
            p = tostring(p):gsub("[/\\]+", M.sep)
            if i > 1 then
                p = p:gsub("^[/\\]+", "")
            end
            if i < #parts then
                p = p:gsub("[/\\]+$", "")
            end
            table.insert(out, p)
        end
    end
    return table.concat(out, M.sep)
end

function M.getenv(name)
    if M.is_windows then
        local buf = ffi.new("char[32768]")
        local n = ffi.C.GetEnvironmentVariableA(name, buf, 32768)
        if n == 0 then return nil end
        return ffi.string(buf, n)
    else
        local p = ffi.C.getenv(name)
        if p == nil then return nil end
        return ffi.string(p)
    end
end

function M.setenv(name, val)
    if M.is_windows then
        ffi.C.SetEnvironmentVariableA(name, val)
    else
        ffi.C.setenv(name, val, 1)
    end
end

function M.home_dir()
    if M.is_windows then
        local h = M.getenv("USERPROFILE")
        if h and h ~= "" then return h end
        local d, p = M.getenv("HOMEDRIVE"), M.getenv("HOMEPATH")
        if d and p then return d .. p end
    end
    local h = M.getenv("HOME")
    if h and h ~= "" then return h end
    if M.is_dir("/data/data/com.termux/files/home") then
        return "/data/data/com.termux/files/home"
    end
    error("Cannot determine home directory")
end

function M.ss_root()
    return M.join(M.home_dir(), ".ss")
end

function M.stat_kind(path)
    if M.is_windows then
        local attr = ffi.C.GetFileAttributesA(path)
        if attr == 0xFFFFFFFF then return nil end -- INVALID_FILE_ATTRIBUTES
        if bit.band(attr, 0x10) ~= 0 then return "dir" end
        return "file"
    else
        -- Use opendir probe for directory vs access(F_OK) for file (avoids platform-specific struct stat layout differences)
        local d = ffi.C.opendir(path)
        if d ~= nil then
            ffi.C.closedir(d)
            return "dir"
        end
        if ffi.C.access(path, 0) == 0 then
            return "file"
        end
        return nil
    end
end

function M.exists(path) return M.stat_kind(path) ~= nil end
function M.is_dir(path) return M.stat_kind(path) == "dir" end
function M.is_file(path) return M.stat_kind(path) == "file" end

function M.mkdir_p(path)
    if not path or path == "" or M.is_dir(path) then return true end
    local norm = path:gsub("[/\\]+", M.sep)
    local cur = ""
    if M.is_windows and norm:match("^%a:[\\/]") then
        cur = norm:sub(1, 3)
        norm = norm:sub(4)
    elseif norm:sub(1, 1) == "/" then
        cur = "/"
        norm = norm:sub(2)
    end

    for part in norm:gmatch("[^/\\]+") do
        cur = (cur == "" or cur:sub(-1) == M.sep) and (cur .. part) or (cur .. M.sep .. part)
        if not M.is_dir(cur) then
            if M.is_windows then
                ffi.C.CreateDirectoryA(cur, nil)
            else
                ffi.C.mkdir(cur, 493) -- 0755
            end
        end
    end
    return M.is_dir(path)
end

function M.listdir(dir)
    local items = {}
    if M.is_windows then
        local pattern = M.join(dir, "*")
        local fd = ffi.new("WIN32_FIND_DATAA")
        local h = ffi.C.FindFirstFileA(pattern, fd)
        if ffi.cast("intptr_t", h) == -1 then return items end
        repeat
            local name = ffi.string(fd.cFileName)
            if name ~= "." and name ~= ".." then
                local is_d = bit.band(fd.dwFileAttributes, 0x10) ~= 0
                table.insert(items, { name = name, is_dir = is_d })
            end
        until ffi.C.FindNextFileA(h, fd) == 0
        ffi.C.FindClose(h)
    else
        local d = ffi.C.opendir(dir)
        if d == nil then return items end
        while true do
            local ent = ffi.C.readdir(d)
            if ent == nil then break end
            local name = ffi.string(ent.d_name)
            if name ~= "." and name ~= ".." then
                local full = M.join(dir, name)
                table.insert(items, { name = name, is_dir = M.is_dir(full) })
            end
        end
        ffi.C.closedir(d)
    end
    return items
end

function M.copy_file(src, dst)
    local parent = dst:match("^(.*)[/\\][^/\\]+$")
    if parent then M.mkdir_p(parent) end
    if M.is_windows then
        if ffi.C.CopyFileA(src, dst, 0) == 0 then
            error("CopyFileA failed: " .. src .. " -> " .. dst)
        end
    else
        local f_in = assert(io.open(src, "rb"))
        local data = f_in:read("*a")
        f_in:close()
        local f_out = assert(io.open(dst, "wb"))
        f_out:write(data)
        f_out:close()
    end
end

function M.copy_tree(src, dst)
    if M.is_file(src) then
        M.copy_file(src, dst)
        return
    end
    M.mkdir_p(dst)
    for _, ent in ipairs(M.listdir(src)) do
        local s = M.join(src, ent.name)
        local d = M.join(dst, ent.name)
        if ent.is_dir then
            M.copy_tree(s, d)
        else
            M.copy_file(s, d)
        end
    end
end

function M.rm_rf(path)
    local kind = M.stat_kind(path)
    if not kind then return end
    if kind == "file" then
        if M.is_windows then ffi.C.DeleteFileA(path) else ffi.C.unlink(path) end
        return
    end
    for _, ent in ipairs(M.listdir(path)) do
        M.rm_rf(M.join(path, ent.name))
    end
    if M.is_windows then ffi.C.RemoveDirectoryA(path) else ffi.C.rmdir(path) end
end

function M.abspath(path)
    if M.is_windows then
        local buf = ffi.new("char[4096]")
        local n = ffi.C.GetFullPathNameA(path, 4096, buf, nil)
        if n > 0 and n < 4096 then return ffi.string(buf, n) end
        return path
    else
        local p = ffi.C.realpath(path, nil)
        if p == nil then return path end
        local s = ffi.string(p)
        ffi.C.free(p)
        return s
    end
end

function M.getcwd()
    if M.is_windows then
        local buf = ffi.new("char[4096]")
        local n = ffi.C.GetCurrentDirectoryA(4096, buf)
        return ffi.string(buf, n)
    else
        local buf = ffi.new("char[4096]")
        ffi.C.getcwd(buf, 4096)
        return ffi.string(buf)
    end
end

function M.chdir(dir)
    if M.is_windows then
        assert(ffi.C.SetCurrentDirectoryA(dir) ~= 0, "chdir failed: " .. dir)
    else
        assert(ffi.C.chdir(dir) == 0, "chdir failed: " .. dir)
    end
end

-- Sleep for `seconds` (fractional seconds supported)
function M.sleep(seconds)
    local s = tonumber(seconds) or 0
    if s <= 0 then return end
    if M.is_windows then
        ffi.C.Sleep(math.floor(s * 1000 + 0.5))
    else
        ffi.C.sleep(math.max(1, math.floor(s + 0.5)))
    end
end

-- Runs a shell command inside `cwd` (optional) and returns exit_code (0 = success)
function M.exec(cmd, cwd)
    local prev = M.getcwd()
    if cwd then M.chdir(cwd) end
    local ok, why, code = os.execute(cmd)
    if cwd then M.chdir(prev) end
    -- LuaJIT 2.1 returns numeric status or (true/nil, "exit", code) depending on build flags
    if type(ok) == "number" then
        if not M.is_windows and ok > 255 then
            return math.floor(ok / 256)
        end
        return ok
    end
    if ok == true then return 0 end
    return code or 1
end

return M
