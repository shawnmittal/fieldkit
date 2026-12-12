# Fieldkit: design and handoff (2026-12-10)

Read this first, then README.md (developer view) and bundle/README.txt (end-user manual).

## What this is
One folder that runs language models offline, with a terminal assistant, on any x86_64 Linux
host (bare metal or VM) and on Macs with Apple silicon, without installing anything, without
root, without network.

Requirements as given by the owner:
- Self-contained application for a bare-metal or VM host; must NOT install on the host.
- CLI front end (OpenCode was chosen), not a web UI.
- Gemma 4 26B-A4B, quantized (QAT q4_0); later "add the new Inkling model" = Inkling 2 Mini.
- Must run on NVIDIA H100, H200, B200, B300 GPUs and on CPU.
- Documents can be given to the model as context.
- (2026-12-11) Grounding: "coupled to a pre vectorized SQLite db", embedding model
  EmbeddingGemma 2, initial content English Wikipedia, "only the top tier".
- (2026-12-11) Renamed from "Gemma Portable" to Fieldkit: it serves more than one model.
- (2026-12-11) "Add B300, RTX 3090 and Apple silicon support", then: "have the user preselect
  models to use and just provide recommendations. That simplifies the logic." So: a catalogue
  of models of several sizes, chosen at build time and by the user at run time; the launcher
  says how each fits the machine and recommends one, and never switches by itself.
- (Originally: fit a 64 GB USB drive. The folder is 54.2 GB with four models, the knowledge
  base and the macOS programs; 37.3 GB at the 2026-12-10 handoff.)
An earlier Kubernetes/Zarf + AnythingLLM variant was dropped; do not revive it unless asked.

## What is on this drive
(The copy made on 2026-12-10: before the knowledge base existed, and under the project's first
name, "Gemma Portable", with the command `gemma` and settings `GEMMA_...`. It was renamed
Fieldkit on 2026-12-11 because it serves more than one model. A drive written after that
carries the 54.2 GB folder `fieldkit/` with `knowledge/` and the macOS programs in it.)
- `gemma-portable/`       the deliverable (two models, 37.3 GB, 6,084 files). Run `gemma-portable/gemma`.
- `gemma-portable-src/`   this repository's working tree (source, tests, this document), plus
                          `cache/` (pinned tools, 247 MB) and `test-results/`.
- `gemma-portable-src.tar.gz`  the same tree with file permissions and git history intact.
  The drive is exFAT, which drops execute bits and symlinks: work from the tarball
  (`tar xzf` onto a Linux filesystem), not from the loose copy.
Git state: one commit (`d149b0e`, Gemma only). Everything after it (Inkling, multi-model
launcher, host-check, AWS scripts, this file) is UNCOMMITTED in the working tree. No remote.

## Architecture (bundle/)
- `fieldkit`  one bash launcher (bash builtins + coreutils only; health checks via /dev/tcp).
  Commands: (chat) | ask | add | search | kb | models | use | serve | status | stop | doctor |
  verify | help. Settings: -m NAME / FIELDKIT_MODEL, FIELDKIT_THINK, FIELDKIT_ACCEL
  (cpu|gpu|cuda12|cuda13|metal), FIELDKIT_GPU, FIELDKIT_CTX, FIELDKIT_THREADS, FIELDKIT_VISION,
  FIELDKIT_STATE, FIELDKIT_KNOWLEDGE, FIELDKIT_NVIDIA_LIBDIR. It must stay within bash 3.2 and
  the commands GNU and BSD share (a Mac runs it with /bin/bash 3.2); `OS=linux|macos` is
  decided at the top and the few differences sit in small functions (fsize, ncpu, mem_gb,
  runtime_cmd, probe_accel, detach_cmd).
- `runtime/{cpu,cuda12,cuda13}`  llama.cpp b13119 `llama-server`, each with its own glibc and
  loader, started as `ld-linux-x86-64.so.2 --library-path runtime/<rt> llama-server`, so the
  host C library does not matter. cuda12 needs driver >= 570, cuda13 >= 580 (B300 needs cuda13).
- Only the NVIDIA user-space driver comes from the host (libcuda, libnvidia-*): the launcher
  finds it and adds a directory of links to the library path (in the bundle, or under
  /run/user or /tmp on exFAT/NTFS, removed afterwards; `GPU_LIBS_MINE` tracks ownership).
- `runtime/metal` + `macos/{opencode,bin/rg,python/}`  the same programs for macOS on Apple
  silicon: upstream release builds (llama.cpp b13120 with Metal; b13119 has no macOS release),
  repacked on Linux, never run there. macOS 14+ (the Python wheels set that).
