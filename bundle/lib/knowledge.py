#!/usr/bin/env python3
"""Knowledge bases: text the model can look things up in, found by meaning.

A knowledge base is one SQLite file, knowledge/<name>.db in this folder:

  meta(key, value)               what it is, where it came from, how it was built
  doc(id, title, n, ref, body)   one row per article: body holds its passages (JSON list of
                                 [heading, text], raw deflate with the dictionary in meta);
                                 id is the number of its first passage, n how many it has
  vec(id, n, bits)               the passages' embeddings, coarse: one bit for each of the 768
                                 dimensions (is it above the corpus average?), 96 bytes a
                                 passage, in blocks of 8192 in passage order; id is the number
                                 of the block's first passage
  fine(id, v)                    the same embeddings, fine: one signed byte per dimension,
                                 768 bytes a passage, one row per passage
  source(name, lines, complete)  which input has been read, so that a build can be resumed

Search embeds the question with the same model that embedded the passages (EmbeddingGemma 2,
served by the bundle's llama.cpp), compares its bits with every passage's by Hamming distance
(NumPy; about 0.07 s per million passages on one core), and puts the nearest few hundred in
their true order with the fine vectors. Measured on Wikipedia passages, that returns 97 to 100
of 100 of the passages an exact search over the original vectors returns; ordering by the bits
alone, which is what a knowledge base built with --coarse does, returns about 60.

  knowledge.py list
  knowledge.py search [-n N] [--kb NAME] [--json] QUESTION
  knowledge.py read [--kb NAME] TITLE
  knowledge.py build FILE.db [--source source.json] [--coarse] [--keep-vectors FILE] INPUT...
  knowledge.py refit FILE.db VECTORS      quantize again from vectors kept with --keep-vectors
  knowledge.py compact FILE.db
  knowledge.py mcp               the same search and read as tools for the terminal agent
                                 (Model Context Protocol over stdin/stdout)

Only the standard library and NumPy are used. The launcher ("fieldkit search", "fieldkit kb") sets
the environment this expects; see there.
"""
import argparse
import collections
import gzip
import hashlib
import itertools
import json
import os
import re
import signal
import sqlite3
import subprocess
import sys
import tempfile
import textwrap
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from concurrent.futures import ThreadPoolExecutor

import numpy as np

FORMAT = 1
DIM = 768
NBYTES = DIM // 8
BLOCK = 8192
FIT = 4096         # passages embedded before the quantization is fitted to them
STEPS = 24         # fine vectors: steps per standard deviation of a dimension
TARGET = 1200      # characters a passage is filled to when this file does the cutting
MAXIMUM = 2000     # and the most one may hold
QUERY_PREFIX = "task: search result | query: "
HOME = os.environ.get("FIELDKIT_HOME") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EMBED_MODEL = os.environ.get("FIELDKIT_EMBED_MODEL") or os.path.join(HOME, "knowledge", "embed.gguf")


class Problem(Exception):
    pass


class Refused(Problem):
    """The embedding server answered, with an error (for example: text too long)."""


# ------------------------------------------------------------------------------ storage

def kb_files():
    """name -> path of every knowledge base: this folder's, then the state directory's."""
    found = {}
    dirs = [os.path.join(HOME, "knowledge")]
    if os.environ.get("FIELDKIT_STATE"):
        dirs.append(os.path.join(os.environ["FIELDKIT_STATE"], "knowledge"))
    for d in dirs:
        if os.path.isdir(d):
            for name in sorted(os.listdir(d)):
                if name.endswith(".db") and not name.startswith("."):      # "._x.db": what macOS leaves on exFAT
                    found.setdefault(name[:-3], os.path.join(d, name))
    return found


def deflate(data, zdict):
    c = zlib.compressobj(9, zlib.DEFLATED, -15, 9, zdict=zdict) if zdict else zlib.compressobj(9, zlib.DEFLATED, -15, 9)
    return c.compress(data) + c.flush()


def inflate(data, zdict):
    d = zlib.decompressobj(-15, zdict=zdict) if zdict else zlib.decompressobj(-15)
    return d.decompress(data) + d.flush()


WORDS = re.compile(rb"[^\sA-Za-z0-9]*\s*[A-Za-z0-9]+|[^\sA-Za-z0-9]+")


def train_dictionary(samples, size=32768):
    """A preset dictionary for deflate: the words and short phrases that save the most,
    the most valuable last (deflate reaches the end of the dictionary most cheaply)."""
    count = collections.Counter()
    for sample in samples:
        words = WORDS.findall(sample[:16384])
        for n in (1, 2, 3, 4):
            count.update(b"".join(words[i:i + n]) for i in range(len(words) - n + 1))
    scored = sorted(((c * (len(s) - 3), s) for s, c in count.items() if c >= 4 and len(s) >= 4), reverse=True)
    out, total = [], 0
    for _, s in scored:
        if total + len(s) > size:
            break
        if any(s in o for o in out[-400:]):
            continue
        out.append(s)
        total += len(s)
    return b"".join(reversed(out))


def fit(vectors):
    """How a knowledge base stores its vectors: the centre they are measured from and the size
    of one step of the fine vectors, per dimension. Embeddings of one model share a large
    common part and differ in small ones, so both are taken from the vectors themselves; a
    few hundred are enough (the spread per dimension varies little), and vectors added later
    are stored with the same two."""
    center = vectors.mean(axis=0)
    step = np.maximum(vectors.std(axis=0), 0.01) / STEPS
    return center.astype("<f4"), step.astype("<f4")


def coarse(vectors, center):
    return np.packbits(vectors > center, axis=-1)


