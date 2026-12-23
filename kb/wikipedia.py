#!/usr/bin/env python3
"""English Wikipedia -> passages, ready for "fieldkit kb build".

Source: the Wikimedia Foundation's own "structured contents" snapshot on Hugging Face
(wikimedia/structured-wikipedia, pinned by revision below). It is parsed from the rendered
pages, so text that comes out of templates (dates, figures, units, infoboxes) is there, and
there is no wiki markup left to clean up.

    kb/wikipedia.py --shards 0-85 --out work/kb/wikipedia          # everything (37 GB to download)
    kb/wikipedia.py --out work/kb/wikipedia --tiers 0 --jobs 6     # only the best-known articles (see below)
    kb/wikipedia.py --shards 40 --out work/kb/sample --top 300     # the 300 best-known articles of one shard

Output, under --out:
    tier-N/enwiki-SSS.jsonl.gz   one article per line: {"title", "ref", "chunks": [[heading, text], ...]}
    source.json                  what the knowledge base says about its origin and licence
    stats.json                   articles, passages and characters per tier

Tiers order the articles by how much they are read (QRank: page views summed over all
Wikimedia projects, CC0). Building tier 0 first, then 1, ... means an embedding run that is
stopped early still holds the best-known part of the encyclopedia.
    tier 0: QRank position below 100,000     3: below 3,000,000
         1: below 300,000                    4: below 10,000,000
         2: below 1,000,000                  5: the rest

The snapshot holds many articles more than once, in several revisions (an article edited
500 times in the days of the snapshot is there 500 times; of the rows of the best-known
100,000 subjects, four in ten are such repeats). Only the newest revision of each article
among the files given with --shards is written.

Runs on one core and a few hundred MB of memory (plus about 600 MB for the QRank table).
Needs pyarrow and numpy (a build-time virtualenv; not the bundle's Python).
"""
import argparse
import gzip
import hashlib
import json
import os
import re
import sys
import urllib.request

REPO = "wikimedia/structured-wikipedia"
REVISION = "417c267bb457fa645c22eb3b5c77764963194c70"
SNAPSHOT = "2026-05-13"          # "Dataset extracted" on the dataset card
SHARDS = 86
TIER_LIMITS = (100_000, 300_000, 1_000_000, 3_000_000, 10_000_000)

TARGET = 1200     # a passage is closed once it holds this many characters
MAXIMUM = 2000    # and never holds more than this
SKIP_SECTIONS = {
    "references", "external links", "see also", "notes", "further reading", "bibliography",
    "citations", "sources", "footnotes", "works cited", "explanatory notes", "notes and references",
    "references and notes", "general references", "general and cited references", "literature",
    "general sources", "cited sources", "secondary sources", "primary sources", "gallery",
}
SKIP_DESCRIPTIONS = ("topics referred to by the same term", "index of articles associated with the same name",
                     "index of chemical compounds with the same", "wikimedia disambiguation page")
SENTENCE_END = re.compile(r"(?<=[.!?])\s+(?=[A-Z0-9\"'(\[])")
SPACES = re.compile(r"[ \t ]+")


def clean(text):
    return SPACES.sub(" ", text.replace("\r", "")).strip() if text else ""


def split_long(text, limit=MAXIMUM, target=TARGET):
    """Pieces of at most `limit` characters, cut at line ends, else sentence ends, else spaces."""
    if len(text) <= limit:
        return [text]
    units = []
    for line in text.split("\n"):
        if len(line) <= target:
            units.append((line, "\n"))
            continue
        for sentence in SENTENCE_END.split(line):
            while len(sentence) > limit:
                cut = sentence.rfind(" ", 0, limit)
                cut = cut if cut > limit // 2 else limit
                units.append((sentence[:cut], " "))
                sentence = sentence[cut:].lstrip()
            units.append((sentence, " "))
        units[-1] = (units[-1][0], "\n")
    pieces, cur = [], ""
    for unit, sep in units:
        if cur and len(cur) + len(unit) > target:
            pieces.append(cur.strip())
            cur = ""
        cur += unit + sep
    if cur.strip():
        pieces.append(cur.strip())
    return pieces


def list_lines(node, depth=0, numbered=False):
    lines, n = [], 0
    for item in node.get("has_parts") or []:
        kind = item.get("type")
        if kind in ("list", "ordered_list", "definition_list"):
            lines += list_lines(item, depth + 1, kind == "ordered_list")
            continue
        value = clean(item.get("value"))
        if value:
            n += 1
            if kind == "definition_term":
                lines.append("  " * depth + value + ":")
            else:
                lines.append("  " * depth + (f"{n}. " if numbered else "- ") + value)
        if item.get("has_parts"):
            lines += list_lines(item, depth + 1)
    return lines


