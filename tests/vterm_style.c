/* Read the terminal's cells after actual ANSI updates. No display or fonts needed. */
#include <stdio.h>
#include <string.h>
#include <tidal.h>
#include <vterm.h>

enum { WIDTH = 17, HEIGHT = 4 };

static int color_matches(const VTermColor *color, uint32_t rgb, int mode, int background) {
    if (mode == 2)
        return background ? VTERM_COLOR_IS_DEFAULT_BG(color) : VTERM_COLOR_IS_DEFAULT_FG(color);
    if (VTERM_COLOR_IS_DEFAULT_BG(color) || VTERM_COLOR_IS_DEFAULT_FG(color)) return 0;
    if (mode == 1) {
        uint32_t converted[2];
        return VTERM_COLOR_IS_INDEXED(color) && tidal_indexed_color(rgb, converted)
            && color->indexed.idx == converted[0];
    }
    return VTERM_COLOR_IS_RGB(color) && color->rgb.red == (rgb >> 16)
        && color->rgb.green == ((rgb >> 8) & 255) && color->rgb.blue == (rgb & 255);
}

static void print_color(const VTermColor *color) {
    if (VTERM_COLOR_IS_DEFAULT_FG(color) || VTERM_COLOR_IS_DEFAULT_BG(color)) {
        fputs("default", stderr);
    } else if (VTERM_COLOR_IS_INDEXED(color)) {
        fprintf(stderr, "index %u", color->indexed.idx);
    } else {
        fprintf(stderr, "%02x%02x%02x", color->rgb.red, color->rgb.green, color->rgb.blue);
    }
}

static unsigned attributes(VTermScreenCellAttrs a) {
    /* libvterm 0.3 has no dim field. */
    return (a.bold ? TIDAL_BOLD : 0) | (a.italic ? TIDAL_ITALIC : 0)
        | (a.underline ? TIDAL_UNDERLINE : 0) | (a.reverse ? TIDAL_REVERSE : 0)
        | (a.strike ? TIDAL_STRIKE : 0);
}

/* Text subsequently written by the host must not inherit the last cell's style. */
static int pen_reset(VTermState *state) {
    VTermValue value;
    VTermAttr flags[] = {VTERM_ATTR_BOLD, VTERM_ATTR_ITALIC, VTERM_ATTR_REVERSE, VTERM_ATTR_STRIKE};
    for (size_t i = 0; i < sizeof flags / sizeof *flags; ++i)
        if (!vterm_state_get_penattr(state, flags[i], &value) || value.boolean) return 0;
    return vterm_state_get_penattr(state, VTERM_ATTR_UNDERLINE, &value) && !value.number
        && vterm_state_get_penattr(state, VTERM_ATTR_FOREGROUND, &value)
        && VTERM_COLOR_IS_DEFAULT_FG(&value.color)
        && vterm_state_get_penattr(state, VTERM_ATTR_BACKGROUND, &value)
        && VTERM_COLOR_IS_DEFAULT_BG(&value.color);
}

static int check(tidal_ctx *ui, VTermScreen *screen, int top, int mode) {
    for (int y = 0; y < HEIGHT; ++y) {
        for (int x = 0; x < WIDTH; ++x) {
            uint32_t expected[14];
            VTermScreenCell cell;
            if (!tidal_cell_at(ui, x, y, expected)) return 0;
            if (!expected[10]) continue; /* continuation of a wide glyph */
            if (!vterm_screen_get_cell(screen, (VTermPos){top + y, x}, &cell)) return 0;
            if (cell.chars[0] != expected[0] || (unsigned)cell.width != expected[10]
                || attributes(cell.attrs) != expected[13]
                || !color_matches(&cell.fg, expected[11], mode, 0)
                || !color_matches(&cell.bg, expected[12], mode, 1)) {
                fprintf(stderr, "cell (%d,%d) expected U+%04x width %u attrs %u fg %06x bg %06x, "
                        "got U+%04x width %d attrs %u fg ", x, y, expected[0], expected[10],
                        expected[13], expected[11], expected[12], cell.chars[0],
                        cell.width, attributes(cell.attrs));
                print_color(&cell.fg);
                fputs(" bg ", stderr);
                print_color(&cell.bg);
                fputc('\n', stderr);
                return 0;
            }
        }
    }
    return 1;
}

static int play(int relative) {
    const char *start = relative ? "\033[?7lhost\r\n" : "\033[?7l";
    uint32_t (*render)(tidal_ctx *) = relative ? tidal_render_inline : tidal_render;
    int success = 0;
    tidal_ctx *ui = tidal_create(WIDTH, HEIGHT);
    VTerm *term = vterm_new(HEIGHT + relative, WIDTH);
    if (!ui || !term) goto done;
    vterm_set_utf8(term, 1);
    VTermScreen *screen = vterm_obtain_screen(term);
    VTermState *state = vterm_obtain_state(term);
    if (!screen || !state) goto done;
    vterm_screen_reset(screen, 1);
    if (vterm_input_write(term, start, strlen(start)) != strlen(start)) goto done;

    /* Keep one terminal and one grid through every mode change. */
    tidal_fill(ui, 0, 0, WIDTH, HEIGHT, '.', 0xb7d9ed, 0x1b2330, 0);
    for (int pass = 0; pass < 4; ++pass) {
        int mode = pass % 3; /* RGB, indexed, mono, back to RGB */
        if (!tidal_set_mode(ui, mode)) goto done;
        for (unsigned i = 0; i < 32; ++i) {
            unsigned flags = (i & 1u) | ((i & 30u) << 1); /* skip the dim bit */
            /* Change only the attributes, foreground or background in each row.
             * A blank cell can have a visible background or underline. */
            tidal_fill(ui, 2, 0, 12, 1, 'A', 0xe7b144, 0x102130, flags);
            tidal_fill(ui, 3, 1, 10, 1, 'x', i * 0x080401, 0x102130, TIDAL_ITALIC);
            tidal_fill(ui, 0, 2, WIDTH, 1, ' ', 0xabcdef, i * 0x080808, TIDAL_UNDERLINE);
            if (i % 2) {
                tidal_fill(ui, 15, 3, 2, 1, '-', 0x111111, 0xb2a485, TIDAL_REVERSE);
            } else if (tidal_text(ui, 15, 3, 2, "海", 3, 0xb2a485, 0x111111, flags) != 2) {
                goto done;
            }
            uint32_t length = render(ui);
            if (!length || length == TIDAL_RENDER_ERROR
                || vterm_input_write(term, (const char *)tidal_output(ui), length) != length
                || !check(ui, screen, relative, mode) || !pen_reset(state) || render(ui) != 0) {
                fprintf(stderr, "inline=%d mode=%d step=%u\n", relative, mode, i);
                goto done;
            }
        }
    }
    if (relative) {
        char line[WIDTH];
        size_t n = vterm_screen_get_text(screen, line, sizeof line, (VTermRect){0, 1, 0, WIDTH});
        if (n != 4 || memcmp(line, "host", 4)) goto done;
    }
    success = 1;
done:
    if (ui) tidal_destroy(ui);
    if (term) vterm_free(term);
    return success;
}

int main(void) {
    if (!play(0) || !play(1)) return 1;
    puts("PASS libvterm styles across 256 fullscreen and inline frames");
    return 0;
}