def fine(vectors, center, step):
    return np.clip(np.rint((vectors - center) / step), -127, 127).astype(np.int8)


class KB:
    """One knowledge base, opened for reading."""

    def __init__(self, name, path):
        self.name, self.path = name, path
        uri = "file:" + urllib.parse.quote(os.path.abspath(path)) + "?mode=ro"
        self.db = None
        try:
            self.db = sqlite3.connect(uri, uri=True)
            self.meta = dict(self.db.execute("SELECT key, value FROM meta"))
        except sqlite3.OperationalError:
            if self.db is not None:
                self.db.close()
            # A drive that cannot be written to at all (no lock or journal files possible).
            self.db = sqlite3.connect(uri + "&immutable=1", uri=True)
            try:
                self.meta = dict(self.db.execute("SELECT key, value FROM meta"))
            except sqlite3.DatabaseError as e:
                self.db.close()
                raise Problem(f"{path} is not a knowledge base ({e})")
        except sqlite3.DatabaseError as e:
            if self.db is not None:
                self.db.close()
            raise Problem(f"{path} is not a knowledge base ({e})")
        if self.meta.get("format") != FORMAT:
            self.db.close()
            raise Problem(f"{path} has format {self.meta.get('format')}; this program reads format {FORMAT}")
        # (a knowledge base whose build has only just begun has neither yet, and no passages)
        raw_center = self.meta.get("center") or bytes(4 * DIM)
        raw_step = self.meta.get("step") or bytes(4 * DIM)
        if not isinstance(raw_center, (bytes, bytearray)) or not isinstance(raw_step, (bytes, bytearray)) \
                or len(raw_center) != 4 * DIM or len(raw_step) != 4 * DIM:
            self.db.close()
            raise Problem(f"{path} is damaged (invalid quantization parameters)")
        self.center = np.frombuffer(raw_center, dtype="<f4")
        self.step = np.frombuffer(raw_step, dtype="<f4")
        self.zdict = self.meta.get("zdict") or b""
        self.title = self.meta.get("title") or name
        self.docs, self.chunks = self.meta.get("articles"), self.meta.get("passages")
        if self.docs is None or self.chunks is None:
            self.docs, self.chunks = self.db.execute(
                "SELECT (SELECT count(*) FROM doc), (SELECT coalesce(max(id + n), 1) - 1 FROM vec)").fetchone()

    def describe(self):
        text = self.title
        if self.meta.get("snapshot"):
            text += f", as of {self.meta['snapshot']}"
        return f"{text}, {self.docs:,} articles"

    def check_model(self):
        size = self.meta.get("embed_size")
        if size and os.path.exists(EMBED_MODEL) and os.path.getsize(EMBED_MODEL) != size:
            raise Problem(f"{self.path} was built with another embedding model ({self.meta.get('embed_model')}); "
                          "it cannot be searched with the one in this folder")

    def scan(self, qbits, k, threads):
        """The k passages nearest to the question by Hamming distance: (ids, their stored bits)."""
        q = np.frombuffer(qbits.tobytes(), dtype="<u8")

        def score(row):
            first, n, blob = row
            if len(blob) != n * NBYTES:
                raise Problem(f"{self.path} is damaged (vector block {first})")
            arr = np.frombuffer(blob, dtype=np.uint8).reshape(n, NBYTES)
            d = np.bitwise_count(arr.view("<u8") ^ q).sum(axis=1, dtype=np.uint16)
            idx = np.argpartition(d, k - 1)[:k] if n > k else np.arange(n)
            idx.sort()
            return first + idx, d[idx], arr[idx]

        def best(parts):
            ids, d, bits = (np.concatenate([p[i] for p in parts]) for i in range(3))
            keep = np.argsort(d, kind="stable")[:k]     # equal distance: the earlier passage wins
            keep.sort()
            return ids[keep], d[keep], bits[keep]

        parts = []
        for part in pmap(score, self.db.execute("SELECT id, n, bits FROM vec ORDER BY id"), threads):
            parts.append(part)
            if len(parts) >= 32:
                parts = [best(parts)]
        if not parts:
            return np.zeros(0, dtype=np.int64), np.zeros((0, NBYTES), dtype=np.uint8)
        ids, _, bits = best(parts)
        return ids, bits

    def rank(self, v, k, threads):
        """The k nearest passages by their bits, in the order of their estimated cosine
        similarity to the question vector v: (ids, scores), best first."""
        ids, bits = self.scan(coarse(v, self.center), k, threads)
        if not len(ids):
            return ids, np.zeros(0, dtype=np.float32)
        base = float(v @ self.center)
        rows = {}
        if self.meta.get("fine"):
            wanted = [int(i) for i in ids]
            for at in range(0, len(wanted), 500):
                rows.update(self.db.execute(f"SELECT id, v FROM fine WHERE id IN ({','.join(map(str, wanted[at:at + 500]))})"))
        if len(rows) == len(ids):
            if any(not isinstance(b, (bytes, bytearray)) or len(b) != DIM for b in rows.values()):
                raise Problem(f"{self.path} is damaged (fine vectors)")
            near = np.stack([np.frombuffer(rows[int(i)], dtype=np.int8) for i in ids]).astype(np.float32)
            scores = base + near @ (v * self.step)
        else:
            # Bits only: each dimension counts as its typical distance from the centre, on its side.
            scores = base + (np.unpackbits(bits, axis=1).astype(np.float32) * 2 - 1) @ (v * self.step * (STEPS * 0.8))
        order = np.argsort(-scores, kind="stable")
        return ids[order], scores[order]

    def doc_at(self, chunk_id):
        row = self.db.execute("SELECT id, title, n, ref, body FROM doc WHERE id <= ? ORDER BY id DESC LIMIT 1",
                              (int(chunk_id),)).fetchone()
        return row if row and chunk_id < row[0] + row[2] else None

    def passages(self, body):
        try:
            return json.loads(inflate(body, self.zdict))
        except (zlib.error, ValueError, TypeError) as e:
            raise Problem(f"{self.path} is damaged ({e})")

    def find(self, title):
        """The article with this title (ignoring case if need be), or None and similar titles."""
        title = " ".join(title.split())
        if not title:
            return None, []
        rows = self.db.execute("SELECT id, title, n, ref, body FROM doc WHERE title = ? COLLATE NOCASE LIMIT 20", (title,)).fetchall()
        for row in rows:
            if row[1] == title:
                return row, []
        if rows:
            return rows[0], []
        near = self.db.execute("SELECT title FROM doc WHERE title COLLATE NOCASE >= ? AND title COLLATE NOCASE < ? LIMIT 8",
                               (title, title + "\U0010ffff")).fetchall()
        return None, [t for (t,) in near]


