"""fieldkit add: turn documents into plain Markdown under <workspace>/docs.

The model works on files with search and read tools, so every document becomes a text file
it can grep. PDFs keep their page numbers ("## Page N") so answers can cite them. Pages
without a text layer (scans) and image files are transcribed by the model's vision, through
the same local model server the chat uses.

Run by the fieldkit launcher with the bundled Python; not meant to be started by hand.
"""

import argparse
import base64
import codecs
import datetime
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request

FORMAT = 1  # bump to force re-conversion when the output format changes

TEXT_EXT = {
    ".txt", ".md", ".markdown", ".rst", ".csv", ".tsv", ".json", ".jsonl", ".yaml", ".yml", ".xml",
    ".log", ".ini", ".cfg", ".conf", ".toml", ".tex", ".org", ".adoc", ".sql", ".py", ".sh", ".c", ".h",
    ".cpp", ".java", ".js", ".ts", ".go", ".rs", ".rb", ".pl", ".ps1", ".bat", ".srt", ".vtt",
}
IMAGE_EXT = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff", ".gif"}
OFFICE_EXT = {".docx", ".pptx", ".xlsx", ".xls", ".html", ".htm", ".msg", ".epub", ".ipynb"}
LEGACY = {
    ".doc": "save it as .docx", ".ppt": "save it as .pptx", ".rtf": "save it as .docx or .txt",
    ".odt": "save it as .docx", ".ods": "save it as .xlsx", ".odp": "save it as .pptx",
    ".pages": "export it as .docx or PDF", ".key": "export it as .pptx or PDF", ".numbers": "export it as .xlsx",
}

PAGE_PROMPT = (
    "Transcribe everything written on this page, exactly as written and in reading order, as Markdown. "
    "Use Markdown tables for tables. Where there is a figure, photo, chart or diagram, put a one-line "
    "description of it in square brackets. Do not translate, summarise or comment. "
    "If the page is blank, reply with only: [blank page]"
)
IMAGE_PROMPT = (
    "First describe this image in a short paragraph for someone who cannot see it. Then, under the "
    "heading '### Text in the image', transcribe any text in it exactly as written, using Markdown tables "
    "for tables. If there is no text, leave that section out. Do not add other commentary."
)
SCAN_NOTE = "*(scanned page, transcribed by the model: check exact figures against the original)*"
MIN_TEXT = 40      # fewer characters than this on a PDF page means "no usable text layer"
RENDER_SIDE = 1600  # longest side, in pixels, of a page image sent to the model


def say(msg=""):
    print(msg, file=sys.stderr, flush=True)


