"""Bounded UTF-8 ingestion and reproducible local embeddings for offline verification."""

from dataclasses import dataclass
from hashlib import blake2b, sha256
from math import sqrt
import csv
import io
import json
import re
from uuid import UUID


MAX_UPLOAD_BYTES = 256 * 1024
CHUNK_CHARACTERS = 1024
EMBEDDING_DIMENSIONS = 256
OFFLINE_EMBEDDING_VERSION = "offline-hashed-terms-v1"


@dataclass(frozen=True)
class DocumentChunk:
    document_id: UUID
    revision_sha256: str
    ordinal: int
    start_character: int
    end_character: int
    text: str


def extract_chunks(document_id: UUID, media_type: str, payload: bytes) -> list[DocumentChunk]:
    """Offsets index the original decoded text, including original line endings."""
    if media_type not in {"text/plain", "text/markdown"}:
        raise ValueError("unsupported_document_type")
    if len(payload) > MAX_UPLOAD_BYTES:
        raise ValueError("document_too_large")
    try:
        text = payload.decode("utf-8")
    except UnicodeDecodeError:
        raise ValueError("invalid_document_encoding") from None
    if not text.strip():
        raise ValueError("document_empty")
    if re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]", text):
        raise ValueError("document_contains_control_characters")

    revision = sha256(payload).hexdigest()
    chunks = []
    start = 0
    while start < len(text):
        end = min(start + CHUNK_CHARACTERS, len(text))
        if end < len(text):
            # Keep a paragraph or word intact when a nearby boundary exists.
            middle = start + CHUNK_CHARACTERS // 2
            boundary = text.rfind("\n", middle, end)
            if boundary == -1:
                boundary = text.rfind(" ", middle, end)
            if boundary >= middle:
                end = boundary + 1
        chunks.append(DocumentChunk(document_id, revision, len(chunks), start, end, text[start:end]))
        start = end
    return chunks


def offline_embedding(text: str) -> tuple[float, ...]:
    """Signed feature hashing for synthetic verification, with no network transport."""
    if len(text) > CHUNK_CHARACTERS:
        raise ValueError("embedding_input_too_large")
    scores = [0] * EMBEDDING_DIMENSIONS
    for word in re.findall(r"\w+", text.casefold()):
        digest = blake2b(word.encode("utf-8"), digest_size=2).digest()
        scores[digest[0]] += 1 if digest[1] & 1 else -1
    norm = sqrt(sum(score * score for score in scores))
    if not norm:
        return (0.0,) * EMBEDDING_DIMENSIONS
    return tuple(score / norm for score in scores)


def structured_text(media_type: str, content: str) -> tuple[str, bytes]:
    """Render bounded structured input for the existing text revision ledger."""
    if media_type not in ("text/csv", "application/json"):
        return media_type, content.encode()
    content = content.removeprefix("\ufeff")
    if re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]", content):
        raise ValueError("Invalid input")
    # A long CSV header is repeated for every row and deeply nested JSON
    # can expand during indentation. Stop as soon as the revision is full.
    raw = bytearray()

    def append(fragment: str) -> None:
        encoded = fragment.encode("utf-8")
        if len(raw) + len(encoded) > 32768:
            raise ValueError("Normalized document too large")
        raw.extend(encoded)

    if media_type == "text/csv":
        reader = csv.reader(io.StringIO(content, newline=""), strict=True)
        header = next(reader, [])
        if (not 1 <= len(header) <= 64 or len(set(header)) != len(header)
                or any(not name.strip() for name in header)):
            raise ValueError("Invalid columns")
        for number, row in enumerate(reader, 1):
            if number > 500 or len(row) != len(header):
                raise ValueError("Invalid row")
            if number > 1:
                append("\n")
            append(json.dumps(dict(zip(header, row)), ensure_ascii=False))
    else:
        from execution_json import decode_execution_json

        value = decode_execution_json(content)
        if not isinstance(value, (list, dict)):
            raise ValueError("Expected an array or object")
        for fragment in json.JSONEncoder(ensure_ascii=False, allow_nan=False, indent=1).iterencode(value):
            append(fragment)
    return "text/plain", bytes(raw)