def pmap(fn, items, threads):
    """map() on a few threads, in order, holding only a handful of items at a time."""
    if threads <= 1:
        yield from map(fn, items)
        return
    with ThreadPoolExecutor(threads) as pool:
        window = collections.deque()
        for item in items:
            window.append(pool.submit(fn, item))
            if len(window) >= threads * 2:
                yield window.popleft().result()
        while window:
            yield window.popleft().result()


def scan_threads():
    for name in ("FIELDKIT_KB_THREADS", "FIELDKIT_THREADS"):
        if os.environ.get(name, "").isdigit():
            return max(1, min(int(os.environ[name]), 8))
    try:
        return max(1, min(len(os.sched_getaffinity(0)), 4))
    except (AttributeError, OSError):
        return 2


# ------------------------------------------------------------------------------ embedding

class Embedder:
    """Client of the embedding server. The launcher starts that server on request
    ("fieldkit _embed" prints its address) and stops it with the last session."""

    def __init__(self):
        self.url = os.environ.get("FIELDKIT_EMBED_URL", "").rstrip("/")
        self.key = os.environ.get("FIELDKIT_EMBED_KEY", "")
        self.given = bool(self.url)
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def start(self):
        try:
            run = subprocess.run(["bash", os.path.join(HOME, "fieldkit"), "_embed"], stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=900)
        except (OSError, subprocess.TimeoutExpired) as e:
            raise Problem(f"could not start the embedding server: {e}")
        parts = run.stdout.split()
        if run.returncode != 0 or len(parts) != 2:
            raise Problem("could not start the embedding server: " + (run.stderr.strip() or "no answer from the launcher"))
        self.url, self.key = parts[0].rstrip("/"), parts[1]

    def post(self, texts):
        req = urllib.request.Request(self.url + "/embeddings", data=json.dumps({"model": "embed", "input": texts}).encode(),
                                     headers={"Content-Type": "application/json", "Authorization": "Bearer " + self.key})
        for attempt in range(300):
            try:
                with self.opener.open(req, timeout=900) as r:
                    data = json.load(r)["data"]
                break
            except urllib.error.HTTPError as e:
                detail = e.read(300).decode("utf-8", "replace")
                if e.code == 503 and attempt < 299:      # the model is still being loaded
                    time.sleep(1)
                    continue
                raise Refused(f"the embedding server refused the text: HTTP {e.code} {detail}")
        data.sort(key=lambda d: d["index"])
        v = np.asarray([d["embedding"] for d in data], dtype=np.float32)
        if v.shape != (len(texts), DIM):
            raise Problem(f"the embedding server returned vectors of shape {v.shape}; {DIM} dimensions are expected")
        return v

    def embed(self, texts):
        if not self.url:
            self.start()
        try:
            return self.post(texts)
        except Refused:
            raise
        except (urllib.error.URLError, OSError) as e:
            if self.given:
                raise Problem(f"the embedding server at {self.url} does not answer: {e}")
        self.start()        # it was stopped in the meantime ("fieldkit stop"): once more
        try:
            return self.post(texts)
        except (urllib.error.URLError, OSError) as e:
            raise Problem(f"the embedding server does not answer: {e}")

    def embed_each(self, texts):
        """Like embed(), but a text the server refuses is shortened until it is taken."""
        try:
            return self.embed(texts)
        except Refused:
            pass
        out = []
        for text in texts:
            for cut in (None, 3000, 1500, 600):
                try:
                    out.append(self.embed([text if cut is None else text[:cut]])[0])
                    break
                except Refused:
                    if cut == 600:
                        raise
        return np.stack(out)


def doc_prompt(title, heading, text):
    label = " — ".join(x for x in (title, heading) if x) or "none"
    return f"title: {label} | text: {text}"


# ------------------------------------------------------------------------------ search

def open_kbs(only=None):
    files = kb_files()
    if only:
        if only not in files:
            raise Problem(f"there is no knowledge base called \"{only}\" (there " +
                          (f"are: {', '.join(files)})" if files else "is none in this folder)"))
        files = {only: files[only]}
    if not files:
        raise Problem("there is no knowledge base in this folder (knowledge/*.db)")
    return [KB(name, path) for name, path in files.items()]


