"""In-memory Studio writers. Only literal text and numbers enter the document."""
import csv
from io import BytesIO, StringIO
import math
import re
from threading import BoundedSemaphore
from textwrap import wrap

from fastapi import HTTPException

MAX_BYTES = 384 * 1024
INVALID_TEXT = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ud800-\udfff\ufffe\uffff]")


def checked(value):
    if not isinstance(value, str) or len(value) > 32768 or INVALID_TEXT.search(value):
        raise HTTPException(422, "Use plain document text")
    return value.replace("\r\n", "\n").replace("\r", "\n")


def bounded(stream):
    data = stream.getvalue()
    if not 1 <= len(data) <= MAX_BYTES:
        raise HTTPException(413, "Export exceeds the document size limit")
    return data


def table_rows(rows):
    if (not isinstance(rows, list) or not 1 <= len(rows) <= 2000
            or any(not isinstance(row, list) or len(row) > 64 for row in rows)
            or sum(map(len, rows)) > 12000):
        raise HTTPException(422, "Use a table with up to 2000 rows, 64 columns and 12000 cells")
    for row in rows:
        for cell in row:
            if type(cell) not in (str, int, float, bool, type(None)) or (
                    isinstance(cell, float) and not math.isfinite(cell)):
                raise HTTPException(422, "Use simple table values")
            checked(str(cell))
    return rows


def profile_query(profile):
    """Example PostgreSQL for a local table populated separately by its owner."""
    # Identifiers are quoted even for conventional names. No cell values,
    # credentials, database handles or caller-supplied SQL enter this query.
    fields = []
    for number, field in enumerate(profile.columns, 1):
        name = field.name.replace('"', '""')
        fields.append(f'({number}, d."{name}"::text)')
    values = ",\n      ".join(fields)
    return f"""WITH cells AS (
  SELECT v.position, NULLIF(regexp_replace(v.raw, '^[[:space:]]+|[[:space:]]+$', '', 'g'), '') AS cell
  FROM "dataset" AS d
  CROSS JOIN LATERAL (VALUES
      {values}
  ) AS v(position, raw)
), parsed AS (
  SELECT position, cell, CASE
    WHEN cell ~ '^[+-]?([0-9]{{1,12}}([.][0-9]{{1,8}})?|[.][0-9]{{1,8}})$'
    THEN cell::numeric END AS amount
  FROM cells
)
SELECT position, count(amount) AS numeric_cells,
       count(cell) - count(amount) AS other_cells,
       count(*) - count(cell) AS missing_cells,
       min(amount) AS minimum, max(amount) AS maximum,
       round(avg(amount), 8) AS mean
FROM parsed
GROUP BY position
ORDER BY position"""