- Accelerator choice at start (`probe_accel`): probe with `--list-devices`, take the GPU with
  most free memory (a Mac has one, Metal). `pick_accel`: if the model does not fit it at all,
  fall back to CPU and say so.
- Model choice is the user's: `-m`, FIELDKIT_MODEL, or `fieldkit use NAME` (kept in
  `state/model`). `model_fit` compares the free GPU memory with the model's measured
  `gpu_full_mib` / `gpu_min_mib` (model.conf): full | short | part | no. `fieldkit models`,
  `doctor` and the start of a session print that and `recommend` (highest `rank` that fits).
  "short" starts llama-server with `--fit on --fit-ctx 32768` instead of an explicit context,
  so llama.cpp sizes the context to the free memory; the launcher reads it back from /props.
- `models/<id>/{model.gguf,mmproj.gguf,model.conf}`. Catalogue (models/models.tsv):
  `gemma-4-26b` (default), `inkling-2-mini`, `gemma-4-12b`, `gemma-4-e4b` in the deliverable;
  `gemma-4-e2b` for the test build; two toy models for the tiny build.
  One llama-server per model in use (`state/run/server-<id>`, `state/logs/server-<id>.log`),
  127.0.0.1, random port and key, stops when the last session ends.
- `opencode/`  OpenCode 2.4.6 `--standalone`; config, data, cache, temp all redirected into
  `state/`; updates, model catalogue, web tools, sharing off. Always sees model key
  `local/model`, so a conversation can be continued on the other model (`-m other -c`).
- `python/` + `lib/ingest.py`  CPython 3.13.18 + markitdown + pypdfium2: `fieldkit add` turns
  PDF/DOCX/XLSX/PPTX/HTML/EPUB/MSG into Markdown under ./docs with docs/INDEX.md; scanned
  pages and images are transcribed by the model's vision. Retrieval is keyword search + read
  by the assistant, no embedding index.
- No symlinks, no case clashes (exFAT/NTFS safe). `MANIFEST.sha256` + `fieldkit verify`.
- Reasoning: Gemma on/off; Inkling takes effort levels (minimal..max) through its chat template.
  Defaults: GPU ctx 131072 + thinking on; CPU ctx 32768 + thinking off.

## Knowledge base (added 2026-12-11; details in README.md and kb/README.md)
- `knowledge/<name>.db`  one SQLite file per knowledge base, written and read by
  `lib/knowledge.py` (standard library + NumPy, on the bundled Python). Tables: `doc` (article:
  title, link, passages as deflate-compressed JSON with a dictionary stored in the file),
  `vec` (coarse embeddings: one BIT per dimension, 96 bytes a passage, blocks of 8192), `fine`
  (one signed BYTE per dimension, 768 bytes a passage), `meta` (incl. the `center` and `step`
  the two were reduced with), `source` (resume state). No SQLite extension, no vector index: a
  search is a NumPy Hamming scan over all bit vectors, then the nearest 200 are put in order
  with the byte vectors. Bits alone were measured and order results badly (see README.md).
- `knowledge/embed.gguf`  EmbeddingGemma 2 Q8_0 (0.3 GB), served by the bundle's llama.cpp as a
  second `llama-server` (`state/run/server-_embed`): started on first search, CPU only for
  questions, stopped when the last session ends. `fieldkit kb build` starts it on the GPU.
- The model reaches it through two MCP tools, `knowledge_search` and `knowledge_read`
  (`knowledge.py mcp`, stdio). The launcher adds the MCP server, an allow rule for the tools and
  `config/AGENTS.knowledge.md` to each session when a knowledge base is present
  (`FIELDKIT_KNOWLEDGE=off` leaves them out). People use `fieldkit search "..."` and `fieldkit kb`.
- Content shipped: `knowledge/wikipedia.db`, 2.64 GB: English Wikipedia, snapshot of 2026-05-13
  (`wikimedia/structured-wikipedia`, CC BY-SA 4.0), top tier only = the 100,000 most-read
  subjects by QRank: 96,060 articles, 2,002,047 passages. Embedded on 2026-12-11 on one RTX
  3090 Ti in 4.1 hours (135 passages a second). sha256 `ec22dde8cede…c920`. It is in
  `work/knowledge/release/` on the build machine and is NOT on the USB copy of 2026-12-10;
  rebuilding it needs the 37 GB snapshot (kb/README.md) and a GPU for some hours. Further
  tiers can be added to the same file later with the same command.
- `fieldkit kb build NAME FILE...` (in the bundle, works offline) makes or extends a knowledge
  base from .jsonl/.md/.txt; resumable. `kb/wikipedia.py` (build-time, needs pyarrow) turns the
  Wikimedia structured snapshot into passages, ordered into tiers by readership (QRank).