def search(kbs, embedder, query, limit=5, per_doc=2):
    query = " ".join(query.split())
    if not query:
        raise Problem("the question is empty")
    limit = max(1, min(int(limit), 20))
    for kb in kbs:
        kb.check_model()
    v = embedder.embed([QUERY_PREFIX + query])[0]
    k, threads = max(200, 40 * limit), scan_threads()
    cands = []
    for kb in kbs:
        ids, scores = kb.rank(v, k, threads)
        cands += [(float(s), kb, int(i)) for s, i in zip(scores, ids)]
    cands.sort(key=lambda c: -c[0])       # the scores estimate the same cosine in every knowledge base
    hits, seen, cache = [], collections.Counter(), {}
    for score, kb, cid in cands:
        doc = kb.doc_at(cid)
        if not doc or seen[kb.name, doc[0]] >= per_doc:
            continue
        seen[kb.name, doc[0]] += 1
        if (kb.name, doc[0]) not in cache:
            cache[kb.name, doc[0]] = kb.passages(doc[4])
        heading, text = cache[kb.name, doc[0]][cid - doc[0]]
        hits.append({"title": doc[1], "heading": heading, "text": text, "ref": doc[3] or "", "passage": cid - doc[0] + 1,
                     "passages": doc[2], "score": round(score, 3), "source": kb.title, "kb": kb.name})
        if len(hits) == limit:
            break
    return hits


def render_hits(hits):
    if not hits:
        return "Nothing was found in the knowledge base."
    out = []
    for i, h in enumerate(hits, 1):
        out.append(f"[{i}] {h['title']}" + (f" — {h['heading']}" if h["heading"] else ""))
        out.append(f"    {h['source']}, passage {h['passage']} of {h['passages']}" + (f", {h['ref']}" if h["ref"] else ""))
        out.append(h["text"])
        out.append("")
    return "\n".join(out).rstrip()


def read(kbs, title, start=1, budget=8000):
    near = []
    for kb in kbs:
        doc, similar = kb.find(title)
        near += similar
        if not doc:
            continue
        chunks = kb.passages(doc[4])
        start = max(1, min(int(start), len(chunks)))
        out, used, i = [f"{doc[1]} ({kb.title}" + (f", {doc[3]}" if doc[3] else "") + ")", ""], 0, start
        while i <= len(chunks) and (i == start or used + len(chunks[i - 1][1]) <= budget):
            heading, text = chunks[i - 1]
            out += [f"[passage {i} of {len(chunks)}" + (f": {heading}" if heading else "") + "]", text, ""]
            used += len(text)
            i += 1
        if i <= len(chunks):
            out.append(f"(more: read again with passage={i})")
        return "\n".join(out).rstrip()
    if near:
        return f"There is no article titled \"{title}\". Titles that start the same way: " + "; ".join(dict.fromkeys(near))
    return f"There is no article titled \"{title}\". Use search to find the right title."


# ------------------------------------------------------------------------------ build

def cut(text, limit=MAXIMUM):
    """Pieces of at most `limit` characters, cut at a line end, sentence end or space."""
    text = text.strip()
    while len(text) > limit:
        at = max(text.rfind("\n", 0, limit), text.rfind(". ", 0, limit) + 1)
        if at < limit // 2:
            at = text.rfind(" ", 0, limit)
        if at < limit // 2:
            at = limit
        yield text[:at].strip()
        text = text[at:].strip()
    if text:
        yield text


def passages_of(text):
    """Plain text -> passages of about TARGET characters, paragraphs kept whole where possible."""
    out, cur = [], ""
    for para in re.split(r"\n[ \t]*\n", text):
        for piece in cut(para):
            if cur and len(cur) + len(piece) > TARGET:
                out.append(cur)
                cur = ""
            cur = cur + "\n\n" + piece if cur else piece
    if cur:
        out.append(cur)
    return out


def normalize(doc):
    """One input record -> (title, ref, [[heading, text], ...]) or None when it holds no text."""
    title = " ".join(str(doc.get("title") or "").split()) or "Untitled"
    chunks = []
    for item in doc.get("chunks") or []:
        heading, text = (item if isinstance(item, (list, tuple)) and len(item) == 2 else ("", item))
        for piece in cut(str(text or "")):
            chunks.append([" ".join(str(heading or "").split()), piece])
    if not chunks and doc.get("text"):
        chunks = [["", p] for p in passages_of(str(doc["text"]))]
    return (title, str(doc.get("ref") or doc.get("url") or ""), chunks) if chunks else None


HEADING = re.compile(r"^#{1,6}[ \t]+(.+?)[ \t#]*$", re.M)


def text_file(path, name):
    """A text or Markdown file as one record; Markdown headings become passage headings."""
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    chunks, heading, last, title = [], "", 0, None
    for m in itertools.chain(HEADING.finditer(text) if path.lower().endswith((".md", ".markdown")) else (), [None]):
        end = m.start() if m else len(text)
        chunks += [[heading, p] for p in passages_of(text[last:end])]
        if m and title is None and not chunks and m.group(0).startswith("# "):
            title, last = m.group(1), m.end()       # a first-level heading at the top names the document
        elif m:
            heading, last = m.group(1), m.end()
    return {"title": title or name, "ref": name, "chunks": chunks}


def input_files(paths):
    files = []
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, names in os.walk(p):
                dirs[:] = sorted(d for d in dirs if not d.startswith("."))
                for n in sorted(names):
                    full = os.path.join(root, n)
                    if not n.startswith(".") and n.lower().endswith((".jsonl", ".jsonl.gz", ".md", ".markdown", ".txt")) and os.path.isfile(full):
                        files.append((os.path.relpath(full, p), full))
        elif os.path.isfile(p):
            files.append((os.path.basename(p), p))
        else:
            raise Problem(f"no such file or directory: {p}")
    if not files:
        raise Problem("nothing to read: give .jsonl, .jsonl.gz, .md or .txt files, or directories holding them")
    return files