class Vision:
    """Lazy connection to the local model server; started through the launcher on first use."""

    def __init__(self, launcher, enabled):
        self.launcher = launcher
        self.enabled = enabled
        self.url = None
        self.key = None
        self.failed = False
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def connect(self):
        if self.url or self.failed or not self.enabled:
            return bool(self.url)
        say("  starting the model to read scanned pages and images...")
        try:
            out = subprocess.run(["bash", self.launcher, "_server"], stdout=subprocess.PIPE, check=True, text=True)
            self.url, self.key = out.stdout.strip().splitlines()[-1].split(" ", 1)
        except (subprocess.CalledProcessError, IndexError, ValueError, OSError):
            self.failed = True
            say("  the model could not be started; scanned pages and images are left untranscribed.")
            return False
        return True

    def read(self, png, prompt):
        """Return the model's transcription of an image, or None."""
        if not self.connect():
            return None
        body = {
            "model": os.environ.get("FIELDKIT_MODEL", "model"),
            "messages": [{"role": "user", "content": [
                {"type": "image_url", "image_url": {"url": "data:image/png;base64," + base64.b64encode(png).decode()}},
                {"type": "text", "text": prompt},
            ]}],
            "temperature": 0.1,
            "max_tokens": 4096,
            "chat_template_kwargs": {"enable_thinking": False},
        }
        req = urllib.request.Request(
            self.url + "/chat/completions", data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json", "Authorization": "Bearer " + self.key})
        try:
            with self.opener.open(req, timeout=3600) as resp:
                reply = json.load(resp)
            text = (reply["choices"][0]["message"].get("content") or "").strip()
        except (urllib.error.URLError, OSError, KeyError, IndexError, ValueError) as err:
            detail = ""
            if isinstance(err, urllib.error.HTTPError):
                detail = err.read().decode("utf-8", "replace")[:300]
            say(f"  the model did not return a transcription ({err}) {detail}")
            return None
        text = re.sub(r"^```(?:markdown)?\s*\n(.*)\n```\s*$", r"\1", text, flags=re.S)
        return text or None


def to_png(image):
    from PIL import Image
    if image.mode not in ("RGB", "L"):
        image = image.convert("RGB")
    if max(image.size) > RENDER_SIDE:
        image.thumbnail((RENDER_SIDE, RENDER_SIDE), Image.LANCZOS)
    buf = io.BytesIO()
    image.save(buf, "PNG")
    return buf.getvalue()


def clean(text):
    text = text.replace("\r\n", "\n").replace("\r", "\n").replace("\x00", "").replace("￾", "")
    text = re.sub(r"[ \t]+\n", "\n", text)
    return re.sub(r"\n{3,}", "\n\n", text).strip()


def convert_pdf(path, vision):
    """Return (markdown body, facts dict)."""
    import pypdfium2 as pdfium
    pdf = pdfium.PdfDocument(path)
    try:
        total = len(pdf)
        parts, scanned, missed = [], 0, 0
        for number in range(total):
            page = pdf[number]
            textpage = page.get_textpage()
            text = clean(textpage.get_text_bounded())
            textpage.close()
            note = ""
            if len(text) < MIN_TEXT:
                # A scan, or a page that is only a picture: ask the model to read it.
                transcript = None
                if vision.enabled and not vision.failed:
                    say(f"  page {number + 1} of {total} has no text layer, reading it with the model...")
                    width, height = page.get_size()
                    bitmap = page.render(scale=RENDER_SIDE / max(width, height, 1))
                    transcript = vision.read(to_png(bitmap.to_pil()), PAGE_PROMPT)
                    bitmap.close()
                if transcript:
                    text, note, scanned = transcript, SCAN_NOTE + "\n\n", scanned + 1
                elif not text:
                    text, missed = "[This page has no text layer and was not transcribed.]", missed + 1
            page.close()
            parts.append(f"## Page {number + 1}\n\n{note}{text}")
    finally:
        pdf.close()
    facts = {"pages": total}
    if scanned:
        facts["transcribed"] = scanned
    if missed:
        facts["untranscribed"] = missed
    return "\n\n".join(parts), facts


def convert_image(path, vision):
    from PIL import Image, ImageSequence
    parts, missed = [], 0
    with Image.open(path) as image:
        frames = [frame.copy() for frame in ImageSequence.Iterator(image)] if path.lower().endswith((".tif", ".tiff")) else [image.copy()]
    for number, frame in enumerate(frames, 1):
        if len(frames) > 1:
            say(f"  reading page {number} of {len(frames)} with the model...")
            text = vision.read(to_png(frame), PAGE_PROMPT)
            head = f"## Page {number}\n\n"
        else:
            say("  reading the image with the model...")
            text = vision.read(to_png(frame), IMAGE_PROMPT)
            head = ""
        if not text:
            text, missed = "[This image was not transcribed.]", missed + 1
        parts.append(head + text)
    facts = {"pages": len(frames)} if len(frames) > 1 else {}
    facts["transcribed"] = len(frames) - missed
    if missed:
        facts["untranscribed"] = missed
    return "\n\n".join(parts), facts


_markitdown = None


def convert_office(path):
    global _markitdown
    if _markitdown is None:
        from markitdown import MarkItDown
        _markitdown = MarkItDown(enable_plugins=False)
    return clean(_markitdown.convert_local(path).text_content), {}


def read_text(path):
    """Decode a text file, or return None if it does not look like text."""
    if not os.path.isfile(path):
        return None
    with open(path, "rb") as handle:
        sample = handle.read(65536)
        if sample.startswith((b"\xff\xfe", b"\xfe\xff")):
            data = sample + handle.read()
            try:
                return data.decode("utf-16")
            except UnicodeDecodeError:
                return None
        if b"\x00" in sample:
            return None
        printable = sum(1 for byte in sample if byte >= 32 or byte in (9, 10, 13))
        try:
            codecs.getincrementaldecoder("utf-8")().decode(sample, final=len(sample) < 65536)
        except UnicodeDecodeError:
            if sample and printable / len(sample) < 0.95:
                return None
        data = sample if len(sample) < 65536 else sample + handle.read()
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        pass
    if sample and printable / len(sample) < 0.95:
        return None
    return data.decode("cp1252", "replace")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


HEADER = re.compile(r"^<!-- (?:fieldkit|gemma)-add (.*) -->$")   # "gemma": what this folder was called before


def read_header(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            match = HEADER.match(handle.readline().rstrip("\n"))
    except OSError:
        return None
    return dict(re.findall(r'(\w+)="([^"]*)"', match.group(1))) if match else None


def gather(arguments, docs):
    """Expand files and directories into (source, path relative to docs/) pairs."""
    found = []
    for argument in arguments:
        source = os.path.abspath(argument)
        if os.path.isdir(source):
            inside = os.path.commonpath([source, docs]) == docs
            base = os.path.relpath(source, docs) if inside else os.path.basename(source.rstrip(os.sep))
            for folder, subdirs, files in os.walk(source):
                subdirs[:] = sorted(d for d in subdirs if not d.startswith(".") and os.path.join(folder, d) != docs)
                for name in sorted(files):
                    if name.startswith("."):
                        continue
                    path = os.path.join(folder, name)
                    found.append((path, os.path.normpath(os.path.join(base, os.path.relpath(path, source)))))
        elif os.path.isfile(source):
            inside = os.path.commonpath([os.path.dirname(source), docs]) == docs
            found.append((source, os.path.relpath(source, docs) if inside else os.path.basename(source)))
        else:
            found.append((source, None))
    return found


def write_document(target, text):
    # A failed write must leave the previous document intact. Never follow a
    # pre-existing output or .part symlink, or share a temporary file across adds.
    f = tempfile.NamedTemporaryFile(dir=os.path.dirname(target), prefix=".fieldkit-", mode="w", encoding="utf-8", delete=False)
    try:
        with f:
            f.write(text)
        umask = os.umask(0)
        os.umask(umask)
        try:
            os.chmod(f.name, 0o666 & ~umask)    # temporary files are private; documents are not
        except OSError:
            pass                                # exFAT and NTFS have no modes to set
        os.replace(f.name, target)
    except BaseException:
        os.unlink(f.name)
        raise


def add_one(source, rel, docs, vision, force):
    """Convert one file. Returns (status, detail) where status is added|current|skipped|failed."""
    ext = os.path.splitext(source)[1].lower()
    target = os.path.join(docs, rel)

    if os.path.islink(source) and not os.path.exists(source):
        return "failed", "broken symbolic link"
    if not os.path.isfile(source):
        return "skipped", "not a regular file"
    if rel == "INDEX.md" or (ext == ".md" and read_header(source) is not None):
        return "quiet", ""  # our own output, met while walking docs/
    if ext in LEGACY:
        return "skipped", f"{ext} files cannot be read; {LEGACY[ext]} and add that"

    if ext == ".pdf" or ext in IMAGE_EXT or ext in OFFICE_EXT:
        target += ".md"
        digest = sha256(source)
        old = read_header(target)
        if old and not force and old.get("sha256") == digest and old.get("format") == str(FORMAT):
            if not (int(old.get("untranscribed", 0)) and vision.enabled):
                return "current", "already added, unchanged"
        if ext == ".pdf":
            body, facts = convert_pdf(source, vision)
        elif ext in IMAGE_EXT:
            if not vision.enabled:
                return "skipped", "images need the model's vision (it is switched off)"
            body, facts = convert_image(source, vision)
        else:
            body, facts = convert_office(source)
        words = len(body.split())
        if words == 0:
            return "failed", "no text could be extracted"
        name = os.path.basename(source).replace('"', "'").replace("\n", " ").replace("\r", " ")
        facts_text = "".join(f' {key}="{value}"' for key, value in facts.items())
        pages = f" ({facts['pages']} pages)" if facts.get("pages", 0) > 1 else ""
        how = ' Page numbers of the original are marked "## Page N".' if "pages" in facts else ""
        header = (
            f'<!-- fieldkit-add source="{name}" sha256="{digest}" format="{FORMAT}" '
            f'added="{datetime.date.today().isoformat()}"{facts_text} -->\n'
            f"# {name}\n\nText of the document {name}{pages}, converted by fieldkit add.{how}\n\n"
        )
        os.makedirs(os.path.dirname(target), exist_ok=True)
        write_document(target, header + body + "\n")
        detail = f"{facts['pages']} page{'s' if facts['pages'] != 1 else ''}, " if "pages" in facts else ""
        detail += f"{words:,} words"
        if facts.get("transcribed") and ext == ".pdf":
            detail += f", {facts['transcribed']} scanned page{'s' if facts['transcribed'] != 1 else ''} read by the model"
        if facts.get("untranscribed"):
            detail += f", {facts['untranscribed']} NOT transcribed"
        return "added", detail

    # Everything else is kept as it is, if it is text.
    text = read_text(source)
    if text is None:
        return "skipped", "not a format fieldkit add can read (PDF, Word, PowerPoint, Excel, HTML, EPUB, images, text)"
    if os.path.abspath(source) == os.path.abspath(target) or (os.path.exists(target) and os.path.samefile(source, target)):
        return "current", "already in docs/"
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if os.path.exists(target) and not os.path.islink(target):
        with open(target, encoding="utf-8", errors="replace") as handle:
            if handle.read() == text and not force:
                return "current", "already added, unchanged"
    write_document(target, text)
    return "added", f"{len(text.split()):,} words, copied as text"


def first_line(text):
    for line in text.splitlines():
        line = line.strip().strip("#*|-_ ").strip()
        if len(line) >= 4 and not line.startswith("<!--") and not re.fullmatch(r"Page \d+", line):
            return line[:90].replace("|", "/")
    return ""


def write_index(docs):
    rows = []
    for folder, subdirs, files in os.walk(docs):
        subdirs[:] = sorted(d for d in subdirs if not d.startswith("."))
        for name in sorted(files):
            path = os.path.join(folder, name)
            rel = os.path.relpath(path, docs)
            if rel == "INDEX.md" or name.startswith(".") or name.endswith(".part"):
                continue
            if os.path.exists(path + ".md") and read_header(path + ".md") is not None:
                continue  # an original that sits next to its converted text
            text = read_text(path)
            if text is None:
                rows.append((rel, "", "", "not text: run `fieldkit add` on it to make it readable"))
                continue
            header = read_header(path) or {}
            body = text.split("\n\n", 2)[-1] if header else text
            rows.append((rel, header.get("pages", ""), f"{len(body.split()):,}", first_line(body)))
    lines = [
        "# Documents",
        "",
        "Every file under docs/, one per row. Files ending in .pdf.md, .docx.md and so on are the text of",
        'the original document with that name; in those, "## Page N" marks the original page numbers.',
        "",
        "| File | Pages | Words | Begins with |",
        "| --- | --- | --- | --- |",
    ]
    lines += [f"| {rel} | {pages} | {words} | {start} |" for rel, pages, words, start in rows]
    write_document(os.path.join(docs, "INDEX.md"), "\n".join(lines) + "\n")
    return len(rows)


def main():
    parser = argparse.ArgumentParser(prog="fieldkit add", add_help=False)
    parser.add_argument("--workspace", required=True)
    parser.add_argument("--launcher", required=True)
    parser.add_argument("--no-vision", action="store_true")
    parser.add_argument("--force", action="store_true")
    parser.add_argument("files", nargs="+")
    options = parser.parse_args()

    docs = os.path.join(os.path.abspath(options.workspace), "docs")
    os.makedirs(docs, exist_ok=True)
    vision = Vision(options.launcher, not options.no_vision)

    counts = {"added": 0, "current": 0, "skipped": 0, "failed": 0}
    for source, rel in gather(options.files, docs):
        shown = os.path.relpath(source) if not os.path.relpath(source).startswith("..") else source
        if rel is None:
            say(f"{shown}: no such file")
            counts["failed"] += 1
            continue
        try:
            status, detail = add_one(source, rel, docs, vision, options.force)
        except Exception as err:  # one unreadable document must not stop the rest
            status, detail = "failed", f"{type(err).__name__}: {err}"
        if status == "quiet":
            continue
        counts[status] += 1
        mark = {"added": "+", "current": "=", "skipped": "-", "failed": "!"}[status]
        say(f"{mark} {shown}: {detail}")

    total = write_index(docs)
    say()
    say(f"{counts['added']} added, {counts['current']} unchanged, {counts['skipped']} skipped, {counts['failed']} failed. "
        f"{total} documents in {docs} (list: docs/INDEX.md).")
    if counts["added"] or counts["current"]:
        say("Ask about them with:  fieldkit    or    fieldkit ask \"...\"")
    return 1 if counts["failed"] else 0


if __name__ == "__main__":
    sys.exit(main())
