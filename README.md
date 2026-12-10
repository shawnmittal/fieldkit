# Gemma Portable

Builds one folder that runs Gemma 4 offline with a terminal assistant on any x86_64 Linux
host, bare metal or VM, on NVIDIA H100 / H200 / B200 / B300 GPUs or on the CPU. The folder
runs in place (USB drive or local copy): no installation, no root, no container runtime,
no network. The end-user manual is [bundle/README.txt](bundle/README.txt).

| Piece | Choice |
| --- | --- |
| Model | `google/gemma-4-26B-A4B-it-qat-q4_0-gguf` (14.4 GB) plus its vision projector (1.2 GB) |
| Serving | llama.cpp `llama-server` b13119, three runtimes: `cpu`, `cuda12` (driver ≥ 570), `cuda13` (driver ≥ 580) |
| Front end | OpenCode 2.4.6, in standalone mode, pointed at the local server |
| Documents | `gemma add`: markitdown + pypdfium2 on a bundled CPython; scans and images go through the model's vision |
| Size | 19.1 GB, fits a 64 GB drive (ext4, exFAT or NTFS; not FAT32) |

## Build

On an x86_64 Linux machine with Docker, curl and internet access:

    scripts/build.sh              # -> dist/gemma-portable/        the deliverable
    scripts/build.sh test         # -> dist/gemma-portable-test/   same, with the small E2B model
    scripts/build.sh tiny         # -> dist/gemma-portable-tiny/   a 0.5 GB model of another family:
                                  #    proves the plumbing where memory is short, answers are not checked

Everything fetched is pinned: container images by digest and tools by sha256 in
`versions.env`, model files by revision and sha256 in `models/models.tsv`, Python wheels by
sha256 in `python.lock`. Downloads are cached under `cache/` and `models/cache/`
(`MODEL_CACHE=/path` reuses an existing model cache); a rebuild needs no network.

    scripts/extract-runtime.sh    one llama.cpp image -> a flat, symlink-free runtime directory
    scripts/fetch-tools.sh        OpenCode, ripgrep, CPython, licence texts
    scripts/fetch-models.sh       model files for a profile
    scripts/lock-python.sh        python.in -> python.lock (run after changing python.in)

## Test

    test/matrix.sh [bundle-dir] [image...]

runs the bundle inside rockylinux 8 and 9, ubuntu 20.04 and 24.04, debian 12, openSUSE Leap
15.6 and fedora 43 with no network, a read-only root, noexec `/tmp` and an unprivileged user:
`doctor`, `add` on every fixture format (including a scanned PDF and an image read by the
model), `ask` with an answer that exists only in a fixture, and a check that nothing is left
outside the bundle. `GEMMA_THREADS=2 DOCKER_RUN_OPTS="--cpus 2"` keeps it light on a shared
machine. `test/exfat.sh` repeats the run from an exFAT image. `test/gpu-check.sh <bundle>` is
for a host with an NVIDIA GPU: it forces the GPU for one question and passes only if the
bundle's server shows up in `nvidia-smi`'s process list (`GEMMA_ACCEL=cuda12` or `cuda13`
picks the runtime).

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
  `MANIFEST.sha256` and `gemma verify` catch bad copies.
* **Everything in `state/`.** OpenCode's config, data, cache and temp directories are redirected
  into the folder, and its configuration is passed per session through the environment. The
  document converter gets the same cache and temp directories (onnxruntime writes a device-id
  file when it loads). The test matrix fails on any file left in `$HOME` or `/tmp`.
  OpenCode runs with `--standalone`, auto-update, model-catalogue fetch, web tools and sharing
  off.
* **Launcher** is one bash script using bash builtins and coreutils (HTTP health checks go
  through `/dev/tcp`), because minimal hosts have no curl.

## Limits

* x86_64 only. An arm64 build (Grace-based hosts, DGX Spark) would need arm64 runtimes and tools.
* GPU runs were checked on one card only, an RTX 3090 Ti with driver 595 (both CUDA runtimes,
  small model). H100, H200, B200 and B300 are supported by the same llama.cpp CUDA builds but
  have not been run; `test/gpu-check.sh` is the first thing to run on one.
* The model server is single-user by design: two conversation slots, bound to 127.0.0.1.
  `gemma serve` exposes the plain OpenAI-compatible API for anything bigger.
* Documents are found by keyword search and reading, not by an embedding index. That suits a
  model with a 131k-token window and a few hundred documents; a very large corpus would want
  a retrieval index on top.

The earlier Kubernetes/Zarf variant of this (web UI, AnythingLLM) is parked in `../gemma-zarf`.