def source_key(name, path):
    """Key in `source`: relative name plus a content fingerprint, so files with the same name
    in different folders (such as tier-0/ and tier-1/) do not look like the same file."""
    size = os.path.getsize(path)
    h = hashlib.sha256(f"{size}\0".encode())
    with open(path, "rb") as f:
        h.update(f.read(1 << 20))
        if size > 1 << 20:
            f.seek(max(1 << 20, size - (1 << 20)))
            h.update(f.read(1 << 20))
    return f"{name}\t{h.hexdigest()[:16]}"


def read_records(path, name, done=0):
    """(line number, record or None) for the lines of one input file after the first `done`."""
    if not name.lower().endswith((".jsonl", ".jsonl.gz")):
        if not done:        # (a commit can land between a text file's only record and its end mark)
            yield 1, normalize(text_file(path, name))
        return
    with (gzip.open(path, "rt", encoding="utf-8") if path.lower().endswith(".gz") else open(path, encoding="utf-8")) as f:
        for no, line in enumerate(f, 1):
            if no <= done or not line.strip():
                continue
            try:
                record = json.loads(line)
            except ValueError as e:
                raise Problem(f"{path}, line {no}: not JSON ({e})")
            yield no, normalize(record) if isinstance(record, dict) else None


def already_in(db, path, name):
    """Is the first record of this file in the knowledge base?"""
    for _, record in read_records(path, name):
        if record:
            return bool(db.execute("SELECT 1 FROM doc WHERE title = ? COLLATE NOCASE AND ref = ?", record[:2]).fetchone())
    return True


def records(files, db):
    """(key, line number, record or None) for everything not read yet; line 0 = file finished."""
    seen = set()
    for name, path in files:
        key = source_key(name, path)
        if key in seen:
            continue
        seen.add(key)
        row = db.execute("SELECT lines, complete FROM source WHERE name = ?", (key,)).fetchone()
        if not row:
            # Knowledge bases made by Fieldkit 1.1.0 and older recorded the name alone.
            old = db.execute("SELECT lines, complete FROM source WHERE name = ?", (name,)).fetchone()
            if old and already_in(db, path, name):
                key, row = name, old
        if row and row[1]:
            continue
        for no, record in read_records(path, name, row[0] if row else 0):
            yield key, no, record
        yield key, 0, None


def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 22), b""):
            h.update(block)
    return h.hexdigest()


