file(READ "${SRC}" HEX_DATA HEX)
string(LENGTH "${HEX_DATA}" HEX_LEN)
math(EXPR BYTE_LEN "${HEX_LEN} / 2")

string(REGEX REPLACE "([0-9a-f][0-9a-f])" "0x\\1, " C_BYTES "${HEX_DATA}")

file(WRITE "${DST}"
"#ifndef SS_EMBED_H\n"
"#define SS_EMBED_H\n"
"#include <stddef.h>\n"
"static const unsigned char SS_LUA_BYTES[] = {\n    ${C_BYTES}\n};\n"
"static const size_t SS_LUA_LEN = ${BYTE_LEN};\n"
"#endif\n"
)