def _office_tree(xml):
    """Only inline data. Never process DTDs, external entities or includes."""
    from xml.parsers import expat
    from xml.etree.ElementTree import TreeBuilder

    tree = TreeBuilder()
    depth = nodes = 0
    def reject(*_):
        raise ValueError("Unsupported XML declaration")

    def start(name, attrs):
        nonlocal depth, nodes
        depth += 1
        nodes += 1
        if depth > 48 or nodes > 12000 or len(attrs)>64:
            raise ValueError("XML structure exceeds preview limit")
        tree.start(name, attrs)

    def end(name):
        nonlocal depth
        tree.end(name)
        depth -= 1

    parser = expat.ParserCreate(namespace_separator="}")
    parser.StartDoctypeDeclHandler = parser.ExternalEntityRefHandler = parser.EntityDeclHandler = reject
    parser.StartElementHandler, parser.EndElementHandler = start, end
    parser.CharacterDataHandler = tree.data
    try:
        parser.Parse(xml, True)
        return tree.close()
    except expat.ExpatError:
        raise ValueError("Invalid office XML") from None


def _open_document_preview(kind, read):
    """Read displayed ODS cells or ODP text boxes without expanding empty grids."""
    suffix = "spreadsheet" if kind == "ods" else "presentation"
    if read("mimetype") != ("application/vnd.oasis.opendocument." + suffix).encode():
        raise ValueError("OpenDocument type mismatch")
    root = _office_tree(read("content.xml"))
    ns = "urn:oasis:names:tc:opendocument:xmlns:"
    office, table, draw, text, presentation, style = (
        ns + name + ":1.0}" for name in ("office", "table", "drawing", "text", "presentation", "style")
    )
    bodies = [item for item in root if item.tag == office + "body"]
    if (root.tag != office + "document-content" or len(bodies) != 1 or len(bodies[0]) != 1
            or bodies[0][0].tag != office + suffix or any(len(item) for item in root.iter(office + "scripts"))):
        raise ValueError("Unsupported OpenDocument body")
    body = bodies[0][0]
    lines = []
    size = entries = 0

    def emit(value):
        nonlocal size
        size += len(value.encode()) + bool(lines)
        if size > 32768:
            raise ValueError("Document text exceeds limit")
        lines.append(value)

    def repeat(node, attribute, limit):
        value = node.get(attribute, "1")
        if not re.fullmatch("[1-9][0-9]{0,6}", value) or int(value) > limit:
            raise ValueError("Invalid OpenDocument range")
        return int(value)

    def paragraph(node):
        # Traverse only text runs. Do not leak annotations, fields or link targets.
        runs = []
        def visit(item):
            if item.text:
                runs.append(item.text)
            for child in item:
                if child.tag in (text+"span", text+"a"):
                    visit(child)
                elif child.tag == text+"s":
                    runs.append(" " * repeat(child, text+"c", 1024))
                elif child.tag in (text+"tab", text+"line-break"):
                    runs.append("\t" if child.tag == text+"tab" else "\n")
                if child.tail:
                    runs.append(child.tail)
        visit(node)
        return "".join(runs)

    def paragraphs(node):
        for item in node:
            if item.tag in (text+"p", text+"h"):
                yield paragraph(item)
            elif item.tag in (text+"list", text+"list-item", text+"list-header"):
                yield from paragraphs(item)

    def slide_text(node):
        for shape in node:
            if (shape.get(presentation+"visibility", "visible") != "visible"
                    or shape.get(draw+"display", "always") not in ("always", "screen")):
                continue
            if shape.tag in (draw+"g", draw+"frame"):
                yield from slide_text(shape)
            elif shape.tag in (draw+"text-box", draw+"custom-shape", draw+"rect", draw+"ellipse"):
                yield from paragraphs(shape)

    def column_name(n):
        label = ""
        while n:
            n, digit = divmod(n - 1, 26)
            label = chr(65 + digit) + label
        return label

    hidden = {element.get(style+"name") for element in root.iter(style+"style")
              if any(p.get(table+"display", "true") != "true" for p in element)}
    marker = table+"table" if kind == "ods" else draw+"page"
    for index, part in enumerate((item for item in body if item.tag == marker), 1):
        if index > (12 if kind == "ods" else 32):
            raise ValueError("Too many office parts")
        if kind == "odp":
            if part.get(presentation+"visibility", "visible") != "visible":
                continue
            emit(f"Slide {index}")
            for line in slide_text(part):
                if line.strip():
                    emit(line)
                    entries += 1
            continue
        if part.get(table+"display", "true") != "true" or part.get(table+"style-name") in hidden:
            continue
        if any(col.get(table+"visibility", "visible") != "visible" for col in part.iter(table+"table-column")):
            raise ValueError("Hidden columns are unsupported")
        if any(node.tag in (table+"table-row-group", table+"table-column-group", table+"table")
               for node in part.iter() if node is not part):
            raise ValueError("Grouped or nested tables are unsupported")
        emit("Sheet " + json.dumps(part.attrib[table+"name"], ensure_ascii=False))
        row_index = 0
        for row in part.iter(table+"table-row"):
            rows = repeat(row, table+"number-rows-repeated", 1048576)
            first = row_index + 1
            row_index += rows
            if row_index > 1048576:
                raise ValueError("Invalid row index")
            if row.get(table+"visibility", "visible") != "visible":
                continue
            column = 0
            for cell in row:
                if cell.tag not in (table+"table-cell", table+"covered-table-cell"):
                    continue
                width = repeat(cell, table+"number-columns-repeated", 16384)
                start = column + 1
                column += width
                if column > 16384:
                    raise ValueError("Invalid column index")
                if cell.tag == table+"covered-table-cell" or table+"formula" in cell.attrib:
                    continue
                value = "\n".join(paragraphs(cell))
                if not value.strip():
                    continue
                address = column_name(start) + str(first)
                if rows > 1 or width > 1:
                    address += ":" + column_name(column) + str(row_index)
                emit(address + " " + json.dumps(value, ensure_ascii=False))
                entries += 1
    if not entries:
        raise ValueError("No readable cells or slide text")
    return "\n".join(lines)