def build(args):
    files = input_files(args.inputs)
    if not os.path.exists(EMBED_MODEL):
        raise Problem(f"the embedding model is missing ({EMBED_MODEL})")
    embedder = Embedder()
    new = not os.path.exists(args.db) or os.path.getsize(args.db) == 0
    if new:
        meta = {"format": FORMAT, "title": os.path.basename(args.db)[:-3], "embed_model": "EmbeddingGemma 2",
                "embed_size": os.path.getsize(EMBED_MODEL), "embed_sha256": file_sha256(EMBED_MODEL),
                "dimensions": DIM, "fine": 0 if args.coarse else 1,
                "vectors": "vec.bits: one bit per dimension (value > center), packed most significant bit first; "
                           "fine.v: int8 per dimension, value = center + step * v; center and step are float32[768]",
                "pooling": "mean", "query_prompt": QUERY_PREFIX + "{question}",
                "passage_prompt": "title: {title — heading} | text: {passage}",
                "body": "JSON [[heading, text], ...], raw deflate with the preset dictionary in 'zdict'",
                "created": time.strftime("%Y-%m-%d")}
        if args.source:
            with open(args.source, encoding="utf-8") as f:
                source = json.load(f)
                for key in ("title", "snapshot", "source", "license", "license_url", "attribution", "cite"):
                    if isinstance(source.get(key), (str, int, float)):
                        meta[key] = source[key]
    db = sqlite3.connect(args.db, isolation_level=None)
    if new:
        db.execute("PRAGMA page_size = 16384")
        db.executescript("""
            BEGIN;
            CREATE TABLE meta(key TEXT PRIMARY KEY, value) WITHOUT ROWID;
            CREATE TABLE doc(id INTEGER PRIMARY KEY, title TEXT NOT NULL, n INTEGER NOT NULL, ref TEXT, body BLOB NOT NULL);
            CREATE INDEX doc_title ON doc(title COLLATE NOCASE);
            CREATE TABLE vec(id INTEGER PRIMARY KEY, n INTEGER NOT NULL, bits BLOB NOT NULL);
            CREATE TABLE fine(id INTEGER PRIMARY KEY, v BLOB NOT NULL);
            CREATE TABLE source(name TEXT PRIMARY KEY, lines INTEGER NOT NULL, complete INTEGER NOT NULL) WITHOUT ROWID;
            """)
        db.executemany("INSERT OR REPLACE INTO meta VALUES (?, ?)", meta.items())
        db.execute("COMMIT")
    else:
        meta = dict(db.execute("SELECT key, value FROM meta"))
        if meta.get("format") != FORMAT:
            raise Problem(f"{args.db} has format {meta.get('format')}; this program writes format {FORMAT}")
        if meta.get("embed_size") != os.path.getsize(EMBED_MODEL) or meta.get("embed_sha256") != file_sha256(EMBED_MODEL):
            raise Problem(f"{args.db} was built with another embedding model; it cannot be extended with this one")
        if args.coarse and meta.get("fine"):
            raise Problem(f"{args.db} was built with fine vectors; --coarse only applies to a new knowledge base")
    keep_fine = bool(meta.get("fine"))
    quant = (np.frombuffer(meta["center"], dtype="<f4"), np.frombuffer(meta["step"], dtype="<f4")) if meta.get("center") else None
    db.execute("PRAGMA synchronous = NORMAL")

    # Where the vectors stand: the last block is kept in memory until it is full.
    row = db.execute("SELECT id, n, bits FROM vec ORDER BY id DESC LIMIT 1").fetchone()
    block_first, block = (row[0], bytearray(row[2])) if row and row[1] < BLOCK else ((row[0] + row[1]) if row else 1, bytearray())
    next_id = block_first + len(block) // NBYTES
    last_doc = db.execute("SELECT id + n FROM doc ORDER BY id DESC LIMIT 1").fetchone()
    if (last_doc[0] if last_doc else 1) != next_id:
        raise Problem(f"{args.db} is damaged: articles and vectors do not line up")

    # For measuring what one bit per dimension costs (test/kb-recall.py): the vectors as they
    # came from the model, two bytes per dimension, in passage order, in a file of their own.
    floats = None
    if args.keep_vectors:
        floats = open(args.keep_vectors, "ab")
        if floats.tell() < (next_id - 1) * DIM * 2:
            raise Problem(f"{args.keep_vectors} holds fewer vectors than {args.db} has passages")
        floats.seek((next_id - 1) * DIM * 2)
        floats.truncate((next_id - 1) * DIM * 2)       # drops what an interrupted run wrote but did not commit

    stream = records(files, db)
    zdict = meta.get("zdict")
    if zdict is None:
        head = list(itertools.islice(stream, 2000))
        zdict = train_dictionary([json.dumps(r[2][2], ensure_ascii=False, separators=(",", ":")).encode() for r in head if r[2]])
        db.execute("INSERT OR REPLACE INTO meta VALUES ('zdict', ?)", (zdict,))
        stream = itertools.chain(head, stream)

    stop = []

    def on_signal(signum, frame):
        if stop:
            raise KeyboardInterrupt
        stop.append(signum)
        print("\nStopping after the passages already sent (again to stop at once)...", file=sys.stderr)
    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    def groups():
        """Records in order, cut into requests of about args.batch passages."""
        docs, marks, n = [], [], 0
        for name, no, record in stream:
            marks.append((name, no))
            if record:
                docs.append(record)
                n += len(record[2])
            if n >= args.batch or (not n and len(marks) >= 1000):
                yield docs, marks
                docs, marks, n = [], [], 0
        yield docs, marks

    counts = {"docs": 0, "chunks": 0, "commit": time.time(), "say": time.time(), "start": time.time(), "open": False}
    docs_before = db.execute("SELECT count(*) FROM doc").fetchone()[0]

    def commit():
        if not counts["open"]:
            db.execute("BEGIN")
        if block:
            db.execute("INSERT OR REPLACE INTO vec VALUES (?, ?, ?)", (block_first, len(block) // NBYTES, bytes(block)))
        db.executemany("INSERT OR REPLACE INTO meta VALUES (?, ?)", (("articles", docs_before + counts["docs"]), ("passages", next_id - 1)))
        db.execute("COMMIT")
        counts["open"], counts["commit"] = False, time.time()

    held = []      # the first groups wait here until the quantization is fitted to their vectors

    def write(docs, marks, vectors, last=False):
        nonlocal quant
        if quant is None:
            held.append((docs, marks, vectors))
            if not last and sum(len(v) for _, _, v in held if v is not None) < FIT:
                return
            sample = [v for _, _, v in held if v is not None]
            if sample:
                quant = fit(np.concatenate(sample))
                db.execute("BEGIN")
                counts["open"] = True
                db.executemany("INSERT OR REPLACE INTO meta VALUES (?, ?)", (("center", quant[0].tobytes()), ("step", quant[1].tobytes())))
            for group in held:
                store(*group)
            held.clear()
        elif docs or marks:
            store(docs, marks, vectors)

    def store(docs, marks, vectors):
        nonlocal next_id, block_first, block
        if not counts["open"]:
            db.execute("BEGIN")
            counts["open"] = True
        if docs:
            bits = coarse(vectors, quant[0])
            near = fine(vectors, *quant) if keep_fine else None
            if floats:
                floats.write(vectors.astype("<f2").tobytes())
        at = 0
        for title, ref, chunks in docs:
            db.execute("INSERT INTO doc VALUES (?, ?, ?, ?, ?)", (next_id, title, len(chunks), ref,
                       deflate(json.dumps(chunks, ensure_ascii=False, separators=(",", ":")).encode(), zdict)))
            block += bits[at:at + len(chunks)].tobytes()
            if keep_fine:
                db.executemany("INSERT INTO fine VALUES (?, ?)", ((next_id + j, near[at + j].tobytes()) for j in range(len(chunks))))
            at += len(chunks)
            next_id += len(chunks)
            while len(block) >= BLOCK * NBYTES:
                db.execute("INSERT OR REPLACE INTO vec VALUES (?, ?, ?)", (block_first, BLOCK, bytes(block[:BLOCK * NBYTES])))
                del block[:BLOCK * NBYTES]
                block_first += BLOCK
            counts["docs"] += 1
            counts["chunks"] += len(chunks)
        for name, no in marks:
            if no:
                db.execute("INSERT INTO source VALUES (?, ?, 0) ON CONFLICT(name) DO UPDATE SET lines = excluded.lines, complete = 0", (name, no))
            else:
                db.execute("INSERT INTO source VALUES (?, 0, 1) ON CONFLICT(name) DO UPDATE SET complete = 1", (name,))
        now = time.time()
        if now - counts["commit"] >= 5:
            commit()
        if now - counts["say"] >= 10:
            counts["say"] = now
            print(f"  {counts['docs']:,} articles, {counts['chunks']:,} passages, "
                  f"{counts['chunks'] / (now - counts['start']):.1f} passages/s", file=sys.stderr)

    def embed_group(docs):
        return embedder.embed_each([doc_prompt(title, heading, text) for title, _, chunks in docs for heading, text in chunks])

    finished = True
    with ThreadPoolExecutor(args.workers) as pool:
        window, sent = collections.deque(), 0
        try:
            for docs, marks in groups():
                window.append((docs, marks, pool.submit(embed_group, docs) if docs else None))
                sent += sum(len(d[2]) for d in docs)
                while window and (len(window) > args.workers or window[0][2] is None or window[0][2].done()):
                    docs, marks, job = window.popleft()
                    write(docs, marks, job.result() if job else None)
                if stop or (args.limit and sent >= args.limit):
                    finished = False
                    break
            while window:
                docs, marks, job = window.popleft()
                write(docs, marks, job.result() if job else None)
            write([], [], None, last=True)
            if floats:
                floats.close()
            commit()
        except BaseException:
            # Whatever was written since the last commit is dropped, so that the file never
            # holds an article without its vectors; the next run takes up from that commit.
            for _, _, job in window:
                if job:
                    job.cancel()
            if counts["open"]:
                db.execute("ROLLBACK")
            db.close()
            raise
    docs_total, chunks_total = docs_before + counts["docs"], next_id - 1
    db.close()
    took = time.time() - counts["start"]
    rate = f" ({counts['chunks'] / took:.1f} passages/s)" if took > 1 else ""
    print(f"{'Done' if finished else 'Stopped'}: {counts['docs']:,} articles and {counts['chunks']:,} passages added in {took:.0f} s{rate}. "
          f"The knowledge base now holds {docs_total:,} articles, {chunks_total:,} passages, {os.path.getsize(args.db) / 1e6:,.1f} MB.",
          file=sys.stderr)
    if not finished:
        print("Run the same command again to continue where this stopped.", file=sys.stderr)


def refit(path, vectors):
    """Quantizes a knowledge base again from the vectors kept beside it (build --keep-vectors):
    the centre and step are fitted to a sample of all of them instead of the first few
    thousand, and the fine vectors are written if the file was built without them."""
    db = sqlite3.connect(path, isolation_level=None)
    meta = dict(db.execute("SELECT key, value FROM meta"))
    total = db.execute("SELECT coalesce(max(id + n), 1) - 1 FROM doc").fetchone()[0]
    full = np.memmap(vectors, dtype="<f2", mode="r").reshape(-1, DIM)
    if meta.get("format") != FORMAT or len(full) != total or not total:
        raise Problem(f"{vectors} holds {len(full):,} vectors and {path} {total:,} passages: they do not belong together")
    pick = np.sort(np.random.default_rng(0).choice(total, min(total, 50_000), replace=False))
    center, step = fit(np.asarray(full[pick], dtype=np.float32))
    db.execute("PRAGMA synchronous = NORMAL")
    db.execute("BEGIN")
    db.execute("DELETE FROM vec")
    db.execute("DROP TABLE IF EXISTS fine")
    db.execute("CREATE TABLE fine(id INTEGER PRIMARY KEY, v BLOB NOT NULL)")
    db.executemany("INSERT OR REPLACE INTO meta VALUES (?, ?)", (("center", center.tobytes()), ("step", step.tobytes()), ("fine", 1)))
    for at in range(0, total, BLOCK):
        part = np.asarray(full[at:at + BLOCK], dtype=np.float32)
        db.execute("INSERT INTO vec VALUES (?, ?, ?)", (at + 1, len(part), coarse(part, center).tobytes()))
        near = fine(part, center, step)
        db.executemany("INSERT INTO fine VALUES (?, ?)", ((at + 1 + j, near[j].tobytes()) for j in range(len(part))))
        if at % (BLOCK * 16) == 0:
            print(f"  {at:,} of {total:,} passages", file=sys.stderr)
    db.execute("COMMIT")
    db.close()
    print(f"Quantized {total:,} passages again. Run compact next: the file has grown and holds free pages.", file=sys.stderr)


def compact(path):
    """Rewrites the file table by table, so that the vectors lie together: the first search
    after a start then reads one stretch of the drive instead of the whole file."""
    with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(path))) as work:
        tmp = os.path.join(work, "compact.db")
        db = sqlite3.connect(path)
        try:
            db.execute("VACUUM INTO ?", (tmp,))
        finally:
            db.close()
        os.replace(tmp, path)