- Why not sqlite-vec, why bits plus bytes: measured, see README.md "Knowledge base" and
  `test/kb-recall.py`.

## Build (needs Docker, curl; network unless caches are present)
`scripts/build.sh [release|test|tiny]` -> `dist/fieldkit[-test|-tiny]`. Everything is
pinned (versions.env, models/models.tsv, python.lock, python-macos.lock). `MODELS="id ..."`
chooses the models, `MACOS=0` leaves the macOS programs out. `cache/` on this drive holds the
tools; the model files are NOT in the source copy (33 GB): they are the `model.gguf` /
`mmproj.gguf` files inside the deliverable, and `MODEL_CACHE=/path` points the build at a
model cache (see scripts/fetch-models.sh for the layout it expects). `tiny` builds two toy
models (Qwen2.5 0.5B, SmolLM2 360M) to test plumbing on a small machine.
Adding a model = rows in models/models.tsv + models/<id>.conf + a build-profile entry.
Knowledge bases are NOT built by build.sh (hours of GPU time): it copies
`work/knowledge/<profile>/*.db` into the folder. `test` and `tiny` make a 15-passage sample.

## Tests
- `test/matrix.sh`  bundle inside 7 distro containers (Rocky 8/9, Ubuntu 20.04/24.04, Debian 12,
  openSUSE 15.6, Fedora 43), no network, read-only root, noexec /tmp, unprivileged user.
- `test/exfat.sh`   same from an exFAT image.   `test/gpu-check.sh <bundle> [model]`  proves
  the server is really on the GPU (must appear in nvidia-smi).
- `test/bash32.sh`  the matrix test with bash 3.2 as `bash`.  `test/macos-sim.sh`  the
  launcher's macOS paths on Linux with stand-ins (NOT a test of the macOS programs).
  `test/gpu-memory.sh <bundle>`  measures the gpu_*_mib figures for models/<id>.conf.
- `test/host-check.sh <bundle> [results]`  THE script to run on a real target host (Linux or
  Mac; `KEEP=1` holds the model loaded between steps, `RUNTIMES=cuda13` limits the GPU proof): verify,
  per model GPU check with each CUDA runtime the driver allows, documents + vision + answer
  from documents, reasoning levels, speed, peak memory, both models at once, conversation
  continued on the other model, nothing left behind. Ends with `HOST RESULT ok|failed`.
  `FIELDKIT_ACCEL=cpu` forces CPU; `MODELS="id"` limits it.
- `test/aws/`  launch helpers used for the cloud runs (env.sh, sg.sh, launch.sh, gpu-try.sh,
  gpu-run.sh). They need an AWS profile; nothing in them is needed at the lab.

## Test status
Passed:
- Toy models: 7-distro matrix, exFAT, read-only bundle (all three again on 2026-12-11 with the
  knowledge checks), two sessions, two model servers at once, TUI, both CUDA runtimes on an
  RTX 3090 Ti (driver 595).
- Knowledge base, 2026-12-11, toy models and a stand-in model server (`test/fake-llm.py`):
  `fieldkit kb`, `fieldkit search` (text and --json), the MCP server by pipe, OpenCode offering the
  two tools and running `knowledge_search` without a prompt, the answer carrying the passage,
  the embedding server starting on first use and stopping with the last session, a build
  interrupted and resumed, `--coarse`, two knowledge bases searched together, a GPU build
  (cuda13, RTX 3090 Ti). On the full Wikipedia file: recall against exact search 97 % (top 1)
  and 99 % (top 5, top 10), the exact best passage always in the five returned; scan 0.03-0.15 s.
- 2026-12-10, FIRST RUN OF THE REAL MODELS, CPU only: AWS c7i.8xlarge (Xeon 8488C, 32 threads,
  61 GiB RAM), Rocky Linux 10.3, SELinux enforcing, outbound network cut. Log and details:
  `test-results/cpu-rocky10/` (host-check-cpu.log).
  - verify ok; doctor Ready; every document check passed for both models, including scanned
    PDF and image read by vision and the answer taken from a document; nothing left behind.
  - Gemma 4 26B: first answer 31 s including load; bat-and-ball right with thinking off
    (39 s) and on (48 s). Main request, from the server log: first turn reads OpenCode's
    ~3,500-token instructions at ~162 tokens/s (time to first token ~22 s), later turns
    1-2 s; writes at 16-26 tokens/s (39-62 ms per token).
  - Inkling 2 Mini: first answer 100 s including load; right with think=off (120 s) and low
    (116 s). First turn reads ~4,150 tokens at 44-49 tokens/s (time to first token 84-94 s),
    later turns 2-8 s; writes at 8-14 tokens/s (69-120 ms per token).
  - host-check's own "wrote N tokens at X tokens/s" lines are lower than these because they
    blend in OpenCode's title request, which runs on the second slot at the same time.
  - Inkling also right with think=on (127 s) and max (123 s).
  - Peak model-server memory about 31-32 GiB resident in each section, but each section also
    loads the other model briefly, so this is NOT yet a per-model figure. Both models loaded
    at once: 52.3 GiB resident peak, both answered.
  - A conversation started on Gemma was continued on Inkling (`-m inkling -c`): passed.
  - Whole run: HOST RESULT ok. (The copy of this file and of the log on the USB drive was
    taken a few minutes before the run ended and says it was cut short; it was not.)
