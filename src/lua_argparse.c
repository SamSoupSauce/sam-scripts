/* lua_argparse.c â€” Exposes C cofyc/argparse to LuaJIT via require("argparse") */
#include <stdlib.h>
#include <string.h>
#include <lua.h>
#include <lauxlib.h>
#include "argparse.h"

typedef struct {
    int kind; /* 0 = bool, 1 = string, 2 = int, 3 = float */
    char *key;
    int bool_val;
    const char *str_val;
    int int_val;
    float float_val;
} option_slot_t;

static int l_argparse_parse(lua_State *L) {
    /* arg 1: spec table { description, epilog, usage = {...}, options = {...} } */
    /* arg 2: argv table (1-based array of strings, or nil to use global `arg`) */
    luaL_checktype(L, 1, LUA_TTABLE);

    /* Extract description & epilog */
    lua_getfield(L, 1, "description");
    const char *description = lua_isstring(L, -1) ? lua_tostring(L, -1) : NULL;
    lua_pop(L, 1);

    lua_getfield(L, 1, "epilog");
    const char *epilog = lua_isstring(L, -1) ? lua_tostring(L, -1) : NULL;
    lua_pop(L, 1);

    /* Extract usage array (NULL-terminated const char **) */
    const char **usages = NULL;
    lua_getfield(L, 1, "usage");
    if (lua_istable(L, -1)) {
        size_t ulen = lua_objlen(L, -1);
        usages = (const char **)calloc(ulen + 1, sizeof(char *));
        for (size_t i = 0; i < ulen; i++) {
            lua_rawgeti(L, -1, (int)(i + 1));
            usages[i] = lua_tostring(L, -1);
            lua_pop(L, 1);
        }
        usages[ulen] = NULL;
    }
    lua_pop(L, 1);

    /* Extract options array */
    lua_getfield(L, 1, "options");
    size_t opt_count = lua_istable(L, -1) ? lua_objlen(L, -1) : 0;

    /* Allocate +2 slots for OPT_HELP() and OPT_END() */
    struct argparse_option *c_opts = (struct argparse_option *)calloc(opt_count + 2, sizeof(struct argparse_option));
    option_slot_t *slots = (option_slot_t *)calloc(opt_count, sizeof(option_slot_t));

    struct argparse_option help_opt = OPT_HELP();
    memcpy(&c_opts[0], &help_opt, sizeof(struct argparse_option));

    for (size_t i = 0; i < opt_count; i++) {
        lua_rawgeti(L, -1, (int)(i + 1));
        luaL_checktype(L, -1, LUA_TTABLE);

        lua_getfield(L, -1, "type");
        const char *otype = lua_isstring(L, -1) ? lua_tostring(L, -1) : "boolean";
        lua_pop(L, 1);

        lua_getfield(L, -1, "short");
        const char *oshort = lua_isstring(L, -1) ? lua_tostring(L, -1) : NULL;
        lua_pop(L, 1);

        lua_getfield(L, -1, "long");
        const char *olong = lua_isstring(L, -1) ? lua_tostring(L, -1) : NULL;
        lua_pop(L, 1);

        lua_getfield(L, -1, "help");
        const char *ohelp = lua_isstring(L, -1) ? lua_tostring(L, -1) : "";
        lua_pop(L, 1);

        lua_getfield(L, -1, "key");
        const char *okey = lua_isstring(L, -1) ? lua_tostring(L, -1) : (olong ? olong : oshort);
        lua_pop(L, 1);

        slots[i].key = okey ? strdup(okey) : strdup("opt");
        int short_char = (oshort && oshort[0]) ? (int)(unsigned char)oshort[0] : 0;

        if (strcmp(otype, "string") == 0) {
            slots[i].kind = 1;
            lua_getfield(L, -1, "default");
            slots[i].str_val = lua_isstring(L, -1) ? lua_tostring(L, -1) : NULL;
            lua_pop(L, 1);
            struct argparse_option o = OPT_STRING(short_char, olong, &slots[i].str_val, ohelp, NULL, 0, 0);
            memcpy(&c_opts[i + 1], &o, sizeof(struct argparse_option));
        } else if (strcmp(otype, "integer") == 0 || strcmp(otype, "int") == 0) {
            slots[i].kind = 2;
            lua_getfield(L, -1, "default");
            slots[i].int_val = lua_isnumber(L, -1) ? (int)lua_tointeger(L, -1) : 0;
            lua_pop(L, 1);
            struct argparse_option o = OPT_INTEGER(short_char, olong, &slots[i].int_val, ohelp, NULL, 0, 0);
            memcpy(&c_opts[i + 1], &o, sizeof(struct argparse_option));
        } else if (strcmp(otype, "float") == 0) {
            slots[i].kind = 3;
            lua_getfield(L, -1, "default");
            slots[i].float_val = lua_isnumber(L, -1) ? (float)lua_tonumber(L, -1) : 0.0f;
            lua_pop(L, 1);
            struct argparse_option o = OPT_FLOAT(short_char, olong, &slots[i].float_val, ohelp, NULL, 0, 0);
            memcpy(&c_opts[i + 1], &o, sizeof(struct argparse_option));
        } else {
            slots[i].kind = 0;
            lua_getfield(L, -1, "default");
            slots[i].bool_val = lua_toboolean(L, -1);
            lua_pop(L, 1);
            struct argparse_option o = OPT_BOOLEAN(short_char, olong, &slots[i].bool_val, ohelp, NULL, 0, 0);
            memcpy(&c_opts[i + 1], &o, sizeof(struct argparse_option));
        }

        lua_pop(L, 1); /* pop option table */
    }
    lua_pop(L, 1); /* pop options array */

    struct argparse_option end_opt = OPT_END();
    memcpy(&c_opts[opt_count + 1], &end_opt, sizeof(struct argparse_option));

    /* Build C argv array (argv[0] = progname, argv[1..n] = args) */
    lua_getfield(L, 1, "prog");
    const char *prog = lua_isstring(L, -1) ? lua_tostring(L, -1) : "ss";
    lua_pop(L, 1);

    int use_global_arg = 0;
    if (lua_istable(L, 2)) {
        lua_pushvalue(L, 2);
    } else {
        lua_getglobal(L, "arg");
        use_global_arg = 1;
    }

    size_t argc_in = lua_istable(L, -1) ? lua_objlen(L, -1) : 0;
    int c_argc = (int)(argc_in + 1);
    const char **c_argv = (const char **)calloc((size_t)c_argc + 1, sizeof(char *));
    c_argv[0] = prog;
    for (size_t i = 0; i < argc_in; i++) {
        lua_rawgeti(L, -1, (int)(i + 1));
        c_argv[i + 1] = lua_tostring(L, -1);
        lua_pop(L, 1);
    }
    c_argv[c_argc] = NULL;
    (void)use_global_arg;

    /* Run cofyc/argparse */
    struct argparse parser;
    argparse_init(&parser, c_opts, usages, 0);
    argparse_describe(&parser, description, epilog);
    int remaining = argparse_parse(&parser, c_argc, c_argv);

    /* Return (opts_table, rest_array) */
    lua_createtable(L, 0, (int)opt_count);
    for (size_t i = 0; i < opt_count; i++) {
        if (slots[i].kind == 0) {
            lua_pushboolean(L, slots[i].bool_val != 0);
        } else if (slots[i].kind == 1) {
            if (slots[i].str_val) lua_pushstring(L, slots[i].str_val);
            else lua_pushnil(L);
        } else if (slots[i].kind == 2) {
            lua_pushinteger(L, slots[i].int_val);
        } else {
            lua_pushnumber(L, slots[i].float_val);
        }
        lua_setfield(L, -2, slots[i].key);
        free(slots[i].key);
    }

    lua_createtable(L, remaining, 0);
    for (int i = 0; i < remaining; i++) {
        lua_pushstring(L, c_argv[i]);
        lua_rawseti(L, -2, i + 1);
    }

    free(c_argv);
    free(slots);
    free(c_opts);
    free((void *)usages);

    return 2;
}

int luaopen_argparse(lua_State *L) {
    lua_createtable(L, 0, 1);
    lua_pushcfunction(L, l_argparse_parse);
    lua_setfield(L, -2, "parse");
    return 1;
}