# ------------------------------------------------------------------------------ MCP

def serve_mcp():
    """Model Context Protocol server on stdin/stdout (one JSON-RPC message per line)."""
    state = {"kbs": None, "embedder": Embedder()}

    def kbs():
        if state["kbs"] is None:
            state["kbs"] = open_kbs()
        return state["kbs"]

    def tools():
        about = "; ".join(kb.describe() for kb in kbs())
        return [
            {"name": "search",
             "description": f"Look facts up in the offline knowledge base on this machine ({about}). It finds passages by "
                            "meaning, not by exact words: ask a whole question or describe the fact you need. Returns the "
                            "best passages, each with its article title, section and link. Search before answering "
                            "questions of fact, and search again with other words if the first passages miss.",
             "inputSchema": {"type": "object", "required": ["query"], "properties": {
                 "query": {"type": "string", "description": "The question, or a description of what you are looking for."},
                 "limit": {"type": "integer", "minimum": 1, "maximum": 20, "description": "How many passages to return (default 5)."}}}},
            {"name": "read",
             "description": "Read an article of the offline knowledge base by its title, as returned by search: the "
                            "passages in order, a few thousand characters at a time.",
             "inputSchema": {"type": "object", "required": ["title"], "properties": {
                 "title": {"type": "string", "description": "The exact article title."},
                 "passage": {"type": "integer", "minimum": 1, "description": "Passage to start from (default 1)."}}}},
        ]

    def call(name, a):
        if name == "search":
            return render_hits(search(kbs(), state["embedder"], str(a.get("query") or ""), a.get("limit") or 5))
        if name == "read":
            return read(kbs(), str(a.get("title") or ""), a.get("passage") or 1)
        raise Problem(f"unknown tool: {name}")

    def send(message):
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}})
            continue
        if not isinstance(msg, dict) or "method" not in msg:
            continue
        method, mid, params = msg["method"], msg.get("id"), msg.get("params")
        if mid is None:           # a notification: nothing to answer
            continue
        if params is None:
            params = {}
        elif not isinstance(params, dict):
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "invalid params"}})
            continue
        try:
            if method == "initialize":
                version = params.get("protocolVersion")
                if version not in ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"):
                    version = "2025-06-18"
                result = {"protocolVersion": version, "capabilities": {"tools": {}},
                          "serverInfo": {"name": "knowledge", "version": str(FORMAT)}}
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": tools()}
            elif method == "tools/call":
                try:
                    arguments = params.get("arguments")
                    if arguments is None:
                        arguments = {}
                    elif not isinstance(arguments, dict):
                        raise Problem("tool arguments must be an object")
                    text, failed = call(params.get("name"), arguments), False
                except (Problem, sqlite3.Error, ValueError, TypeError) as e:
                    text, failed = f"The knowledge base could not be used: {e}", True
                result = {"content": [{"type": "text", "text": text}], "isError": failed}
            else:
                send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"method not found: {method}"}})
                continue
        except Problem as e:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": str(e)}})
            continue
        send({"jsonrpc": "2.0", "id": mid, "result": result})


