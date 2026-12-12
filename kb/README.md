# Knowledge bases

A knowledge base is one SQLite file, `knowledge/<name>.db` in the bundle: text cut into
passages, each with its embedding from EmbeddingGemma 2. The model searches it through two
tools (`knowledge_search`, `knowledge_read`); people search it with `fieldkit search`. The file
format and the search are in [`bundle/lib/knowledge.py`](../bundle/lib/knowledge.py).

The embedding is done once, when the file is built, and that is the expensive part: about
130 passages a second on one GPU (RTX 3090 Ti), about 1 a second on two CPU threads.
Searching is cheap: one question is embedded on the CPU in well under a second, and every
stored vector is compared in about 0.07 s per million passages per core.

## Building one

`fieldkit kb build` is the builder, and it is part of the bundle, so a knowledge base can be
built on any machine the bundle runs on, including an offline one with a GPU:

    fieldkit kb build NAME FILE...         # into knowledge/NAME.db of the bundle
    fieldkit kb build /fast/disk/name.db --source source.json DIR...
    fieldkit kb compact /fast/disk/name.db    # optional: lays the vectors out in one stretch

Input is text: `.txt` and `.md` files (one document each, Markdown headings become passage
headings), or `.jsonl` / `.jsonl.gz` with one document per line, either
`{"title": ..., "text": ...}` or, already cut into passages of at most 2000 characters,
`{"title": ..., "ref": ..., "chunks": [[heading, text], ...]}`. Directories are read in
sorted order. `--source` names a JSON file with `title`, `snapshot`, `source`, `license`,
`license_url` and `attribution`; they end up in the file and in `licenses/README.txt`.

A build can be stopped (Ctrl-C) and continued by running the same command again; running it
with more files adds to the knowledge base. It uses the GPU when there is one
(`--cpu` forces the CPU, `FIELDKIT_GPU=N` picks one).

A passage costs about 1.3 kB in the file: some 450 bytes of compressed text, 96 bytes of
coarse vector (one bit per dimension, scanned by every search) and 768 bytes of fine vector
(one byte per dimension, used to order the nearest 200). `--coarse` leaves the fine vectors
out: a third of the size, and results come in a visibly rougher order (see `test/kb-recall.py`,
which measures it; `FIELDKIT_KB_VECTORS=file` makes a build keep the original vectors for that,
and `knowledge.py refit` quantizes a file again from them).

    FIELDKIT_EMBED_PARALLEL  texts embedded side by side on the GPU (default 2, about 1 GB of
                             GPU memory; 1 takes 0.7 GB and is nearly as fast)
    FIELDKIT_KB_WORKERS      requests in flight (default: as many as there are slots, at least 2)
    FIELDKIT_KB_BATCH        passages per request (default 32)

One embedding server is one stream of work: it does not get faster on a bigger GPU. A corpus
of tens of millions of passages wants several builders at once, one per GPU or several per
GPU, each writing its own file; `fieldkit search` and the model's tools search every file in
`knowledge/` together.

The embedding model is recorded in the file (size and sha256). A knowledge base built with
another embedding model, or another quantization of this one, is refused.

## Wikipedia

`kb/wikipedia.py` turns the Wikimedia Foundation's structured snapshot of English Wikipedia
(`wikimedia/structured-wikipedia` on Hugging Face, pinned by revision and by the checksums
in `structured-wikipedia.sha256`; CC BY-SA 4.0) into passages. It needs `pyarrow` and
`numpy` in a virtualenv of its own and the QRank table (`qrank.csv.gz` from
https://qrank.toolforge.org/, CC0), which ranks articles by how much they are read.

    python -m venv work/kb-venv && work/kb-venv/bin/pip install pyarrow numpy
    mkdir -p cache/kb/qrank && curl -L -o cache/kb/qrank/qrank.csv.gz https://qrank.toolforge.org/download/qrank.csv.gz

    work/kb-venv/bin/python -I kb/wikipedia.py --out work/kb/wikipedia --tiers 0 --jobs 5

downloads the 86 files (37 GB, kept in `cache/kb/structured-wikipedia`) and writes
`work/kb/wikipedia/tier-0/*.jsonl.gz` and `source.json`. Tiers order the articles by QRank
position: tier 0 is the 100,000 most-read subjects, tier 1 the next 200,000, and so on to
tier 5 (see the script). Without `--tiers` everything is written, each tier in its own
directory, so that tiers can be added to a knowledge base later, best-known first.

Then, on a machine with a GPU and a copy of the bundle (any profile; the `tiny` build is
enough, it has the same runtimes and embedding model):

    fieldkit kb build /path/wikipedia.db --source work/kb/wikipedia/source.json work/kb/wikipedia/tier-0
    fieldkit kb compact /path/wikipedia.db

and back here:

    mkdir -p work/knowledge/release && cp /path/wikipedia.db work/knowledge/release/
    scripts/build.sh            # picks up work/knowledge/release/*.db

The snapshot repeats many articles in several revisions (four in ten rows among the
best-known subjects); the script keeps the newest revision of each.

What a passage is: the article's lead, its infobox as "Name: value" lines, then each section,
packed to about 1200 characters at paragraph and sentence boundaries, with the section
heading kept beside it. References, external links, "See also" and similar sections are left
out, and so are tables unless `--tables` is given. Disambiguation pages are skipped.