def add_profile_sheet(book, profile, header):
    """Chart counts from the same bounded CSV profile used by local analysis."""
    sheet = book.add_worksheet("Column profile")
    sheet.freeze_panes(1, 1)
    sheet.set_column(0, 0, 34)
    sheet.set_column(1, 3, 14)
    sheet.set_column(4, 6, 24)
    sheet.write_row(0, 0, ["Column", "Numeric", "Other", "Missing", "Minimum", "Maximum", "Mean"], header)
    for row, column in enumerate(profile.columns, 1):
        sheet.write_string(row, 0, column.name)
        sheet.write_row(row, 1, [column.numeric, column.other, column.missing])
        # Preserve decimal strings exactly, including values beyond Excel precision.
        for index, value in enumerate((column.minimum, column.maximum, column.mean), 4):
            if value is not None:
                sheet.write_string(row, index, value)
    count = len(profile.columns)
    sheet.autofilter(0, 0, count, 6)
    sheet.merge_range(count + 2, 0, count + 2, 6,
                      f"{profile.rows} data rows. Minimum, maximum and mean use numeric cells only. Means are rounded to eight decimal places.")
    chart = book.add_chart({"type": "bar", "subtype": "stacked"})
    for index, color in enumerate(("#176B67", "#436998", "#E9A246"), 1):
        chart.add_series({
            "name": [sheet.name, 0, index],
            "categories": [sheet.name, 1, 0, count, 0],
            "values": [sheet.name, 1, index, count, index],
            "fill": {"color": color}, "border": {"none": True},
        })
    chart.set_title({"name": "Cell counts by column"})
    chart.set_x_axis({"min": 0, "max": profile.rows, "major_unit": max(1, math.ceil(profile.rows / 8))})
    chart.set_y_axis({"reverse": True})
    chart.set_legend({"position": "bottom"})
    chart.set_size({"width": 840, "height": max(310, 145 + 36 * count)})
    sheet.insert_chart(count + 4, 0, chart, {"description": "Numeric, other and missing cell counts from the table above."})
    start = count + 6 + math.ceil(max(310, 145 + 36 * count) / 20)
    sheet.merge_range(start, 0, start, 6, "PostgreSQL query for review", header)
    note = book.add_format({"text_wrap": True, "valign": "vcenter"})
    sheet.merge_range(start + 1, 0, start + 1, 6,
                      'The query assumes a local table named "dataset" with text columns matching the headers. '
                      'Position follows the original column order. Database rounding and whitespace rules may differ. '
                      'The export includes this query as plain text only.', note)
    sheet.set_row(start + 1, 44)
    sql = book.add_format({"font_name": "Consolas", "font_size": 10, "text_wrap": True, "valign": "top"})
    for offset, line in enumerate(profile_query(profile).split("\n"), 2):
        sheet.merge_range(start + offset, 0, start + offset, 6, line, sql)
        sheet.set_row(start + offset, 26 if len(line) > 95 else 16)


def render_sheet(sheets, *, profile=None):
    import xlsxwriter

    if not 1 <= len(sheets) <= 12:
        raise HTTPException(422, "Choose one to twelve sheets")
    stream = BytesIO()
    with xlsxwriter.Workbook(stream, {"in_memory": True, "strings_to_formulas": False,
                                     "strings_to_urls": False}) as book:
        header = book.add_format({"bold": True, "font_color": "white", "bg_color": "#174763"})
        body = book.add_format({"text_wrap": True, "valign": "top"})
        used = set()
        for index, sheet in enumerate(sheets, 1):
            name = checked(sheet.get("name", f"Sheet{index}"))
            if (not name.strip() or len(name) > 31 or name.casefold() in used or name.casefold() == "history"
                    or re.search(r"[\\/*?:\[\]\n]|^'|'$", name)):
                raise HTTPException(422, "Use distinct, valid worksheet names")
            used.add(name.casefold())
            rows = table_rows(sheet.get("rows", []))
            target = book.add_worksheet(name)
            target.freeze_panes(1, 0)
            widths = {}
            for i, row in enumerate(rows):
                for j, value in enumerate(row):
                    if value is None:
                        continue
                    style = header if i == 0 else body
                    if isinstance(value, str) or (type(value) is int and abs(value) >= 10**15):
                        status = target.write_string(i, j, str(value), style)
                    else:
                        status = target.write(i, j, value, style)
                    if status:
                        raise HTTPException(422, "Worksheet cell exceeds export limits")
                    widths[j] = min(64, max(widths.get(j, 14), len(str(value)) + 3))
            for column, width in widths.items():
                target.set_column(column, column, width)
        if profile is not None:
            add_profile_sheet(book, profile, header)
    return bounded(stream)