def table_text(table, limit=3000):
    lines = []
    for row in (table.get("headers") or []) + (table.get("rows") or []):
        cells = [clean(c.get("value")) for c in row]
        if any(cells):
            lines.append(" | ".join(cells))
        if sum(map(len, lines)) > limit:
            lines.append("...")
            break
    return "\n".join(lines)


def section_blocks(node, path, tables, out):
    """Appends (heading, text) blocks for one section and the sections inside it."""
    name = clean(node.get("name"))
    if name.lower() in SKIP_SECTIONS:
        return
    here = path if name in ("", "Abstract") else (path + [name])
    heading = " › ".join(here)
    for part in node.get("has_parts") or []:
        kind = part.get("type")
        if kind == "section":
            section_blocks(part, here, tables, out)
        elif kind == "paragraph":
            text = clean(part.get("value"))
            if text:
                out.append((heading, text))
        elif kind in ("list", "ordered_list", "definition_list"):
            lines = list_lines(part, 0, kind == "ordered_list")
            if lines:
                out.append((heading, "\n".join(lines)))
        elif kind == "table" and tables is not None:
            for ref in part.get("table_references") or []:
                table = tables.get(ref.get("identifier"))
                if table:
                    text = table_text(table)
                    if text:
                        out.append((heading, text))


def infobox_blocks(infoboxes, out):
    for box in infoboxes:
        lines = []

        def fields(node, label=""):
            for part in node.get("has_parts") or []:
                kind = part.get("type")
                if kind == "field":
                    name, value = clean(part.get("name")), clean(part.get("value")).replace("\n", "; ")
                    if name and value:
                        lines.append(f"{name}: {value}")
                elif kind == "section":
                    fields(part)

        fields(box)
        if lines:
            out.append(("Infobox", "\n".join(dict.fromkeys(lines))))   # some boxes repeat a field