# ------------------------------------------------------------------------------ commands

def main():
    ap = argparse.ArgumentParser(prog="knowledge.py", description="Knowledge bases for the bundled models.")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("list")
    p.add_argument("--brief", action="store_true", help="one line: what there is to search")
    p.add_argument("--notice", action="store_true", help="source and licence of each, for licenses/README.txt")
    p = sub.add_parser("search")
    p.add_argument("-n", type=int, default=5)
    p.add_argument("--kb")
    p.add_argument("--json", action="store_true")
    p.add_argument("query", nargs="+")
    p = sub.add_parser("read")
    p.add_argument("--kb")
    p.add_argument("--passage", type=int, default=1)
    p.add_argument("title", nargs="+")
    p = sub.add_parser("build")
    p.add_argument("db")
    p.add_argument("inputs", nargs="+")
    p.add_argument("--source", help="JSON file: title, snapshot, source, license, attribution")
    p.add_argument("--limit", type=int, default=0, help="stop after about this many passages")
    p.add_argument("--coarse", action="store_true", help="store one bit per dimension only: 96 instead of 864 bytes a passage, rougher order")
    p.add_argument("--keep-vectors", metavar="FILE", help="also write the full-precision vectors to FILE (float16)")
    p.add_argument("--batch", type=int, default=int(os.environ.get("FIELDKIT_KB_BATCH") or 32), help="passages per request")
    p.add_argument("--workers", type=int, default=int(os.environ.get("FIELDKIT_KB_WORKERS") or 2), help="requests in flight")
    p = sub.add_parser("refit")
    p.add_argument("db")
    p.add_argument("vectors")
    p = sub.add_parser("compact")
    p.add_argument("db")
    sub.add_parser("mcp")
    args = ap.parse_args()

    if args.cmd == "list":
        files = kb_files()
        if args.brief:
            print("; ".join(KB(n, p).describe() for n, p in files.items()))
            return
        for name, path in files.items():
            kb = KB(name, path)
            if args.notice:
                print(f"Knowledge base: {kb.title}" + (f", as of {kb.meta['snapshot']}" if kb.meta.get("snapshot") else ""))
                print(f"  Source: {kb.meta.get('source', 'not recorded')}")
                print(f"  Licence: {kb.meta.get('license', 'not recorded')}" + (f"  ->  {kb.meta['license_url']}" if kb.meta.get("license_url") else ""))
                if kb.meta.get("attribution"):
                    print("  " + "\n  ".join(textwrap.wrap(kb.meta["attribution"], 90)))
                print(f"  File: knowledge/{name}.db\n")
                continue
            size = os.path.getsize(path)
            print(f"  {name:<16} {kb.describe()}, {kb.chunks:,} passages, "
                  + (f"{size / (1 << 30):.1f} GiB" if size >= 1 << 30 else f"{size / (1 << 20):.1f} MiB"))
            for key in ("source", "license"):
                if kb.meta.get(key):
                    print(f"  {'':<16} {key}: {kb.meta[key]}")
        if not files:
            print("  No knowledge base in this folder.")
    elif args.cmd == "search":
        hits = search(open_kbs(args.kb), Embedder(), " ".join(args.query), args.n)
        print(json.dumps(hits, ensure_ascii=False, indent=1) if args.json else render_hits(hits))
    elif args.cmd == "read":
        print(read(open_kbs(args.kb), " ".join(args.title), args.passage))
    elif args.cmd == "build":
        build(args)
    elif args.cmd == "refit":
        refit(args.db, args.vectors)
    elif args.cmd == "compact":
        compact(args.db)
    elif args.cmd == "mcp":
        serve_mcp()


if __name__ == "__main__":
    try:
        main()
    except Problem as e:
        print(f"fieldkit: {e}", file=sys.stderr)
        sys.exit(1)
    except (BrokenPipeError, KeyboardInterrupt):
        sys.exit(130)