def _tabular_or_slides(kind, names, read, pictures=None):
    x = "http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
    p = "http://schemas.openxmlformats.org/presentationml/2006/main}"
    a = "http://schemas.openxmlformats.org/drawingml/2006/main}"
    r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    rel = "http://schemas.openxmlformats.org/package/2006/relationships}Relationship"
    as_csv = kind == "xlsx_csv"
    sheets = kind == "xlsx" or as_csv
    base, index, root, marker, role = (
        ("xl/", "workbook.xml", x+"workbook", x+"sheet", "worksheet") if sheets else
        ("ppt/", "presentation.xml", p+"presentation", p+"sldId", "slide")
    )
    manifest = _office_tree(read(base+index))
    if manifest.tag != root:
        raise ValueError("Unexpected office package")
    ids = {}
    for ref in _office_tree(read(base+"_rels/"+index+".rels")).iter(rel):
        if ref.get("Type") != r+"/"+role:
            continue
        target, key = ref.get("Target",""), ref.get("Id")
        if target.startswith("/"+base):
            target = target[len(base)+1:]
        pattern = r"worksheets/sheet[1-9][0-9]{0,3}\.xml" if sheets else r"slides/slide[1-9][0-9]{0,3}\.xml"
        if (not key or key in ids or ref.get("TargetMode","Internal")!="Internal"
                or not re.fullmatch(pattern,target)):
            raise ValueError("Invalid internal office part")
        ids[key] = base+target

    text, length, count = [], 0, 0
    def append(value):
        nonlocal length
        length += len(value.encode()) + 1
        if length > 32768:
            raise ValueError("Preview exceeds text limit")
        text.append(value)

    def rich(node):
        return "".join(item.text or "" for part in node for item in
            ([part] if part.tag==x+"t" else part.iter(x+"t") if part.tag==x+"r" else ()))

    strings = []
    if sheets and "xl/sharedStrings.xml" in names:
        table = _office_tree(read("xl/sharedStrings.xml"))
        if table.tag != x+"sst":
            raise ValueError("Unexpected shared string table")
        strings = [rich(item) for item in table if item.tag==x+"si"]
    seen = set()
    for number, entry in enumerate(manifest.iter(marker),1):
        if number > (12 if sheets else 32):
            raise ValueError("Too many office parts")
        if sheets and entry.get("state","visible")!="visible":
            continue
        part = ids[entry.attrib[r+"}id"]]
        if part in seen:
            raise ValueError("Repeated office part")
        seen.add(part)
        doc = _office_tree(read(part))
        if not sheets:
            if doc.tag != p+"sld":
                raise ValueError("Expected slide")
            if doc.get("show","1") not in ("1","true"):
                continue
            if any(e.get("hidden","0") not in ("0","false") for e in doc.iter(p+"cNvPr")):
                raise ValueError("Hidden slide content is unsupported")
            if pictures is not None:
                _embedded_images(doc,part,names,read,pictures,f"Slide {number}")
            append(f"Slide {number}")
            for paragraph in doc.iter(a+"p"):
                line = "".join(t.text or "" for t in paragraph.iter(a+"t")).strip()
                if line:
                    append(line)
                    count += 1
            continue
        if doc.tag != x+"worksheet":
            raise ValueError("Expected worksheet")
        if any(col.get("hidden","0") not in ("0","false") for col in doc.iter(x+"col")):
            raise ValueError("Hidden columns are unsupported")
        if as_csv:
            if any(True for _ in doc.iter(x+"mergeCell")) or any(True for _ in doc.iter(x+"f")):
                raise ValueError("Import a flat, formula-free table")
            cells = {}
        else:
            append("Sheet "+json.dumps(entry.attrib["name"], ensure_ascii=False))
        for row in doc.iter(x+"row"):
            if row.get("hidden","0") not in ("0","false"):
                if as_csv:
                    raise ValueError("Hidden rows are unsupported")
                continue
            for cell in row:
                if cell.tag != x+"c" or any(child.tag==x+"f" for child in cell):
                    continue
                address = cell.get("r","")
                if not re.fullmatch(r"[A-Z]{1,3}[1-9][0-9]{0,6}",address):
                    raise ValueError("Cell address required")
                fmt = cell.get("t","n")
                raw = next((v.text for v in cell if v.tag==x+"v"), None)
                if fmt=="inlineStr":
                    raw = next((rich(v) for v in cell if v.tag==x+"is"), None)
                elif fmt=="s":
                    if not raw or not re.fullmatch(r"[0-9]{1,5}",raw) or int(raw)>=len(strings):
                        raise ValueError("Missing shared string")
                    raw = strings[int(raw)]
                elif fmt=="b":
                    raw = {"0":"false","1":"true"}[raw]
                elif fmt not in ("n","d","str"):
                    if as_csv:
                        raise ValueError("Unsupported table value")
                    continue
                if as_csv:
                    if raw is None:
                        continue
                    if (not re.fullmatch(r"[A-L][1-9][0-9]{0,2}", address)
                            or int(address[1:]) > 251 or row.get("r") != address[1:]
                            or len(raw.encode()) > 256):
                        raise ValueError("Invalid table cell")
                    key = (int(address[1:]), ord(address[0]) - ord("A"))
                    if key in cells:
                        raise ValueError("Repeated table cell")
                    cells[key] = raw
                    continue
                if raw and raw.strip():
                    append(address+" "+json.dumps(raw,ensure_ascii=False))
                    count += 1
        if as_csv:
            # Only the first visible worksheet is imported. Keep sparse cells
            # in their original columns and quote every value as literal text.
            if not cells:
                raise ValueError("Empty worksheet")
            width = 1 + max(column for _, column in cells)
            height = max(row for row, _ in cells)
            output = io.StringIO(newline="")
            writer = csv.writer(output, quoting=csv.QUOTE_ALL, lineterminator="\n")
            for number in range(1, height + 1):
                writer.writerow([cells.get((number, column), "") for column in range(width)])
            return output.getvalue().removesuffix("\n")
    if not count and not pictures:
        raise ValueError("No readable cells or slide text")
    return "\n".join(text)