def pack(blocks):
    """(heading, text) blocks -> passages [heading, text]: neighbours are joined up to TARGET
    characters, long blocks are cut, and a heading that changes inside a passage is written
    into the text."""
    chunks, cur_heading, cur = [], None, ""

    def close():
        nonlocal cur, cur_heading
        if cur.strip():
            chunks.append([cur_heading or "", cur.strip()])
        cur, cur_heading = "", None

    for heading, text in blocks:
        for piece in split_long(text):
            if cur and (len(cur) + len(piece) + 2 > MAXIMUM or (len(cur) >= TARGET // 4 and len(cur) + len(piece) > TARGET)):
                close()
            if not cur:
                cur_heading, last = heading, heading
                cur = piece
            else:
                cur += "\n" + (f"[{heading}] " if heading != last and heading else "") + piece
                last = heading
    close()
    # A short tail reads better attached to the passage before it.
    if len(chunks) > 1 and len(chunks[-1][1]) < 200:
        extra = "\n" + (f"[{chunks[-1][0]}] " if chunks[-1][0] != chunks[-2][0] and chunks[-1][0] else "") + chunks[-1][1]
        if len(chunks[-2][1]) + len(extra) <= MAXIMUM:
            chunks.pop()
            chunks[-1][1] += extra
    return chunks


def article(row, with_tables):
    description = clean(row.get("description"))
    if description.lower().startswith(SKIP_DESCRIPTIONS):
        return None
    blocks = []
    if description:
        blocks.append(("", description[:1].upper() + description[1:] + "."))
    sections = json.loads(row["sections"]) if row.get("sections") else []
    tables = None
    if with_tables and row.get("tables"):
        tables = {t.get("identifier"): t for t in json.loads(row["tables"])}
    lead = [s for s in sections if s.get("name") == "Abstract"]
    rest = [s for s in sections if s.get("name") != "Abstract"]
    for s in lead:
        section_blocks(s, [], tables, blocks)
    if not lead and row.get("abstract"):
        blocks.append(("", clean(row["abstract"])))
    if row.get("infoboxes"):
        infobox_blocks(json.loads(row["infoboxes"]), blocks)
    for s in rest:
        section_blocks(s, [], tables, blocks)
    chunks = pack(blocks)
    if not chunks or sum(len(c[1]) for c in chunks) < 80:
        return None
    return {"title": row["name"], "ref": row.get("url") or "", "chunks": chunks}


def load_qrank(path):
    """QRank position (0 = most read) for a Wikidata id; the file is sorted by rank."""
    import numpy as np
    ids = np.zeros(40_000_000, dtype=np.int64)
    n = 0
    with gzip.open(path, "rt") as f:
        next(f)
        for line in f:
            q = line.split(",", 1)[0]
            if q[:1] == "Q" and q[1:].isdigit():
                if n == len(ids):
                    ids = np.resize(ids, len(ids) * 2)
                ids[n] = int(q[1:])
                n += 1
    ids = ids[:n]
    order = np.argsort(ids, kind="stable")
    return ids[order], order


def position(qrank, qid):
    import numpy as np
    if not qid or qid[:1] != "Q" or not qid[1:].isdigit():
        return 1 << 40
    ids, order = qrank
    i = int(np.searchsorted(ids, int(qid[1:])))
    return int(order[i]) if i < len(ids) and ids[i] == int(qid[1:]) else 1 << 40


def tier_of(pos):
    for t, limit in enumerate(TIER_LIMITS):
        if pos < limit:
            return t
    return len(TIER_LIMITS)


def fetch(shard, cache, pins):
    name = f"enwiki_namespace_0_{shard}.parquet"
    path = os.path.join(cache, name)
    want = pins.get(name)
    if not os.path.exists(path):
        url = f"https://huggingface.co/datasets/{REPO}/resolve/{REVISION}/enwiki/data/{name}"
        print(f">> {name}", file=sys.stderr)
        with urllib.request.urlopen(url) as r, open(path + ".part", "wb") as f:
            while True:
                block = r.read(1 << 22)
                if not block:
                    break
                f.write(block)
        os.rename(path + ".part", path)
    if want:
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for block in iter(lambda: f.read(1 << 22), b""):
                h.update(block)
        if h.hexdigest() != want:
            sys.exit(f"{path}: checksum mismatch (expected {want}); delete it and run again")
    return path


def newest_rows(paths):
    """For every article, which row holds its newest revision: {page id: shard * 10**7 + row}.
    paths: {shard: file}. Reads two columns of numbers, a second or two per file."""
    import numpy as np
    import pyarrow as pa
    import pyarrow.compute as pc
    import pyarrow.parquet as pq
    pages, revs, where = [], [], []
    for shard, path in sorted(paths.items()):
        pf = pq.ParquetFile(path)
        page = pf.read(columns=["identifier"]).column(0)
        rev = pf.read(columns=["version.identifier"]).column(0)
        if pa.types.is_struct(rev.type):                         # the struct, holding the one field asked for
            rev = pc.struct_field(rev, "identifier")
        pages.append(pc.fill_null(page, -1).to_numpy())
        revs.append(pc.fill_null(rev, 0).to_numpy())
        where.append(shard * 10**7 + np.arange(len(page), dtype=np.int64))
    pages, revs, where = np.concatenate(pages), np.concatenate(revs), np.concatenate(where)
    order = np.lexsort((-where, revs, pages))        # per page: oldest revision first; of equal ones, the first row last
    pages, where = pages[order], where[order]
    last = np.r_[pages[1:] != pages[:-1], True]
    print(f"{len(pages):,} rows, {int(last.sum()):,} articles", file=sys.stderr)
    return dict(zip(pages[last].tolist(), where[last].tolist()))


def parse_shards(spec):
    out = []
    for part in spec.split(","):
        a, _, b = part.partition("-")
        out += range(int(a), int(b or a) + 1)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--shards", default=f"0-{SHARDS - 1}", help="which of the 86 files, e.g. 0-85 or 3,40")
    ap.add_argument("--out", required=True)
    ap.add_argument("--cache", default="cache/kb/structured-wikipedia")
    ap.add_argument("--qrank", default="cache/kb/qrank/qrank.csv.gz")
    ap.add_argument("--pins", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "structured-wikipedia.sha256"))
    ap.add_argument("--tables", action="store_true", help="also turn tables into passages (much more text)")
    ap.add_argument("--top", type=int, default=0, help="keep only the N best-known articles of each shard (for samples)")
    ap.add_argument("--tiers", default="", help="write only these tiers, e.g. 0 or 0,1 (the other articles are skipped unread)")
    ap.add_argument("--jobs", type=int, default=1, help="download this many files at a time, before converting")
    ap.add_argument("--fetch-only", action="store_true", help="download and verify the files, convert nothing")
    ap.add_argument("--discard", action="store_true", help="delete each downloaded file once it is converted")
    args = ap.parse_args()

    import pyarrow.parquet as pq
    pins = {}
    if os.path.exists(args.pins):
        for line in open(args.pins):
            sha, name = line.split()
            pins[name] = sha
    os.makedirs(args.cache, exist_ok=True)
    os.makedirs(args.out, exist_ok=True)
    tiers = {int(t) for t in args.tiers.split(",") if t.strip()}
    if args.jobs > 1 or args.fetch_only:
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max(1, args.jobs)) as pool:
            list(pool.map(lambda shard: fetch(shard, args.cache, pins), parse_shards(args.shards)))
        if args.fetch_only:
            return
    paths = {shard: fetch(shard, args.cache, pins) for shard in parse_shards(args.shards)}
    newest = newest_rows(paths)
    qrank = load_qrank(args.qrank)
    stats_path = os.path.join(args.out, "stats.json")
    stats = json.load(open(stats_path)) if os.path.exists(stats_path) else {"shards": {}}
    columns = ["identifier", "name", "url", "description", "abstract", "infoboxes", "sections", "main_entity"] + (["tables"] if args.tables else [])

    for shard, path in paths.items():
        if str(shard) in stats["shards"]:
            continue
        row_no = shard * 10**7
        per_tier = {}      # tier -> [articles, passages, characters]
        docs = []
        outs = {}
        pf = pq.ParquetFile(path)
        for g in range(pf.metadata.num_row_groups):
            table = pf.read_row_group(g, columns=columns)
            # Decide from the ids alone, and turn only the wanted rows into Python objects:
            # the newest revision of an article, and, with --tiers, a subject of those tiers.
            keep = [newest.get(page) == row_no + i for i, page in enumerate(table.column("identifier").to_pylist())]
            row_no += len(keep)
            if tiers:
                ids = [(e or {}).get("identifier") for e in table.column("main_entity").to_pylist()]
                keep = [k and tier_of(position(qrank, i)) in tiers for k, i in zip(keep, ids)]
            for row in table.filter(keep).to_pylist():
                doc = article(row, args.tables)
                if doc is None:
                    continue
                pos = position(qrank, (row.get("main_entity") or {}).get("identifier"))
                if args.top:
                    docs.append((pos, doc))
                    continue
                tier = tier_of(pos)
                if tier not in outs:
                    os.makedirs(os.path.join(args.out, f"tier-{tier}"), exist_ok=True)
                    outs[tier] = gzip.open(os.path.join(args.out, f"tier-{tier}", f"enwiki-{shard:03d}.jsonl.gz.part"), "wt", compresslevel=6)
                outs[tier].write(json.dumps(doc, ensure_ascii=False, separators=(",", ":")) + "\n")
                s = per_tier.setdefault(tier, [0, 0, 0])
                s[0] += 1; s[1] += len(doc["chunks"]); s[2] += sum(len(c[1]) for c in doc["chunks"])
        if args.top:
            docs.sort(key=lambda d: d[0])
            os.makedirs(os.path.join(args.out, "tier-0"), exist_ok=True)
            outs[0] = gzip.open(os.path.join(args.out, "tier-0", f"enwiki-{shard:03d}.jsonl.gz.part"), "wt")
            for pos, doc in docs[:args.top]:
                outs[0].write(json.dumps(doc, ensure_ascii=False, separators=(",", ":")) + "\n")
                s = per_tier.setdefault(0, [0, 0, 0])
                s[0] += 1; s[1] += len(doc["chunks"]); s[2] += sum(len(c[1]) for c in doc["chunks"])
        for f in outs.values():
            f.close()
            os.rename(f.name, f.name[:-5])
        stats["shards"][str(shard)] = per_tier
        with open(stats_path + ".tmp", "w") as f:
            json.dump(stats, f)
        os.replace(stats_path + ".tmp", stats_path)
        print(f"shard {shard}: " + ", ".join(f"tier {t}: {s[0]} articles, {s[1]} passages" for t, s in sorted(per_tier.items())), file=sys.stderr)
        if args.discard:
            os.remove(path)

    total = {}
    for per_tier in stats["shards"].values():
        for t, s in per_tier.items():
            a = total.setdefault(str(t), [0, 0, 0])
            for i in range(3):
                a[i] += s[i]
    stats["total"] = total
    with open(stats_path + ".tmp", "w") as f:
        json.dump(stats, f, indent=1)
    os.replace(stats_path + ".tmp", stats_path)
    with open(os.path.join(args.out, "source.json"), "w") as f:
        json.dump({
            "title": "English Wikipedia",
            "snapshot": SNAPSHOT,
            "source": f"https://huggingface.co/datasets/{REPO} (revision {REVISION[:12]}), Wikimedia Enterprise structured contents",
            "license": "CC BY-SA 4.0",
            "license_url": "https://creativecommons.org/licenses/by-sa/4.0/",
            "attribution": "Text from English Wikipedia, by Wikipedia contributors, under the Creative Commons "
                           "Attribution-ShareAlike 4.0 licence. Each passage links to its article; the article's "
                           "history page lists its authors. Passages are excerpts and may have been shortened.",
            "cite": "Wikipedia",
        }, f, indent=1)
    for t, s in sorted(total.items()):
        print(f"tier {t}: {s[0]:,} articles, {s[1]:,} passages, {s[2] / 1e9:.2f} GB of text")


if __name__ == "__main__":
    main()