def render_slides(title, slides):
    from pptx import Presentation
    from pptx.dml.color import RGBColor
    from pptx.util import Inches, Pt

    if not 1 <= len(slides) <= 32:
        raise HTTPException(422, "Choose one to thirty-two slides")
    deck = Presentation()
    deck.slide_width, deck.slide_height = Inches(13.333), Inches(7.5)
    deck.core_properties.title = checked(title)
    for index, item in enumerate(slides, 1):
        heading = checked(item.get("title", title))
        body = checked(item.get("content", ""))
        if len(heading) > 100 or "\n" in heading or len(body) > 1100 or body.count("\n") > 14:
            raise HTTPException(422, "Split long content into shorter slides")
        page = deck.slides.add_slide(deck.slide_layouts[6])
        def label(text, top, height, size, bold, color):
            box = page.shapes.add_textbox(Inches(.76), Inches(top), Inches(11.8), Inches(height))
            frame = box.text_frame
            frame.word_wrap = True
            frame.text = text
            for p in frame.paragraphs:
                p.font.name = "Calibri"
                p.font.size = Pt(size)
                p.font.bold = bold
                p.font.color.rgb = RGBColor.from_string(color)
                p.space_after = Pt(1)
        label(f"THINKFRAME     /     {index:02d}     OF     {len(slides):02d}", .32, .42, 13, True, "176B67")
        label(heading, .94, 1.1, 26 if len(heading) <= 50 else 21, True, "142F46")
        label(body, 2.17, 4.98, 17 if len(body) < 550 else 15, False, "203D50")
    stream = BytesIO()
    deck.save(stream)
    return bounded(stream)


_pdf_slots = BoundedSemaphore(2)


def shaped_pdf(blocks):
    """Run the local font stack with a fixed input, time and memory budget."""
    import json
    from pathlib import Path
    import subprocess
    import sys

    raw = json.dumps(blocks, ensure_ascii=False).encode("utf-8")
    if len(raw) > 256 * 1024:
        raise HTTPException(413, "PDF input limit exceeded")
    if not _pdf_slots.acquire(blocking=False):
        raise HTTPException(503, "PDF renderer busy. Try again.")
    try:
        result = subprocess.run(
            [sys.executable, "-I", "-B", str(Path(__file__).with_name("unicode_pdf.py"))],
            input=raw, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5,
            env={"LANG": "C.UTF-8", "HOME": "/nonexistent"},
        )
    except (OSError, subprocess.TimeoutExpired):
        raise HTTPException(503, "PDF renderer unavailable. Choose DOCX.") from None
    finally:
        _pdf_slots.release()
    if result.returncode == 2:
        raise HTTPException(413, "PDF page or file limit exceeded")
    if result.returncode == 3:
        raise HTTPException(422, "Text cannot be displayed by the installed fonts. Choose DOCX.")
    data = result.stdout
    if (result.returncode or len(data) > MAX_BYTES or not data.startswith(b"%PDF-")
            or not data.rstrip().endswith(b"%%EOF")):
        raise HTTPException(503, "Unicode PDF renderer unavailable. Choose DOCX.")
    return data


def pdf_lines(value, font, size, width):
    """Wrap literal text at measured boundaries, including the built-in symbol fonts."""
    from reportlab.pdfbase.pdfmetrics import getFont, stringWidth

    primary = getFont(font)
    fonts = [primary, *primary.substitutionFonts]
    advances = {}
    for line in value.expandtabs(4).split("\n"):
        start = boundary = 0
        used = 0
        for index, char in enumerate(line):
            if char not in advances:
                # ReportLab silently substitutes a square for missing glyphs.
                # Only accept characters encodable by a font it will use.
                for face in fonts:
                    try:
                        char.encode(face.encName)
                    except UnicodeEncodeError:
                        continue
                    break
                else:
                    raise HTTPException(422, "This text needs Unicode fonts. Choose DOCX.")
                advances[char] = stringWidth(char, font, size)
            if used + advances[char] > width:
                end = boundary if boundary > start else index
                yield line[start:end]
                start = end
                used = sum(advances[c] for c in line[start:index])
            used += advances[char]
            if char == " ":
                boundary = index + 1
        yield line[start:]


