#include <lua.h>
#include <lauxlib.h>
#include <yaml.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <math.h>
#ifndef INFINITY
#define INFINITY (1e300 * 1e300)
#endif
#ifndef NAN
#define NAN (INFINITY - INFINITY)
#endif
#include <errno.h>

/* -------------------------------------------------------------------------
 * Scalar type resolution (YAML 1.2 Core Schema)
 * ------------------------------------------------------------------------- */
static int is_plain_style(yaml_scalar_style_t style) {
    return style == YAML_PLAIN_SCALAR_STYLE;
}

static void push_yaml_scalar(lua_State *L, yaml_node_t *node) {
    const char *val = (const char *)node->data.scalar.value;
    size_t len = node->data.scalar.length;

    /* Quoted or block scalars are always strings */
    if (!is_plain_style(node->data.scalar.style)) {
        lua_pushlstring(L, val, len);
        return;
    }

    /* Empty or explicit null */
    if (len == 0 ||
        (len == 1 && val[0] == '~') ||
        (len == 4 && (strcmp(val, "null") == 0 || strcmp(val, "Null") == 0 || strcmp(val, "NULL") == 0))) {
        lua_pushnil(L);
        return;
    }

    /* Booleans */
    if ((len == 4 && (strcmp(val, "true") == 0 || strcmp(val, "True") == 0 || strcmp(val, "TRUE") == 0))) {
        lua_pushboolean(L, 1);
        return;
    }
    if ((len == 5 && (strcmp(val, "false") == 0 || strcmp(val, "False") == 0 || strcmp(val, "FALSE") == 0))) {
        lua_pushboolean(L, 0);
        return;
    }

    /* Integers (base 10, 0x hex, 0o octal) */
    if (len > 0) {
        char *endptr = NULL;
        errno = 0;
        if (len > 2 && val[0] == '0' && (val[1] == 'x' || val[1] == 'X')) {
            long long iv = strtoll(val + 2, &endptr, 16);
            if (errno == 0 && endptr == val + len) {
                lua_pushnumber(L, (lua_Number)iv);
                return;
            }
        } else if (len > 2 && val[0] == '0' && (val[1] == 'o' || val[1] == 'O')) {
            long long iv = strtoll(val + 2, &endptr, 8);
            if (errno == 0 && endptr == val + len) {
                lua_pushnumber(L, (lua_Number)iv);
                return;
            }
        } else {
            long long iv = strtoll(val, &endptr, 10);
            if (errno == 0 && endptr == val + len) {
                lua_pushnumber(L, (lua_Number)iv);
                return;
            }
        }

        /* Floating point (.inf, -.inf, .nan, standard float) */
        if ((len == 4 && (strcmp(val, ".inf") == 0 || strcmp(val, ".Inf") == 0 || strcmp(val, ".INF") == 0)) ||
            (len == 5 && (strcmp(val, "+.inf") == 0 || strcmp(val, "+.Inf") == 0 || strcmp(val, "+.INF") == 0))) {
            lua_pushnumber(L, (lua_Number)INFINITY);
            return;
        }
        if (len == 5 && (strcmp(val, "-.inf") == 0 || strcmp(val, "-.Inf") == 0 || strcmp(val, "-.INF") == 0)) {
            lua_pushnumber(L, (lua_Number)(-INFINITY));
            return;
        }
        if (len == 4 && (strcmp(val, ".nan") == 0 || strcmp(val, ".NaN") == 0 || strcmp(val, ".NAN") == 0)) {
            lua_pushnumber(L, (lua_Number)NAN);
            return;
        }

        errno = 0;
        double dv = strtod(val, &endptr);
        if (errno == 0 && endptr == val + len && !isspace((unsigned char)val[0])) {
            lua_pushnumber(L, (lua_Number)dv);
            return;
        }
    }

    /* Fallback: plain string */
    lua_pushlstring(L, val, len);
}

/* -------------------------------------------------------------------------
 * Recursive DOM -> Lua Table Walker (with cycle guard for cyclic aliases)
 * ------------------------------------------------------------------------- */
