<p align="center"><img src="docs/logo.svg" alt="" width="140"></p>

<h1 align="center">Fieldkit</h1>

<p align="center">Local language models, a terminal assistant and an offline Wikipedia, in one folder.</p>

Builds one folder that runs language models offline with a terminal assistant: on any x86_64
Linux host, bare metal or VM, with an NVIDIA GPU (H100, H200, B200, B300, or a 24 GB card
such as the RTX 3090) or on the CPU, and on Macs with Apple silicon. The folder runs in place
(USB drive or local copy): no installation, no root, no container runtime, no network. The
end-user manual is [bundle/README.txt](bundle/README.txt).

Which models are in the folder is chosen when it is built, and which of them to use is the
user's choice (`fieldkit -m NAME`, or `fieldkit use NAME` to keep it). The launcher does not
choose for them: `fieldkit models` says how each model fits the machine and which one it
recommends there.

| Piece | Choice |
| --- | --- |
| Models | Chosen at build time from `models/models.tsv`. The deliverable carries four: Gemma 4 26B-A4B (the default), Inkling 2 Mini, Gemma 4 12B and Gemma 4 E4B, all with vision. The user picks (`-m`, `fieldkit use`); the launcher recommends |
| Serving | llama.cpp `llama-server`. Linux, b13119, three runtimes: `cpu`, `cuda12` (driver ≥ 570), `cuda13` (driver ≥ 580). macOS on Apple silicon, b13120: `metal` |
| Front end | OpenCode 2.4.6, in standalone mode, pointed at the local server (Linux x64 and macOS arm64 builds) |
| Documents | `fieldkit add`: markitdown + pypdfium2 on a bundled CPython; scans and images go through the model's vision |
| Grounding | A knowledge base in one SQLite file (`knowledge/*.db`): passages with EmbeddingGemma 2 vectors, searched by the model through two tools and by people with `fieldkit search`. Shipped content: the 96,060 most-read articles of English Wikipedia (snapshot of 2026-05-13), 2.0 million passages, 2.6 GB |
| Size | 54.2 GB with four models, the knowledge base and the programs for both systems; fits a 64 GB drive (exFAT, ext4 or NTFS; not FAT32). The two large models alone: 40.9 GB |

## Architecture

![Fieldkit architecture: a build machine assembles one folder from pinned upstream files; on an offline host the launcher starts OpenCode and llama-server, which use converted documents and a SQLite knowledge base](docs/architecture.svg)

More on the design, what has been tested and what has not: [DESIGN.md](DESIGN.md).

## Build

On an x86_64 Linux machine with Docker, curl, unzip and internet access:

    scripts/build.sh              # -> dist/fieldkit/        the deliverable, four models
    scripts/build.sh test         # -> dist/fieldkit-test/   same, with the small Gemma 4 E2B only
    scripts/build.sh tiny         # -> dist/fieldkit-tiny/   two toy models of other families:
                                  #    proves the plumbing where memory is short, answers are not checked
    MODELS="gemma-4-26b gemma-4-e4b" scripts/build.sh    # your own choice of models; the first is the default
    MACOS=0 scripts/build.sh      # without the programs for macOS (0.5 GB less, Linux only)

The models to choose from are the ids in `models/models.tsv` (see Models below).

Everything fetched is pinned: container images by digest and tools by sha256 in
`versions.env`, model files by revision and sha256 in `models/models.tsv`, Python wheels by
sha256 in `python.lock` (Linux) and `python-macos.lock` (macOS, the same versions). Downloads are cached under `cache/` and `models/cache/`
(`MODEL_CACHE=/path` reuses an existing model cache); a rebuild needs no network.

    scripts/extract-runtime.sh    one llama.cpp image -> a flat, symlink-free runtime directory
    scripts/fetch-tools.sh        OpenCode, ripgrep, CPython, licence texts
    scripts/fetch-macos.sh        the same programs and llama.cpp for macOS on Apple silicon;
                                  they are only repacked here (scripts/macho.py checks the result)
    scripts/fetch-models.sh       the files of one model
    scripts/lock-python.sh        python.in -> python.lock and python-macos.lock (run after changing python.in)

Knowledge bases are built beforehand and picked up from `work/knowledge/<profile>/*.db`
(or `KNOWLEDGE="a.db b.db"`); the `test` and `tiny` builds make a 15-passage sample from
`test/knowledge/` themselves. How the Wikipedia one is made: [kb/README.md](kb/README.md).