def render_report(title, sections, kind):
    if not isinstance(sections, list) or len(sections) > 100:
        raise HTTPException(422, "Invalid report sections")
    blocks = [("title", checked(title))]
    for section in sections:
        if section.get("title"):
            blocks.append(("heading", checked(section["title"])))
        if section.get("content"):
            blocks.append(("body", checked(section["content"])))
        if "table" in section:
            rows = table_rows(section["table"])
            if not rows[0] or any(len(row) != len(rows[0]) for row in rows):
                raise HTTPException(422, "Use equal table widths")
            blocks.append(("table", rows))
    stream = BytesIO()
    if kind == "docx":
        from docx import Document
        doc = Document()
        # Keep ordinary styles, omit the bundled duplicate effects stylesheet.
        # This keeps short documents within the isolated preview upload budget.
        for key, link in list(doc.part.rels.items()):
            if link.reltype.endswith("/stylesWithEffects"):
                doc.part.drop_rel(key)
        doc.core_properties.title = title
        for role, value in blocks:
            if role == "table":
                table = doc.add_table(rows=0, cols=len(value[0]))
                table.style = "Table Grid"
                for row in value:
                    for cell, item in zip(table.add_row().cells, row):
                        cell.text = "" if item is None else str(item)
            elif role == "body":
                doc.add_paragraph(value)
            else:
                doc.add_heading(value, level=0 if role == "title" else 1)
        doc.save(stream)
        return bounded(stream)
    if kind == "pdf":
        from reportlab.lib.pagesizes import A4
        from reportlab.pdfgen.canvas import Canvas
        values = [
            (role, "\n".join("   |   ".join("" if v is None else str(v) for v in row) for row in value)
             if role == "table" else value)
            for role, value in blocks
        ]
        try:
            pdf = Canvas(stream, pagesize=A4, pageCompression=1)
            pdf.setTitle(title)
            width, height = A4
            y = height - 65
            for role, value in values:
                font = "Helvetica-Bold" if role in ("title", "heading") else "Helvetica"
                size = {"title": 21, "heading": 15}.get(role, 11)
                for line in pdf_lines(value, font, size, width - 108):
                    if y < 58:
                        if pdf.getPageNumber() >= 100:
                            raise HTTPException(413, "PDF page limit exceeded")
                        pdf.showPage()
                        y = height - 65
                    pdf.setFillColorRGB(.07, .19, .29)
                    pdf.setFont(font, size)
                    pdf.drawString(54, y, line)
                    y -= size * 1.42
                y -= 9
        except HTTPException as error:
            if error.status_code != 422:
                raise
            return shaped_pdf(values)
        pdf.save()
        return bounded(stream)
    raise HTTPException(422, "Unsupported report format")


def render_artifact(title, text, studio, kind):
    """Render a saved artifact without interpreting markup, links or formulas."""
    title, text = checked(title), checked(text)
    if not text.strip():
        raise HTTPException(422, "Save non-empty text first")
    if kind == "xlsx":
        try:
            rows = (list(csv.reader(StringIO(text), strict=True)) if studio == "data"
                    else [[title]] + [[line] for line in text.split("\n")])
        except csv.Error:
            raise HTTPException(422, "Invalid data studio CSV") from None
        profile = None
        if studio == "data":
            from local_tasks import profile_csv
            try:
                profile = profile_csv(text)
            except ValueError:
                # The literal workbook also supports ragged or larger tables.
                pass
        return render_sheet([{"name": "Artifact", "rows": rows}], profile=profile)
    if kind == "pptx":
        lines = [piece for line in text.split("\n") for piece in
                 (wrap(line, width=62, replace_whitespace=False, drop_whitespace=False) or [""])]
        return render_slides(title, [{"title": title, "content": "\n".join(lines[i:i+12])}
                                     for i in range(0, len(lines), 12)])
    return render_report(title, [{"content": text}], kind)
