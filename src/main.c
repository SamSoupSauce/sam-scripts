#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

#ifdef _WIN32
  #include <windows.h>
  #include <direct.h>
  #define PATH_SEP '\\'
  #define MKDIR(p) _mkdir(p)
#else
  #include <unistd.h>
  #include <sys/stat.h>
  #include <sys/types.h>
  #define PATH_SEP '/'
  #define MKDIR(p) mkdir((p), 0755)
#endif

#include <lua.h>
#include <lualib.h>
#include <lauxlib.h>
#include "ss_embed.h"

#define SS_PATH_MAX 4096

static int path_exists(const char *path) {
#ifdef _WIN32
    DWORD attr = GetFileAttributesA(path);
    return (attr != INVALID_FILE_ATTRIBUTES);
#else
    struct stat st;
    return (stat(path, &st) == 0);
#endif
}

static int is_dir(const char *path) {
#ifdef _WIN32
    DWORD attr = GetFileAttributesA(path);
    return (attr != INVALID_FILE_ATTRIBUTES) && (attr & FILE_ATTRIBUTE_DIRECTORY);
#else
    struct stat st;
    return (stat(path, &st) == 0) && S_ISDIR(st.st_mode);
#endif
}

static int resolve_home(char *buf, size_t size) {
#ifdef _WIN32
    const char *up = getenv("USERPROFILE");
    if (up && up[0]) {
        int n = snprintf(buf, size, "%s", up);
        return (n >= 0 && (size_t)n < size) ? 1 : 0;
    }
    const char *hd = getenv("HOMEDRIVE");
    const char *hp = getenv("HOMEPATH");
    if (hd && hp && hd[0] && hp[0]) {
        int n = snprintf(buf, size, "%s%s", hd, hp);
        return (n >= 0 && (size_t)n < size) ? 1 : 0;
    }
#endif
    const char *home = getenv("HOME");
    if (home && home[0]) {
        int n = snprintf(buf, size, "%s", home);
        return (n >= 0 && (size_t)n < size) ? 1 : 0;
    }
#ifdef __ANDROID__
    if (is_dir("/data/data/com.termux/files/home")) {
        int n = snprintf(buf, size, "/data/data/com.termux/files/home");
        return (n >= 0 && (size_t)n < size) ? 1 : 0;
    }
    const char *ext = getenv("EXTERNAL_STORAGE");
    if (ext && ext[0]) {
        int n = snprintf(buf, size, "%s", ext);
        return (n >= 0 && (size_t)n < size) ? 1 : 0;
    }
    if (is_dir("/sdcard")) {
        int n = snprintf(buf, size, "/sdcard");
        return (n >= 0 && (size_t)n < size) ? 1 : 0;
    }
#endif
    return 0;
}

static int ensure_dir(const char *dir) {
    if (is_dir(dir)) return 1;
    if (MKDIR(dir) == 0 || errno == EEXIST) return 1;
    return 0;
}

static int write_embedded_lua(const char *dst_path) {
    FILE *f = fopen(dst_path, "wb");
    if (!f) return 0;
    size_t written = fwrite(SS_LUA_BYTES, 1, SS_LUA_LEN, f);
    fclose(f);
    return (written == SS_LUA_LEN);
}

int main(int argc, char **argv) {
#ifdef _WIN32
    SetConsoleOutputCP(CP_UTF8);
    SetConsoleCP(CP_UTF8);
#endif
    char home[SS_PATH_MAX];
    char ss_dir[SS_PATH_MAX + 16];
    char ss_lua[SS_PATH_MAX + 32];

    if (!resolve_home(home, sizeof(home))) {
        fprintf(stderr, "ss: unable to determine home directory\n");
        return 1;
    }

    int dir_len = snprintf(ss_dir, sizeof(ss_dir), "%s%c.ss", home, PATH_SEP);
    if (dir_len < 0 || (size_t)dir_len >= sizeof(ss_dir)) {
        fprintf(stderr, "ss: home path too long\n");
        return 1;
    }
    if (!ensure_dir(ss_dir)) {
        fprintf(stderr, "ss: failed to create directory %s: %s\n", ss_dir, strerror(errno));
        return 1;
    }

    int lua_len = snprintf(ss_lua, sizeof(ss_lua), "%s%css.lua", ss_dir, PATH_SEP);
    if (lua_len < 0 || (size_t)lua_len >= sizeof(ss_lua)) {
        fprintf(stderr, "ss: script path too long\n");
        return 1;
    }
    if (!path_exists(ss_lua)) {
        if (!write_embedded_lua(ss_lua)) {
            fprintf(stderr, "ss: failed to extract default %s: %s\n", ss_lua, strerror(errno));
            return 1;
        }
    }

    lua_State *L = luaL_newstate();
    if (!L) {
        fprintf(stderr, "ss: failed to initialize LuaJIT VM\n");
        return 1;
    }
    luaL_openlibs(L);

    extern int luaopen_argparse(lua_State *L);

    /* Inside main() right after luaL_openlibs(L): */
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "preload");
    lua_pushcfunction(L, luaopen_argparse);
    lua_setfield(L, -2, "argparse");
    lua_pop(L, 2);

    extern int luaopen_yaml(lua_State *L);
    /* Inside your package.preload setup: */
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "preload");
    lua_pushcfunction(L, luaopen_yaml);
    lua_setfield(L, -2, "yaml");
    lua_pop(L, 2);

    extern int luaopen_ipc(lua_State *L);
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "preload");
    lua_pushcfunction(L, luaopen_ipc);
    lua_setfield(L, -2, "ipc");
    lua_pop(L, 2);

    /* Populate global `arg` table matching standard `luajit ~/.ss/ss.lua <args...>` */
    lua_createtable(L, argc, 1);
    lua_pushstring(L, ss_lua);
    lua_rawseti(L, -2, 0);
    for (int i = 1; i < argc; i++) {
        lua_pushstring(L, argv[i]);
        lua_rawseti(L, -2, i);
    }
    lua_setglobal(L, "arg");

    if (luaL_dofile(L, ss_lua) != 0) {
        const char *err = lua_tostring(L, -1);
        fprintf(stderr, "ss: %s\n", err ? err : "unknown Lua error");
        lua_close(L);
        return 1;
    }

    lua_close(L);
    return 0;
}