## Test

    test/matrix.sh [bundle-dir] [image...]

runs the bundle inside rockylinux 8 and 9, ubuntu 20.04 and 24.04, debian 12, openSUSE Leap
15.6 and fedora 43 with no network, a read-only root, noexec `/tmp` and an unprivileged user:
`doctor`, `add` on every fixture format (including a scanned PDF and an image read by the
model), `ask` with an answer that exists only in a fixture, one question to the second model,
a knowledge base search from the command line, through the tool protocol, and through OpenCode
with a stand-in model (`test/fake-llm.py`) that asks for the search and must get the passages
back, and a check that nothing is left outside the bundle. `FIELDKIT_THREADS=2 DOCKER_RUN_OPTS="--cpus 2"` keeps it light on a shared
machine. `test/exfat.sh` repeats the run from an exFAT image. `test/gpu-check.sh <bundle>` is
for a host with an NVIDIA GPU: it forces the GPU for one question and passes only if the
bundle's server shows up in `nvidia-smi`'s process list (`FIELDKIT_ACCEL=cuda12` or `cuda13`
picks the runtime; a second argument picks the model: `test/gpu-check.sh <bundle> inkling`).

    test/bash32.sh [bundle-dir]       the same run with bash 3.2 as `bash` (what a Mac has)
    test/macos-sim.sh [bundle-dir]    the launcher's macOS paths on Linux: stand-ins for the Mac
                                      programs and for uname, sysctl, vm_stat; not a test of the macOS build
    test/host-check.sh <bundle-dir>   everything, with the real models, on a real host (Linux or Mac);
                                      MODELS="id ..." limits it to the models the machine can hold
    test/gpu-memory.sh <bundle-dir>   measures each model's GPU memory: the figures in models/<id>.conf

## Models

A model is a row or two in `models/models.tsv` (weights, and a vision projector if it has
one) plus `models/<id>.conf` (display name, default context size, how reasoning is switched,
extra `llama-server` options). The build puts each one in `models/<id>/` in the folder; the
first model of a profile is the default. The launcher starts one `llama-server` per model in
use, so sessions on different models do not disturb each other, and OpenCode always sees the
same model key (`local/model`), so a conversation can be continued on the other model.

The catalogue, with what each model takes on a GPU (two conversations, vision loaded;
measured on an RTX 3090 Ti with `test/gpu-memory.sh`, llama.cpp b13119, CUDA 13):

| id | on disk | context 2 × 16,384 | 2 × 32,768 | 2 × 65,536 | 2 × 131,072 (default) |
| --- | --- | --- | --- | --- | --- |
| `gemma-4-26b` | 15.6 GB | 16,776 MiB | 17,432 | 18,744 | 21,368 |
| `inkling-2-mini` | 18.3 GB | 19,088 MiB | 20,160 | 22,304 | 26,592 (extrapolated: more than the card has) |
| `gemma-4-12b` | 7.2 GB | 8,896 MiB | 9,424 | 10,480 | 12,592 |
| `gemma-4-e4b` | 6.1 GB | 4,836 MiB | 5,364 | 6,420 | 8,532 |
| `gemma-4-e2b` (test build) | 4.3 GB | 3,044 MiB | 3,252 | 3,668 | 4,500 |

Memory grows linearly with the context. The first and last columns, plus 768 MiB of margin,
are `gpu_min_mib` and `gpu_full_mib` in each model's `.conf`; `rank` there orders the models
by capability. With these the launcher does three small things and nothing more:

* `fieldkit models` and `fieldkit doctor` say how each model fits the memory that is free:
  with its full context, with a shorter one, only in part, or not at all; and they name the
  highest-ranked model that fits as the recommendation. The same line is printed when a
  session starts a model that fits less well than another one in the folder.
* A model that fits fully is started as before, with an explicit context size. One that
  fits only with a shorter context is started with llama.cpp's own `--fit`, which sizes the
  context to the free memory, down to 2 × 16,384 tokens; the launcher reads the result back
  from the server and reports it. A context the user sets (`FIELDKIT_CTX`) is never changed.
* A model whose weights do not fit the GPU at all runs on the CPU, as before.

The model is never switched automatically: the choice is `-m`, `FIELDKIT_MODEL`, or the one
kept with `fieldkit use` (a one-line file, `state/model`).

