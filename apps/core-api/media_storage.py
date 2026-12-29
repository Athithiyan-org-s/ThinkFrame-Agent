"""Bounded transfers of caller-owned files in the private media bucket."""
from fastapi import HTTPException

TYPES = {"image/png":"png","image/jpeg":"jpg","image/webp":"webp",
         "video/mp4":"mp4","video/webm":"webm","video/quicktime":"mov","video/x-matroska":"mkv","image/bmp":"bmp",
         "audio/wav":"wav","audio/mpeg":"mp3","audio/aiff":"aiff","audio/flac":"flac","audio/ogg":"ogg","audio/mp4":"m4a",
         "text/vtt":"vtt","application/x-subrip":"srt"}
MAX_FILE = 32 * 1024 * 1024
BUCKET = "thinkframe-media"


async def read_file(request):
    data = bytearray()
    async for chunk in request.stream():
        if len(data) + len(chunk) > MAX_FILE:
            raise HTTPException(413, "File exceeds 32 MiB")
        data.extend(chunk)
    if not data:
        raise HTTPException(400, "Empty file")
    return bytes(data)


async def put_file(storage, session, path, mime, data):
    result = await storage.call(session, "POST", "/storage/v1/object/" + BUCKET + "/" + path,
                                content=data, extra_headers={"Content-Type": mime, "x-upsert": "false",
                                                             "Cache-Control": "max-age=0"})
    if not isinstance(result, dict) or result.get("Key") != BUCKET + "/" + path:
        raise HTTPException(502, "Upload could not be confirmed")


async def get_file(storage, session, path):
    return await storage.call(session, "GET", "/storage/v1/object/authenticated/" + BUCKET + "/" + path,
                              binary=True, limit=MAX_FILE, extra_headers={"Accept-Encoding": "identity"})


async def remove_file(storage, session, path):
    rows = await storage.call(session, "DELETE", "/storage/v1/object/" + BUCKET, body={"prefixes": [path]})
    if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict) or rows[0].get("name") != path:
        raise HTTPException(502, "Deletion could not be confirmed")
