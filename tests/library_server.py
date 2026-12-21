#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A stand-in Storyteller server for trying the library view in KOReader's
emulator, with made-up books, covers and small EPUBs. Needs Python 3 and
Pillow (for the covers).

    python3 tests/library_server.py 8765

Then point the plugin at http://127.0.0.1:8765 with any token; see
tests/README.md.
"""
import hashlib
import io
import json
import sys
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from PIL import Image, ImageDraw, ImageFont

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8765


def font(size):
    for path in ("/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf",
                 "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    return ImageFont.load_default()


def make_cover(title, author, shade):
    img = Image.new("RGB", (400, 600), (shade, shade, shade))
    draw = ImageDraw.Draw(img)
    ink = (255, 255, 255) if shade < 128 else (0, 0, 0)
    draw.rectangle([18, 18, 382, 582], outline=ink, width=4)
    words, lines, line = title.split(), [], ""
    for word in words:
        test = (line + " " + word).strip()
        if draw.textlength(test, font=font(46)) > 330 and line:
            lines.append(line)
            line = word
        else:
            line = test
    lines.append(line)
    y = 120
    for text in lines:
        w = draw.textlength(text, font=font(46))
        draw.text(((400 - w) / 2, y), text, fill=ink, font=font(46))
        y += 58
    w = draw.textlength(author, font=font(26))
    draw.text(((400 - w) / 2, 500), author, fill=ink, font=font(26))
    out = io.BytesIO()
    img.save(out, "JPEG", quality=85)
    return out.getvalue()


def make_epub(title, author):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as z:
        z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>""")
        z.writestr("OEBPS/content.opf", f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:{hashlib.md5(title.encode()).hexdigest()}</dc:identifier>
<dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
</metadata>
<manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>
<spine><itemref idref="c1"/></spine></package>""")
        z.writestr("OEBPS/nav.xhtml", """<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Nav</title></head>
<body><nav epub:type="toc"><ol><li><a href="c1.xhtml">Chapter 1</a></li></ol></nav></body></html>""")
        body = "".join(f"<p>{title}, page text {i}. " + "Lorem ipsum dolor sit amet. " * 12 + "</p>"
                       for i in range(40))
        z.writestr("OEBPS/c1.xhtml", f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head>
<body><h1>{title}</h1>{body}</body></html>""")
    return out.getvalue()


# title, author (name, fileAs), series (name, position), tag, status, progress, days since read,
# added (YYYY-MM-DD), readaloud, cover shade (None = no cover)
RAW = [
    ("Dune", ("Frank Herbert", "Herbert, Frank"), ("Dune", 1), "Science fiction", "Read", 1.0, 40, "2026-03-02", True, 40),
    ("Dune Messiah", ("Frank Herbert", "Herbert, Frank"), ("Dune", 2), "Science fiction", "Reading", 0.42, 0, "2026-03-05", True, 70),
    ("Children of Dune", ("Frank Herbert", "Herbert, Frank"), ("Dune", 3), "Science fiction", "To read", None, None, "2026-03-05", False, 100),
    ("A Pattern Language", ("Christopher Alexander", "Alexander, Christopher"), None, "Architecture", "Reading", 0.18, 2, "2026-12-14", False, 220),
    ("Gödel, Escher, Bach", ("Douglas Hofstadter", "Hofstadter, Douglas"), None, "Science", "Reading", 0.07, 5, "2026-12-01", True, 30),
    ("Le Plongeur", ("Stéphane Larue", "Larue, Stéphane"), None, "Roman québécois", "Read", 1.0, 120, "2025-08-10", True, 200),
    ("Royal", ("Jean-Philippe Baril Guérard", "Baril Guérard, Jean-Philippe"), None, "Roman québécois", "Read", 1.0, 150, "2025-07-01", True, 60),
    ("Haute démolition", ("Jean-Philippe Baril Guérard", "Baril Guérard, Jean-Philippe"), None, "Roman québécois", "To read", None, None, "2026-05-26", True, 160),
    ("Sandworm", ("Andy Greenberg", "Greenberg, Andy"), None, "Cybersecurity", "Reading", 0.63, 1, "2026-05-27", False, 20),
    ("Countdown to Zero Day", ("Kim Zetter", "Zetter, Kim"), None, "Cybersecurity", "To read", None, None, "2026-05-27", False, None),
    ("Tracers in the Dark", ("Andy Greenberg", "Greenberg, Andy"), None, "Cybersecurity", "To read", None, None, "2026-05-28", False, 120),
    ("A Wizard of Earthsea", ("Ursula K. Le Guin", "Le Guin, Ursula K."), ("Earthsea", 1), "Fantasy", "Read", 1.0, 300, "2025-01-15", True, 90),
    ("The Tombs of Atuan", ("Ursula K. Le Guin", "Le Guin, Ursula K."), ("Earthsea", 2), "Fantasy", "To read", None, None, "2025-01-15", True, 130),
    ("The Hobbit", ("J. R. R. Tolkien", "Tolkien, J. R. R."), None, "Fantasy", "Read", 1.0, 400, "2024-11-02", True, 50),
    ("Project Hail Mary", ("Andy Weir", "Weir, Andy"), None, "Science fiction", "Reading", 0.88, 3, "2026-10-20", True, 15),
    ("The Martian", ("Andy Weir", "Weir, Andy"), None, "Science fiction", "To read", None, None, "2026-10-20", False, None),
    ("Born to Run", ("Christopher McDougall", "McDougall, Christopher"), None, "Running", "Read", 1.0, 200, "2025-04-04", True, 180),
    ("Endure", ("Alex Hutchinson", "Hutchinson, Alex"), None, "Running", "Reading", 0.3, 12, "2026-09-01", False, 110),
    ("Moby-Dick", ("Herman Melville", "Melville, Herman"), None, "Classics", "To read", None, None, "2024-06-01", True, 140),
    ("Pride and Prejudice", ("Jane Austen", "Austen, Jane"), None, "Classics", "To read", None, None, "2024-06-01", True, 190),
    ("Frankenstein", ("Mary Shelley", "Shelley, Mary"), None, "Classics", "Read", 1.0, 500, "2024-06-01", False, 10),
    ("Les Misérables", ("Victor Hugo", "Hugo, Victor"), None, "Classics", "Reading", 0.12, 30, "2024-06-01", True, 75),
]