* **Gemma 4 26B-A4B, 12B, E4B, E2B**: Google's QAT Q4_0 files. Reasoning is an on/off switch.
  The E models keep large embedding tables off the GPU, so they take less GPU memory than
  their file size.
* **Inkling 2 Mini** (Thinking Machines Lab, 26B parameters, looped mixture-of-experts, text
  and image input): the `NVFP4` file from the llama.cpp project's own conversion, which keeps
  the 4-bit expert weights exactly as the publisher released them (their reported divergence
  from the BF16 reference is the lowest of the 4-bit files). llama.cpp b13119 already reads
  the architecture, so the runtimes are unchanged. Reasoning is an effort level in the chat
  template: `FIELDKIT_THINK=off` sends `--reasoning-effort none`, `on` leaves the template's
  default (high), and `minimal` to `max` are passed through. Sampling is set to the
  publisher's recommendation (temperature 1.0, no top-k/top-p/min-p cut).
  The 594B Inkling 2 Small does not fit this deliverable.

## Knowledge base

Grounding is retrieval: the model calls `knowledge_search` with a question, gets the best
passages with their article titles, and answers from them. The pieces:

* **One file per knowledge base** (`bundle/lib/knowledge.py` has the format). SQLite tables:
  `doc` (one row per article: title, link, and its passages as JSON, deflate-compressed with a
  dictionary trained on the first articles and stored in the file), `vec` (the embeddings in
  blocks of 8192 passages), `meta` (title, snapshot date, source, licence, which embedding
  model built it), `source` (how far each input file was read, for resuming).