static int push_yaml_node(lua_State *L, yaml_document_t *doc, int node_idx, int depth) {
    if (depth > 128) {
        return luaL_error(L, "yaml: maximum nesting depth (128) exceeded");
    }

    yaml_node_t *node = yaml_document_get_node(doc, node_idx);
    if (!node) {
        lua_pushnil(L);
        return 1;
    }

    switch (node->type) {
        case YAML_SCALAR_NODE:
            push_yaml_scalar(L, node);
            return 1;

        case YAML_SEQUENCE_NODE: {
            yaml_node_item_t *item;
            int lua_idx = 1;
            lua_newtable(L);
            for (item = node->data.sequence.items.start;
                 item < node->data.sequence.items.top;
                 item++) {
                push_yaml_node(L, doc, *item, depth + 1);
                lua_rawseti(L, -2, lua_idx++);
            }
            return 1;
        }

        case YAML_MAPPING_NODE: {
            yaml_node_pair_t *pair;
            lua_newtable(L);
            for (pair = node->data.mapping.pairs.start;
                 pair < node->data.mapping.pairs.top;
                 pair++) {
                push_yaml_node(L, doc, pair->key, depth + 1);
                if (lua_isnil(L, -1)) {
                    lua_pop(L, 1); /* Skip nil keys */
                    continue;
                }
                push_yaml_node(L, doc, pair->value, depth + 1);
                lua_rawset(L, -3);
            }
            return 1;
        }

        default:
            lua_pushnil(L);
            return 1;
    }
}

/* -------------------------------------------------------------------------
 * yaml.parse(str) -> value | (nil, err_msg)
 * ------------------------------------------------------------------------- */
static int l_yaml_parse(lua_State *L) {
    size_t len = 0;
    const char *input = luaL_checklstring(L, 1, &len);

    yaml_parser_t parser;
    yaml_document_t doc;

    if (!yaml_parser_initialize(&parser)) {
        lua_pushnil(L);
        lua_pushstring(L, "yaml: failed to initialize parser");
        return 2;
    }

    yaml_parser_set_input_string(&parser, (const unsigned char *)input, len);

    if (!yaml_parser_load(&parser, &doc)) {
        char errbuf[512];
        snprintf(errbuf, sizeof(errbuf), "yaml parse error at line %zu, col %zu: %s",
                 parser.problem_mark.line + 1,
                 parser.problem_mark.column + 1,
                 parser.problem ? parser.problem : "unknown error");
        yaml_parser_delete(&parser);
        lua_pushnil(L);
        lua_pushstring(L, errbuf);
        return 2;
    }

    yaml_node_t *root = yaml_document_get_root_node(&doc);
    if (!root) {
        yaml_document_delete(&doc);
        yaml_parser_delete(&parser);
        lua_pushnil(L);
        return 1;
    }

    /* Root node in libyaml document is always index 1 */
    push_yaml_node(L, &doc, 1, 0);

    yaml_document_delete(&doc);
    yaml_parser_delete(&parser);
    return 1;
}

/* -------------------------------------------------------------------------
 * yaml.parse_frontmatter(str) -> (meta_table, body_str) | (nil, err_msg)
 * Extracts leading "---\n ... \n---\n" YAML block from Markdown files.
 * If no frontmatter is present, returns ({}, original_str).
 * ------------------------------------------------------------------------- */