def _embedded_images(root,part,names,read,pictures,label):
    """Only referenced PNGs in supported inline drawings. No OLE or external targets."""
    drawing="http://schemas.openxmlformats.org/drawingml/2006/main}"
    rel="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing}"
    draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0}"
    def include(target):
        if target not in names or any(row[0]==target for row in pictures):
            return
        if len(pictures)>=3:
            raise ValueError("Too many embedded images")
        data=read(target)
        if not data.startswith(b"\x89PNG\r\n\x1a\n") or len(data)>32768:
            raise ValueError("Unsupported embedded image")
        pictures.append((target,label,data))

    if part=="content.xml":
        for image in root.iter(draw+"image"):
            target=image.get("http://www.w3.org/1999/xlink}href","")
            if re.fullmatch(r"Pictures/[a-zA-Z0-9_-]{1,96}\.png",target,re.I):
                include(target)
        return
    folder,filename=part.rsplit("/",1)
    links=folder+"/_rels/"+filename+".rels"
    if links not in names:
        return
    targets={}
    for ref in _office_tree(read(links)).iter("http://schemas.openxmlformats.org/package/2006/relationships}Relationship"):
        if ref.get("Type")!=rel+"/image" or ref.get("TargetMode","Internal")!="Internal":
            continue
        key,target=ref.get("Id"),ref.get("Target","")
        if not key or key in targets:
            raise ValueError("Ambiguous image")
        prefix="../" if folder=="ppt/slides" else ""
        if not target.startswith(prefix) or not re.fullmatch(r"media/[a-zA-Z0-9_-]{1,96}\.png",target[len(prefix):],re.I):
            continue
        targets[key]=folder.split("/")[0]+"/"+target[len(prefix):]
    container=wp+"inline" if folder=="word" else "http://schemas.openxmlformats.org/presentationml/2006/main}pic"
    for group in root.iter(container):
        if any(t.get("hidden","0") not in ("0","false") or
               (t.tag==drawing+"srcRect" and t.attrib) for t in group.iter()):
            continue
        for part_image in group.iter(drawing+"blip"):
            key=part_image.get(rel+"}embed")
            if key in targets:
                include(targets[key])


