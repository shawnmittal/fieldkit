#!/usr/bin/env python3
"""How much does storing reduced vectors cost? A measurement, not a test.

A knowledge base keeps each embedding twice, reduced: one bit per dimension, which every search
scans, and one byte per dimension, which puts the nearest few hundred in order. This compares
what a search returns with an exact search over the vectors as the model produced them.

  1. Build with the full-precision vectors kept beside the database (2 bytes per dimension):
         FIELDKIT_KB_VECTORS=/path/vectors.f16 fieldkit kb build /path/out.db FILE...
  2. Compare, for a file of questions, one per line (through the bundle's Python; the
     embedding server is started by the launcher as for any search):
         FIELDKIT_HOME=/path/to/bundle python3 -I -B kb-recall.py OUT.db VECTORS.f16 QUESTIONS.txt    (test/kb-questions.txt is one)
     Prints how many of the exact top 1 / 5 / 10 passages the search returns.
"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.join(os.environ.get("FIELDKIT_HOME") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bundle"), "lib"))
import knowledge  # noqa: E402


def compare(db, vectors, questions):
    kb = knowledge.KB("kb", db)
    full = np.memmap(vectors, dtype="<f2", mode="r").reshape(-1, knowledge.DIM)
    if len(full) != kb.chunks:
        sys.exit(f"{vectors} holds {len(full):,} vectors, {db} {kb.chunks:,} passages: they do not belong together")
    asked = [q.strip() for q in open(questions, encoding="utf-8") if q.strip()]
    embedder = knowledge.Embedder()
    q = np.concatenate([embedder.embed([knowledge.QUERY_PREFIX + x for x in asked[i:i + 16]]) for i in range(0, len(asked), 16)])
    # Exact: cosine over every full-precision vector (they are normalized), in slices.
    best_score = np.full((len(asked), 10), -2.0, dtype=np.float32)
    best_id = np.zeros((len(asked), 10), dtype=np.int64)
    for at in range(0, len(full), 100_000):
        s = (np.asarray(full[at:at + 100_000], dtype=np.float32) @ q.T).T
        score = np.concatenate([best_score, s], axis=1)
        ident = np.concatenate([best_id, np.broadcast_to(np.arange(at, at + s.shape[1]) + 1, s.shape)], axis=1)
        top = np.argsort(-score, axis=1)[:, :10]
        best_score, best_id = np.take_along_axis(score, top, 1), np.take_along_axis(ident, top, 1)
    found = {1: 0, 5: 0, 10: 0}
    seen = 0
    for i, v in enumerate(q):
        ranked, _ = kb.rank(v, 200, knowledge.scan_threads())      # 200: what a default search looks at
        seen += int(best_id[i, 0] in ranked[:5])
        for n in found:
            found[n] += len(set(ranked[:n].tolist()) & set(best_id[i, :n].tolist()))
    print(f"{len(asked)} questions against {kb.chunks:,} passages ({'fine vectors' if kb.meta.get('fine') else 'bits only'})")
    for n in found:
        print(f"  of the exact top {n:>2}: {100 * found[n] / (n * len(asked)):5.1f} % returned in the top {n}")
    print(f"  the exact best passage is among the 5 a search returns: {100 * seen / len(asked):5.1f} %")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    try:
        compare(*sys.argv[1:])
    except knowledge.Problem as e:
        sys.exit(f"kb-recall: {e}")