static int l_yaml_parse_frontmatter(lua_State *L) {
    size_t len = 0;
    const char *src = luaL_checklstring(L, 1, &len);

    /* Must start with "---" followed by \n or \r\n */
    if (len < 4 || strncmp(src, "---", 3) != 0 ||
        (src[3] != '\n' && !(src[3] == '\r' && len >= 5 && src[4] == '\n'))) {
        lua_newtable(L);
        lua_pushvalue(L, 1);
        return 2;
    }

    size_t yaml_start = (src[3] == '\r') ? 5 : 4;
    const char *p = src + yaml_start;
    const char *end = src + len;
    const char *yaml_end = NULL;
    const char *body_start = NULL;

    /* Scan line-by-line for closing "---" or "..." */
    while (p < end) {
        const char *line_end = memchr(p, '\n', (size_t)(end - p));
        size_t line_len = line_end ? (size_t)(line_end - p) : (size_t)(end - p);
        size_t clean_len = (line_len > 0 && p[line_len - 1] == '\r') ? line_len - 1 : line_len;

        if (clean_len == 3 && (strncmp(p, "---", 3) == 0 || strncmp(p, "...", 3) == 0)) {
            yaml_end = p;
            body_start = line_end ? (line_end + 1) : end;
            break;
        }
        if (!line_end) break;
        p = line_end + 1;
    }

    if (!yaml_end) {
        lua_pushnil(L);
        lua_pushstring(L, "yaml frontmatter: unclosed '---' block");
        return 2;
    }

    /* Parse the extracted YAML slice */
    lua_pushcfunction(L, l_yaml_parse);
    lua_pushlstring(L, src + yaml_start, (size_t)(yaml_end - (src + yaml_start)));
    if (lua_pcall(L, 1, 2, 0) != 0) {
        return lua_error(L);
    }

    /* If l_yaml_parse returned (nil, err), propagate error */
    if (lua_isnil(L, -2) && lua_isstring(L, -1)) {
        return 2;
    }

    /* Pop second return slot (nil) and push body string */
    lua_pop(L, 1);
    if (lua_isnil(L, -1)) {
        lua_pop(L, 1);
        lua_newtable(L); /* Empty frontmatter block -> empty table */
    }
    lua_pushlstring(L, body_start, (size_t)(end - body_start));
    return 2;
}

/* -------------------------------------------------------------------------
 * Emitter helpers for yaml.dump(tbl)
 * ------------------------------------------------------------------------- */
static int is_lua_sequence(lua_State *L, int idx) {
    int count = 0;
    int max_idx = 0;
    lua_pushnil(L);
    while (lua_next(L, idx) != 0) {
        lua_pop(L, 1); /* pop value, keep key */
        if (lua_type(L, -1) != LUA_TNUMBER) {
            lua_pop(L, 1);
            return 0;
        }
        lua_Number n = lua_tonumber(L, -1);
        int k = (int)n;
        if (n != (lua_Number)k || k <= 0) {
            lua_pop(L, 1);
            return 0;
        }
        if (k > max_idx) max_idx = k;
        count++;
    }
    return count > 0 && count == max_idx;
}

static int build_yaml_node(lua_State *L, yaml_document_t *doc, int idx, int depth) {
    if (depth > 128) return -1;
    if (idx < 0) idx = lua_gettop(L) + idx + 1;

    int t = lua_type(L, idx);
    switch (t) {
        case LUA_TNIL:
            return yaml_document_add_scalar(doc, NULL, (yaml_char_t *)"null", 4, YAML_PLAIN_SCALAR_STYLE);

        case LUA_TBOOLEAN: {
            int b = lua_toboolean(L, idx);
            const char *s = b ? "true" : "false";
            return yaml_document_add_scalar(doc, NULL, (yaml_char_t *)s, b ? 4 : 5, YAML_PLAIN_SCALAR_STYLE);
        }

        case LUA_TNUMBER: {
            size_t len = 0;
            lua_pushvalue(L, idx);
            const char *s = lua_tolstring(L, -1, &len);
            int id = yaml_document_add_scalar(doc, NULL, (yaml_char_t *)s, (int)len, YAML_PLAIN_SCALAR_STYLE);
            lua_pop(L, 1);
            return id;
        }

        case LUA_TSTRING: {
            size_t len = 0;
            const char *s = lua_tolstring(L, idx, &len);
            yaml_scalar_style_t style = strchr(s, '\n')
                ? YAML_LITERAL_SCALAR_STYLE
                : YAML_DOUBLE_QUOTED_SCALAR_STYLE;
            return yaml_document_add_scalar(doc, NULL, (yaml_char_t *)s, (int)len, style);
        }

        case LUA_TTABLE: {
            if (is_lua_sequence(L, idx)) {
                int seq_id = yaml_document_add_sequence(doc, NULL, YAML_BLOCK_SEQUENCE_STYLE);
                int len = (int)lua_objlen(L, idx);
                for (int i = 1; i <= len; i++) {
                    lua_rawgeti(L, idx, i);
                    int item_id = build_yaml_node(L, doc, -1, depth + 1);
                    lua_pop(L, 1);
                    if (item_id <= 0) return -1;
                    yaml_document_append_sequence_item(doc, seq_id, item_id);
                }
                return seq_id;
            } else {
                int map_id = yaml_document_add_mapping(doc, NULL, YAML_BLOCK_MAPPING_STYLE);
                lua_pushnil(L);
                while (lua_next(L, idx) != 0) {
                    int k_id = build_yaml_node(L, doc, -2, depth + 1);
                    int v_id = build_yaml_node(L, doc, -1, depth + 1);
                    lua_pop(L, 1);
                    if (k_id <= 0 || v_id <= 0) {
                        lua_pop(L, 1);
                        return -1;
                    }
                    yaml_document_append_mapping_pair(doc, map_id, k_id, v_id);
                }
                return map_id;
            }
        }

        default:
            return -1;
    }
}