def office_text(kind: str, encoded: str, *, pictures=None) -> str:
    """Read only bounded XML parts by exact archive name. No extraction to disk."""
    from base64 import b64decode
    from xml.parsers import expat
    import zipfile
    import zlib

    package = b64decode(encoded, validate=True)
    if not package.startswith(b"PK\x03\x04") or len(package) > 32768:
        raise ValueError("Invalid office package")
    try:
        with zipfile.ZipFile(io.BytesIO(package)) as archive:
            entries = archive.infolist()
            if (len(entries) > 128 or len({item.filename for item in entries}) != len(entries)
                    or any(item.flag_bits & 1 or item.filename.lower().endswith("vbaproject.bin")
                           for item in entries)):
                raise ValueError("Unsupported package")
            remaining = MAX_UPLOAD_BYTES
            def read(part):
                nonlocal remaining
                entry = archive.getinfo(part)
                if (entry.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                        or not 1 <= entry.file_size <= remaining):
                    raise ValueError("Unsupported document stream")
                with archive.open(entry) as stream:
                    data = stream.read(remaining + 1)
                if len(data) != entry.file_size:
                    raise ValueError("Invalid document stream")
                remaining -= len(data)
                return data
            if kind in ("ods", "odp"):
                return _open_document_preview(kind, read)
            if kind in ("xlsx","xlsx_csv","pptx"):
                return _tabular_or_slides(kind, set(archive.namelist()), read,pictures)
            part={"docx":"word/document.xml","odt":"content.xml"}[kind]
            xml=read(part)
            tree = _office_tree(xml) if pictures is not None or kind == "odt" else None
            if kind == "odt":
                office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0}"
                # A renamed workbook or slide deck must not take the prose path,
                # which does not know how to omit hidden cells or speaker notes.
                if (("mimetype" in archive.namelist()
                     and read("mimetype") != b"application/vnd.oasis.opendocument.text")
                        or any(item.tag in (office+"spreadsheet", office+"presentation") for item in tree.iter())):
                    raise ValueError("OpenDocument type mismatch")
            if pictures is not None:
                _embedded_images(tree,part,set(archive.namelist()),read,pictures,"Document")
    except (KeyError, RuntimeError, zipfile.BadZipFile, EOFError, zlib.error, OSError):
        raise ValueError("Invalid office package") from None

    word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0}"
    blocks = {word+"p"} if kind == "docx" else {text+"p", text+"h"}
    parts = []
    stack = []
    length = 0

    def reject(*_):
        raise ValueError("Unsafe document declaration")

    def append(value):
        nonlocal length
        length += len(value.encode())
        if length > 32768:
            raise ValueError("Document text exceeds limit")
        parts.append(value)

    def start(name, _attrs):
        if len(stack) >= 64:
            raise ValueError("Document too deep")
        stack.append(name)
        if name in {word+"tab", text+"tab"}:
            append("\t")
        elif name in {word+"br", text+"line-break"}:
            append("\n")
        elif name == text+"s":
            append(" ")

    def characters(value):
        if stack and (stack[-1] == word+"t" if kind == "docx" else any(n in blocks for n in stack)):
            append(value)

    def end(name):
        stack.pop()
        if name in blocks:
            append("\n")

    parser = expat.ParserCreate(namespace_separator="}")
    parser.StartDoctypeDeclHandler = reject
    parser.ExternalEntityRefHandler = reject
    parser.EntityDeclHandler = reject
    parser.StartElementHandler = start
    parser.EndElementHandler = end
    parser.CharacterDataHandler = characters
    try:
        parser.Parse(xml, True)
    except expat.ExpatError:
        raise ValueError("Malformed document") from None
    rendered = "".join(parts).strip()
    if not rendered and not pictures:
        raise ValueError("No readable document text")
    return rendered


