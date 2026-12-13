/* tools/gen_embed.c — Generate a C header embedding a binary/text file. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "Usage: %s <input_file> <output_header>\n", argc > 0 ? argv[0] : "gen_embed");
        return 1;
    }

    const char *src_path = argv[1];
    const char *dst_path = argv[2];

    FILE *in = fopen(src_path, "rb");
    if (!in) {
        fprintf(stderr, "gen_embed: failed to open '%s': %s\n", src_path, strerror(errno));
        return 1;
    }

    if (fseek(in, 0, SEEK_END) != 0) {
        fprintf(stderr, "gen_embed: fseek failed on '%s': %s\n", src_path, strerror(errno));
        fclose(in);
        return 1;
    }
    long raw_size = ftell(in);
    if (raw_size < 0) {
        fprintf(stderr, "gen_embed: ftell failed on '%s': %s\n", src_path, strerror(errno));
        fclose(in);
        return 1;
    }
    rewind(in);

    size_t len = (size_t)raw_size;
    unsigned char *buf = NULL;
    if (len > 0) {
        buf = (unsigned char *)malloc(len);
        if (!buf) {
            fprintf(stderr, "gen_embed: out of memory (%zu bytes)\n", len);
            fclose(in);
            return 1;
        }
        size_t nread = fread(buf, 1, len, in);
        if (nread != len) {
            fprintf(stderr, "gen_embed: failed to read '%s'\n", src_path);
            free(buf);
            fclose(in);
            return 1;
        }
    }
    fclose(in);

    FILE *out = fopen(dst_path, "wb");
    if (!out) {
        fprintf(stderr, "gen_embed: failed to open '%s': %s\n", dst_path, strerror(errno));
        free(buf);
        return 1;
    }

    fprintf(out, "#ifndef SS_EMBED_H\n");
    fprintf(out, "#define SS_EMBED_H\n");
    fprintf(out, "#include <stddef.h>\n");
    fprintf(out, "static const unsigned char SS_LUA_BYTES[] = {\n");

    if (len == 0) {
        fprintf(out, "    0x00\n");
    } else {
        for (size_t i = 0; i < len; i++) {
            if (i % 16 == 0) {
                fprintf(out, "    ");
            }
            fprintf(out, "0x%02x", buf[i]);
            if (i + 1 < len) {
                fprintf(out, (i % 16 == 15) ? ",\n" : ", ");
            } else {
                fprintf(out, "\n");
            }
        }
    }

    fprintf(out, "};\n");
    fprintf(out, "static const size_t SS_LUA_LEN = %zu;\n", len);
    fprintf(out, "#endif\n");

    if (ferror(out) || fclose(out) != 0) {
        fprintf(stderr, "gen_embed: failed writing '%s'\n", dst_path);
        free(buf);
        return 1;
    }

    free(buf);
    return 0;
}