typedef struct {
    luaL_Buffer buf;
} emit_ctx_t;

static int yaml_lua_write_handler(void *data, unsigned char *buffer, size_t size) {
    emit_ctx_t *ctx = (emit_ctx_t *)data;
    luaL_addlstring(&ctx->buf, (const char *)buffer, size);
    return 1;
}

/* -------------------------------------------------------------------------
 * yaml.dump(value) -> yaml_str | (nil, err_msg)
 * ------------------------------------------------------------------------- */
static int l_yaml_dump(lua_State *L) {
    luaL_checkany(L, 1);

    yaml_emitter_t emitter;
    yaml_document_t doc;
    emit_ctx_t ctx;

    if (!yaml_emitter_initialize(&emitter)) {
        lua_pushnil(L);
        lua_pushstring(L, "yaml: failed to initialize emitter");
        return 2;
    }

    if (!yaml_document_initialize(&doc, NULL, NULL, NULL, 1, 1)) {
        yaml_emitter_delete(&emitter);
        lua_pushnil(L);
        lua_pushstring(L, "yaml: failed to initialize document");
        return 2;
    }

    if (build_yaml_node(L, &doc, 1, 0) <= 0) {
        yaml_document_delete(&doc);
        yaml_emitter_delete(&emitter);
        lua_pushnil(L);
        lua_pushstring(L, "yaml: unsupported Lua type or max depth exceeded");
        return 2;
    }

    luaL_buffinit(L, &ctx.buf);
    yaml_emitter_set_output(&emitter, yaml_lua_write_handler, &ctx);
    yaml_emitter_set_unicode(&emitter, 1);

    if (!yaml_emitter_open(&emitter) ||
        !yaml_emitter_dump(&emitter, &doc) ||
        !yaml_emitter_close(&emitter)) {
        yaml_emitter_delete(&emitter);
        lua_pushnil(L);
        lua_pushstring(L, "yaml: emitter failed");
        return 2;
    }

    /* Note: yaml_emitter_dump takes ownership of and deletes doc */
    yaml_emitter_delete(&emitter);
    luaL_pushresult(&ctx.buf);
    return 1;
}

/* -------------------------------------------------------------------------
 * Module Registration
 * ------------------------------------------------------------------------- */
static const luaL_Reg yaml_funcs[] = {
    { "parse",             l_yaml_parse },
    { "parse_frontmatter", l_yaml_parse_frontmatter },
    { "dump",              l_yaml_dump },
    { NULL, NULL }
};

int luaopen_yaml(lua_State *L) {
    luaL_register(L, "yaml", yaml_funcs);
    return 1;
}