async def pdf_text(encoded: str, *, recognize: bool = False, scan_pdf: bool = False) -> str:
    """Pass one bounded document to the networkless converter."""
    import asyncio
    from base64 import b64decode

    data = b64decode(encoded, validate=True)
    magic = b"\x89PNG\r\n\x1a\n" if recognize else b"%PDF-"
    if len(data) > 32768 or not data.startswith(magic):
        raise ValueError("Invalid document signature")
    async with asyncio.timeout(6):
        reader, writer = await asyncio.open_unix_connection("/run/thinkframe/pdf/preview.sock", limit=32772)
        try:
            # Older converters refuse a flagged frame as an oversized request.
            frame = len(data) | (1 << 31 if scan_pdf and not recognize else 0)
            writer.write(frame.to_bytes(4, "big") + data)
            await writer.drain()
            size = int.from_bytes(await reader.readexactly(4), "big")
            if not 1 <= size <= 32768:
                raise ValueError("Invalid result")
            text = (await reader.readexactly(size)).decode()
            if not text.strip() or "\0" in text:
                raise ValueError("No text layer")
            return text
        except asyncio.IncompleteReadError:
            raise ValueError("PDF preview refused") from None
        finally:
            writer.close()


async def isolated_office_preview(kind,encoded,images=False):
    """Disposable parser process. Only caller-reviewed text returns to the application."""
    import asyncio
    import sys

    if kind not in ("docx","odt","xlsx","xlsx_csv","pptx","ods","odp"):
        raise ValueError("Invalid office type")
    async with asyncio.timeout(8):
        process=await asyncio.create_subprocess_exec(sys.executable,"-I","-S","-B",__file__,kind,
            "pictures" if images else "text",env={"LC_ALL":"C.UTF-8"},close_fds=True,
            stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.DEVNULL)
        try:
            raw,_=await process.communicate(encoded.encode("ascii"))
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()
        if process.returncode!=0 or len(raw)>384*1024:
            raise ValueError("Unsupported office file")
        text,pictures=json.loads(raw)
        if not isinstance(text,str) or not isinstance(pictures,list) or len(pictures)>3 or (pictures and not images):
            raise ValueError("Invalid office result")
        for index,(label,image) in enumerate(pictures,1):
            excerpt=await pdf_text(image,recognize=True)
            text+=f"\n[{label} · embedded PNG {index} · OCR]\n"+excerpt
        if not text.strip() or "\x00" in text or len(text.encode())>32768:
            raise ValueError("Preview exceeds text limit")
        return text.strip()


def _private_parser():
    import base64
    import resource
    import sys
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    resource.setrlimit(resource.RLIMIT_CPU,(2,2))
    resource.setrlimit(resource.RLIMIT_AS,(128*1024**2,128*1024**2))
    resource.setrlimit(resource.RLIMIT_FSIZE,(0,0))
    resource.setrlimit(resource.RLIMIT_NOFILE,(16,16))
    # No application imports, network clients, file paths or inherited tokens.
    encoded=sys.stdin.buffer.read(43693)
    if len(encoded)>43692:
        raise ValueError()
    pictures=[] if sys.argv[2]=="pictures" else None
    text=office_text(sys.argv[1],encoded.decode("ascii"),pictures=pictures)
    data=[(label,base64.b64encode(raw).decode("ascii")) for _,label,raw in pictures or []]
    sys.stdout.buffer.write(json.dumps([text,data],ensure_ascii=False).encode())


if __name__=="__main__":
    _private_parser()