NOW_MS = 1797843600000  # 2026-12-21T05:00:00Z
BOOKS, COVERS, IMAGES, EPUBS = [], {}, {}, {}
SERIES = {}
for i, (title, (author, file_as), series, tag, status, progress, days, added, readaloud, shade) in enumerate(RAW):
    uuid = f"00000000-0000-4000-8000-{i:012d}"
    epub = make_epub(title, author)
    EPUBS[uuid] = epub
    updated = "2026-01-01T00:00:00.000Z"
    cover = None
    if shade is not None:
        jpeg = make_cover(title, author, shade)
        sha = hashlib.sha256(jpeg).hexdigest()
        IMAGES[sha] = jpeg
        COVERS[uuid] = sha
        cover = {"sha256": sha}
    book = {
        "uuid": uuid, "id": i + 1, "title": title,
        "authors": [{"uuid": f"a-{file_as}", "name": author, "fileAs": file_as, "role": "aut"}],
        "narrators": [{"name": "Narrator " + author.split()[-1]}] if readaloud else [],
        "series": [], "collections": [], "tags": [{"name": tag}],
        "createdAt": added + "T12:00:00.000Z", "updatedAt": updated,
        "status": {"name": status},
        "ebook": {"uuid": f"e-{uuid}", "filepath": f"/library/{i}.epub", "missing": False,
                  "updatedAt": updated, "cover": cover},
        "readaloud": ({"uuid": f"r-{uuid}", "filepath": f"/library/{i}-ra.epub", "missing": False,
                       "status": "ALIGNED", "updatedAt": updated} if readaloud else None),
    }
    if series:
        sid = f"s-{series[0]}"
        SERIES[sid] = {"uuid": sid, "name": series[0]}
        book["series"] = [{"uuid": sid, "name": series[0], "position": series[1], "featured": True}]
    if progress is not None:
        book["position"] = {"timestamp": NOW_MS - days * 86400000,
                            "locator": {"href": "OEBPS/c1.xhtml", "type": "application/xhtml+xml",
                                        "locations": {"totalProgression": progress, "progression": progress}}}
    if tag in ("Roman québécois",):
        book["collections"] = [{"uuid": "c-qc", "name": "Québec"}]
    if tag == "Cybersecurity":
        book["collections"] = [{"uuid": "c-cyber", "name": "Hacking"}]
    BOOKS.append({k: v for k, v in book.items() if v is not None})

COLLECTIONS = [{"uuid": "c-qc", "name": "Québec"}, {"uuid": "c-cyber", "name": "Hacking"}]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("fake-storyteller %s\n" % (fmt % args))

    def send(self, code, body=b"", ctype="application/json", headers=None):
        if isinstance(body, (dict, list)):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        parts = url.path.strip("/").split("/")
        query = parse_qs(url.query)
        if not self.headers.get("Authorization", "").startswith("Bearer "):
            return self.send(401, {"message": "unauthorized"})
        if url.path == "/api/v2/books":
            return self.send(200, BOOKS)
        if url.path == "/api/v2/collections":
            return self.send(200, COLLECTIONS)
        if url.path == "/api/v2/series":
            return self.send(200, list(SERIES.values()))
        if url.path == "/api/v2/server/capabilities":
            return self.send(404, {"message": "not found"})
        if url.path == "/api/v2/user":
            return self.send(200, {"id": "user-1", "username": "andre"})
        if parts[:3] == ["api", "v2", "images"] and len(parts) == 4:
            data = IMAGES.get(parts[3])
            if not data:
                return self.send(404)
            return self.send(200, data, "image/jpeg")
        if parts[:3] == ["api", "v2", "books"] and len(parts) >= 4:
            uuid = parts[3]
            book = next((b for b in BOOKS if b["uuid"] == uuid), None)
            if not book:
                return self.send(404, {"message": "not found"})
            if len(parts) == 4:
                return self.send(200, book)
            if parts[4] == "cover":
                sha = COVERS.get(uuid)
                if not sha:
                    return self.send(404)
                return self.send(307, headers={"Location": f"/api/v2/images/{sha}?s=600&format=jpeg"})
            if parts[4] == "positions":
                return self.send(200, book["position"]) if "position" in book else self.send(404, {})
            if parts[4] == "files":
                data = EPUBS[uuid]
                digest = hashlib.sha256(data).hexdigest()
                if self.headers.get("Range") == "bytes=0-0":
                    return self.send(206, data[:1], "application/epub+zip",
                                     {"X-Storyteller-Hash": digest, "Content-Range": f"bytes 0-0/{len(data)}"})
                return self.send(200, data, "application/epub+zip", {"X-Storyteller-Hash": digest})
        return self.send(404, {"message": "not found"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(length)
        return self.send(200, {})

    do_PUT = do_POST


if __name__ == "__main__":
    print(f"fake Storyteller on http://127.0.0.1:{PORT} with {len(BOOKS)} books", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
