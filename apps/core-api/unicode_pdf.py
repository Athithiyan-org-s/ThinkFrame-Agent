"""One-shot local renderer for plain text requiring shaping and font fallback."""
import ctypes as c
import json
import resource
import sys

# Pango layout units are 1/1024 of a device unit (points for a PDF).
SCALE = 1024
MAX_BYTES = 384 * 1024
Ptr, Int, Double, Text = c.c_void_p, c.c_int, c.c_double, c.c_char_p
Write = c.CFUNCTYPE(Int, Ptr, Ptr, c.c_uint)


class Box(c.Structure):
    _fields_ = [(name, Int) for name in ("x", "y", "width", "height")]


def bind(lib, symbol, result, *args):
    fn = getattr(lib, symbol)
    fn.restype, fn.argtypes = result, args
    return fn


def render(blocks):
    # Use the distribution's shared libraries. No font paths, file handles
    # or renderer options are accepted from the document.
    cairo = c.CDLL("libcairo.so.2")
    pango = c.CDLL("libpangocairo-1.0.so.0")
    output = bytearray()

    @Write
    def append(_, data, length):
        if len(output) + length > MAX_BYTES:
            return 11  # CAIRO_STATUS_WRITE_ERROR
        output.extend(c.string_at(data, length))
        return 0

    width, height, margin = 595, 842, 54
    surface = bind(cairo, "cairo_pdf_surface_create_for_stream", Ptr, Write, Ptr, Double, Double)(
        append, None, width, height)
    bind(cairo, "cairo_pdf_surface_set_metadata", None, Ptr, Int, Text)(surface, 0, blocks[0][1].encode("utf-8"))
    ctx = bind(cairo, "cairo_create", Ptr, Ptr)(surface)
    bind(cairo, "cairo_set_source_rgb", None, Ptr, Double, Double, Double)(ctx, .07, .19, .29)
    move = bind(cairo, "cairo_move_to", None, Ptr, Double, Double)
    new_page = bind(cairo, "cairo_show_page", None, Ptr)
    draw = bind(pango, "pango_cairo_show_layout_line", None, Ptr, Ptr)
    layout = bind(pango, "pango_cairo_create_layout", Ptr, Ptr)(ctx)
    bind(pango, "pango_layout_set_width", None, Ptr, Int)(layout, (width - 2 * margin) * SCALE)
    bind(pango, "pango_layout_set_wrap", None, Ptr, Int)(layout, 2)  # PANGO_WRAP_WORD_CHAR
    set_text = bind(pango, "pango_layout_set_text", None, Ptr, Text, Int)
    set_font = bind(pango, "pango_layout_set_font_description", None, Ptr, Ptr)
    missing = bind(pango, "pango_layout_get_unknown_glyphs_count", Int, Ptr)
    iterator = bind(pango, "pango_layout_get_iter", Ptr, Ptr)
    line = bind(pango, "pango_layout_iter_get_line_readonly", Ptr, Ptr)
    extents = bind(pango, "pango_layout_iter_get_line_extents", None, Ptr, c.POINTER(Box), c.POINTER(Box))
    baseline = bind(pango, "pango_layout_iter_get_baseline", Int, Ptr)
    advance = bind(pango, "pango_layout_iter_next_line", Int, Ptr)
    release = bind(pango, "pango_layout_iter_free", None, Ptr)
    font = bind(pango, "pango_font_description_from_string", Ptr, Text)
    styles = {"title": font(b"Noto Sans Bold 21px"), "heading": font(b"Noto Sans Bold 15px"),
              "body": font(b"Noto Sans 11px"), "table": font(b"Noto Sans 11px")}
    y, page = margin, 1
    for role, text in blocks:
        set_font(layout, styles[role])
        set_text(layout, text.expandtabs(4).encode("utf-8"), -1)
        if missing(layout):
            raise ValueError("Missing glyph")
        lines = iterator(layout)
        while True:
            ink, box = Box(), Box()
            extents(lines, c.byref(ink), c.byref(box))
            top = min(box.y, ink.y)
            bottom = max(box.y + box.height, ink.y + ink.height)
            step = (bottom - top) / SCALE + 2
            if step > height - 2 * margin or box.width > (width - 2 * margin) * SCALE:
                raise ValueError("Line too large")
            if y + step > height - margin:
                if page >= 100:
                    raise OverflowError()
                new_page(ctx)
                page += 1
                y = margin
            move(ctx, margin + box.x / SCALE, y + (baseline(lines) - top) / SCALE)
            draw(ctx, line(lines))
            y += step
            if not advance(lines):
                break
        release(lines)
        y += 9
    for desc in styles.values():
        bind(pango, "pango_font_description_free", None, Ptr)(desc)
    bind(pango, "g_object_unref", None, Ptr)(layout)
    bind(cairo, "cairo_destroy", None, Ptr)(ctx)
    bind(cairo, "cairo_surface_finish", None, Ptr)(surface)
    status = bind(cairo, "cairo_surface_status", Int, Ptr)(surface)
    bind(cairo, "cairo_surface_destroy", None, Ptr)(surface)
    if status:
        raise OverflowError()
    return output


if __name__ == "__main__":
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_CPU, (3, 3))
    resource.setrlimit(resource.RLIMIT_AS, (256 * 1024**2, 256 * 1024**2))
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))
    try:
        sys.stdout.buffer.write(render(json.loads(sys.stdin.buffer.read(256 * 1024 + 1))))
    except OverflowError:
        sys.exit(2)
    except ValueError:
        sys.exit(3)