* **Each embedding is stored twice, reduced.** Coarse: one bit per dimension (is the value
  above the corpus average?), 96 bytes a passage. Fine: one signed byte per dimension, 768
  bytes. A search compares the question's bits with every passage's by Hamming distance in
  NumPy (about 0.07 s per million passages per core), then puts the nearest 200 in their true
  order with the fine vectors. Measured against an exact search over
  the vectors as the model produced them (`test/kb-recall.py`, 60 questions, the 2.0 million
  passages shipped): the exact best passage comes back first 97 times in 100, 99 of 100 of
  the exact top 5 and top 10 are in the returned top 5 and top 10, and the exact best passage
  was always among the five a default search returns. Taking 1000 instead of 200 changes
  nothing: what is lost is byte rounding between passages that score almost the same.
  The scan of all 2.0 million takes 0.03 to 0.15 s; a whole `fieldkit search`, including starting
  and stopping the embedding server, 1 to 3 s on a desktop.
  Ordering by the bits alone was measured too and is not good enough for this model (about
  60 of 100; EmbeddingGemma's vectors share a large common part, which bits lose), so the fine
  vectors are the default and `--coarse` is the opt-out for a corpus that would not fit
  otherwise. There is no index structure and no SQLite extension to carry: the bundled Python
  already has NumPy. sqlite-vec was measured and dropped: a third larger per bit vector and
  several times slower at this scale.
* **The embedding model** (`knowledge/embed.gguf`, Q8_0, 0.3 GB) runs on the same llama.cpp as
  the language models, as a second `llama-server` started on first use and stopped with the
  last session. For questions it is always on the CPU (a question takes well under a second),
  so it never takes GPU memory from the model; `fieldkit kb build` puts it on the GPU.
* **The model's side** is a Model Context Protocol server over stdio, a mode of the same
  Python file with no dependencies beyond NumPy. The launcher adds it to OpenCode's
  per-session configuration together with an allow rule for its two tools, and appends
  `config/AGENTS.knowledge.md` to the standing instructions, only when the folder has a
  knowledge base.
* **Builder in the bundle**: `fieldkit kb build` works on any host the bundle runs on, so content
  can be added, or the whole thing rebuilt, at a site with no network.

## How it stays portable

* **Own C library.** Each runtime directory holds llama.cpp, every shared library it needs,
  glibc and the dynamic loader from the upstream image. The launcher starts
  `runtime/<rt>/ld-linux-x86-64.so.2 --library-path runtime/<rt> llama-server`, so the host's
  glibc version does not matter and nothing has to be patched or installed.
* **Host driver only.** The NVIDIA user-space driver (`libcuda.so.1`, `libnvidia-*`) must match
  the kernel module, so it is the one thing taken from the host: the launcher finds it and
  appends a directory of links to just those libraries to the runtime's library path. The
  CUDA runtime itself (cudart, cuBLAS) is in the bundle.
* **Accelerator choice at start.** Driver ≥ 580 tries `cuda13` then `cuda12`; 570 to 579 uses
  `cuda12`; otherwise CPU. Each candidate is probed with `llama-server --list-devices` before
  it is used, and the GPU with the most free memory is taken; if the weights do not fit in
  that, the CPU is used. The llama.cpp CPU backend picks its own instruction-set variant.
* **No symlinks, no case clashes** in the folder, so it survives exFAT and NTFS drives.
  `MANIFEST.sha256` and `fieldkit verify` catch bad copies.
* **Everything in `state/`.** OpenCode's config, data, cache and temp directories are redirected
  into the folder, and its configuration is passed per session through the environment. The
  document converter gets the same cache and temp directories (onnxruntime writes a device-id
  file when it loads). The test matrix fails on any file left in `$HOME` or `/tmp`.
  OpenCode runs with `--standalone`, auto-update, model-catalogue fetch, web tools and sharing
  off.
* **Launcher** is one bash script using bash builtins and coreutils (HTTP health checks go
  through `/dev/tcp`), because minimal hosts have no curl. It stays within bash 3.2 and the
  commands common to GNU and BSD, because that is what a Mac has.
* **macOS** gets its own programs in the same folder: llama.cpp's Metal build in
  `runtime/metal` (the project's release archive, its libraries copied under the names the
  server asks for, since exFAT holds no symlinks), and OpenCode, ripgrep and CPython with the
  same Python packages under `macos/`. They are downloaded and repacked on the Linux build
  machine and never run there; `scripts/macho.py` checks that every library is present and
  that nothing but arm64 Mach-O code is in those directories. macOS has no `setsid` command,
  so the model server is detached through the bundled Python there. The Python packages set
  the floor at macOS 14.

## Limits

* Linux on x86_64 and macOS on Apple silicon only. An arm64 Linux build (Grace-based hosts,
  DGX Spark) would need arm64 runtimes and tools; Intel Macs and Windows are not covered.
* **macOS has not been run on a Mac.** The macOS programs are upstream release builds,
  repacked and inspected on Linux; the launcher's macOS paths were walked with stand-ins
  (`test/macos-sim.sh`) under bash 3.2. What a real Mac will show first: whether macOS lets
  the programs start from the drive, what Metal reports as free memory (the fit figures were
  measured on CUDA), and whether OpenCode keeps its files inside `state/` there.
  `bash test/host-check.sh /Volumes/DRIVE/fieldkit` is the check; `MODELS="gemma-4-e4b"`
  limits it to a model the Mac can hold.
* GPU runs were made on one card, an RTX 3090 Ti with driver 595 (CUDA 13 runtime for the
  real models; both CUDA runtimes with toy models). There Gemma 4 26B-A4B (full context) and
  Inkling 2 Mini (context sized to the card, 77,824 tokens per conversation) passed the whole
  host check: documents, pages and images read by vision, answers from documents, the
  knowledge base called as a tool, reasoning levels. Gemma 4 12B and E4B were loaded there at
  four context sizes for the memory figures but did not go through the host check. H100,
  H200, B200 and B300 use the same llama.cpp CUDA builds and have not been run.
* On the CPU the two large models passed the host check once, before the knowledge base and
  the smaller models existed (AWS c7i.8xlarge, 2026-12-10). The memory a model takes on the
  CPU is still the estimate "file size plus 3 GB".
* Running two models at once on one GPU works when both fit; the second one otherwise goes
  to the CPU, which needs the RAM for it. That path was tested with toy models only.
* The model server is single-user by design: two conversation slots, bound to 127.0.0.1.
  `fieldkit serve` exposes the plain OpenAI-compatible API for anything bigger.
* The user's own documents under `docs/` are still found by keyword search and reading. They
  can be made searchable by meaning with `fieldkit kb build mydocs docs/`, which is a manual step.
* One embedding server is one stream of work (about 130 passages a second on an RTX 3090 Ti,
  whatever the slot count), so embedding all of English Wikipedia, some 30 million passages,
  would take several builders side by side. The shipped knowledge base is the most-read tier.

## License

The code in this repository is under the [MIT License](LICENSE). A built folder also contains
third-party software, model weights and knowledge-base text, each under its own licence
(llama.cpp, OpenCode, CPython, NVIDIA CUDA runtime libraries, the models, Wikipedia under
CC BY-SA 4.0). The build writes them to `licenses/` in the folder; see
[licenses.txt.in](licenses.txt.in). Check them before you pass a built folder on.