- 2026-12-11, REAL MODELS ON A GPU: RTX 3090 Ti (24 GB), driver 595.71, CUDA 13 runtime, Rocky
  9.7, SELinux enforcing. Logs: `work/airig-results/3090ti/`.
  - Gemma 4 26B-A4B, full context (2 x 131,072): every check of host-check passed (documents,
    scanned PDF and image by vision, answer from a document, knowledge base searched as a tool
    and answered from, reasoning off/on). Reads at 2,300-3,700 tokens/s, writes at 110-164
    tokens/s. Peak GPU memory 21,704 MiB. Asked a Wikipedia fact without being told to look it
    up, it called `knowledge_search` and cited the article.
  - Inkling 2 Mini: does not fit with its full context (would take about 26.6 GB), so it was
    started with `--fit`: 77,824 tokens per conversation, peak 23,472 MiB; every check
    passed, all four reasoning levels right. Reads at 1,250-1,550 tokens/s, writes at 31-57.
  - The only two FAIL lines in those logs are artefacts of the hand-made test folder (no
    MANIFEST; the sample and the Wikipedia knowledge base in one folder), not of the bundle.
  - Gemma 4 12B, E4B, E2B: loaded at four context sizes for the memory figures; not put
    through host-check.
  - Model loads took about 4 minutes each there because the files sat on a slow SATA SSD.
- 2026-12-11, toy models, after all of the above: 7-distro matrix, read-only, exFAT, the
  bash 3.2 run and the macOS simulation.
NOT tested (open work):
0. macOS ON A REAL MAC. Nothing of the macOS build has been executed. Run
   `bash test/host-check.sh /Volumes/<drive>/fieldkit` there (MODELS="gemma-4-e4b" on a
   16 GB Mac) and look first at `fieldkit doctor` and `fieldkit models`.
1. Any H100 / H200 / B200 / B300. AWS had no capacity for H200 (p5en/p5e) or H100 (p5.4xlarge)
   in any region tried on 2026-12-10, and the account's spot limit refused spot requests.
   On the lab GPU host run:  `bash test/host-check.sh /path/to/fieldkit /tmp/results`
   and read the "on the GPU with the cudaNN runtime" sections and the GPU memory peaks.
2. GPU memory figures are now measured (README.md "Models"). The RAM figures for the CPU
   (file size plus 3 GB) are still estimates; 32 GB for Inkling looks tight.
3. FIPS-mode and STIG hosts. The runtimes carry Ubuntu's OpenSSL, which may react to kernel
   FIPS mode; fapolicyd blocks unknown binaries until an administrator allows the folder;
   noexec mounts block running from the drive (`fieldkit doctor` reports it).
4. RHEL/Rocky 8 cannot mount exFAT: copy the folder off the drive on another machine, or
   reformat the drive ext4.
5. Both large models at once on one GPU: by the measured figures they need about 48 GB
   together (21.4 + 26.6), so an H100 has room; not run.
6. Re-run test/matrix.sh on the tiny bundle after any launcher or in-container.sh change.
7. The knowledge base with the real models ON THE CPU (on the GPU it passed, see above):
   what the extra tool round costs in time there.
8. Memory with the embedding server beside a model (about 0.5 GB more RAM; never GPU memory
   while answering).

## Known limits
x86_64 Linux and Apple-silicon macOS only. Single user by design (two slots, localhost). The user's own documents are still
found by keyword search unless they are put into a knowledge base (`fieldkit kb build mydocs docs/`).
Inkling 2 Small (594B) cannot fit. Old .doc/.ppt/.rtf are not converted.

## Working rules learned the hard way
- Never edit a script while a background job is running it; never rebuild a dist/ folder a
  test or copy is reading.
- After changing anything under bundle/: rebuild, `fieldkit verify`, re-sync the deliverable.
  The launcher on the drive is identical in source and deliverable.
- Do not run the real models on a small shared machine; use the tiny profile there.
