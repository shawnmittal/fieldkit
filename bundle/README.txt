GEMMA PORTABLE
==============

Google's Gemma 4 language model with a terminal assistant (OpenCode), in one folder.
It runs where it sits: nothing is installed, no administrator rights are needed, and no
network connection is used. Delete the folder and it is gone.


QUICK START
-----------

    cd /path/to/your/documents
    /path/to/gemma-portable/gemma

The first start loads the model (about a minute from an SSD, several minutes from a USB
stick) and then opens the assistant. Type a question and press Enter. Leave with Ctrl-C or
by typing /exit; the model is unloaded when the last session closes.

Check the machine first, if you like:

    /path/to/gemma-portable/gemma doctor

If you get "Permission denied", start it as:  bash /path/to/gemma-portable/gemma


WHAT THE MACHINE NEEDS
----------------------

  * Linux on a 64-bit Intel or AMD processor (x86_64). Any distribution from about 2018
    on: RHEL / Rocky / Alma 8 and newer, Ubuntu 20.04 and newer, Debian 11 and newer,
    SUSE 15 and newer. Only bash and the basic system commands are used from the host.

  * For GPU use: an NVIDIA GPU with the NVIDIA driver already installed.
        driver 580 or newer   -> CUDA 13 runtime (required for B300, best for B200)
        driver 570 to 579     -> CUDA 12 runtime (H100, H200, B200)
        older driver, or none -> the CPU is used
    Nothing else: no CUDA toolkit, no container runtime. The driver is the one thing this
    folder cannot carry, because it must match the machine's kernel.
    The model needs about 20 GB of GPU memory with the default settings; H100 (80 GB),
    H200 (141 GB), B200 (180 GB) and B300 (288 GB) have room to spare.

  * For CPU use: 24 GB of RAM or more (32 GB recommended), and patience. Expect a few
    words per second on a workstation, more on a large server. Answers are slower still
    for the first question, when the model reads the assistant's instructions.

  * About 22 GB of disk space if you copy the folder off the drive it came on.


RUNNING FROM A USB DRIVE, OR COPYING IT
---------------------------------------

Both work. Running from the drive leaves nothing at all on the machine, but the model is
read from the drive on each start. Copying the folder to a local disk first makes starts
much faster:

    cp -r /media/$USER/DRIVE/gemma-portable ~/gemma-portable
    ~/gemma-portable/gemma verify        # optional: checks every file after the copy

The drive must be formatted ext4, exFAT or NTFS. FAT32 cannot hold the model file.
ext4 can be mounted by every Linux and is the safe choice when the drive only travels
between Linux machines. exFAT also works on Windows and macOS, but older enterprise
kernels (RHEL / Rocky 8) have no exFAT driver, and the RHEL family has no NTFS driver.

If the drive is mounted read-only, or without permission to run programs from it
("noexec", common on locked-down servers), the launcher says so. Copy the folder to a
place where you are allowed to run programs.


YOUR DOCUMENTS
--------------

The assistant works on files in the directory you start it from (or the one you name with
-w). It can search and read plain text directly. Other formats are turned into text first:

    gemma add report.pdf minutes.docx budget.xlsx slides.pptx
    gemma add scans/                 # a whole directory

Each document becomes a text file under ./docs (report.pdf -> docs/report.pdf.md) and
docs/INDEX.md lists them all. PDF page numbers are kept, so answers can point to a page.
Scanned pages and pictures (PNG, JPEG, TIFF) are read by the model itself; that takes
from seconds (GPU) to minutes (CPU) per page, and transcriptions of poor scans should be
checked against the original. Supported: PDF, Word (.docx), PowerPoint (.pptx), Excel
(.xlsx, .xls), HTML, EPUB, Outlook messages (.msg), images, and any text file.
Old .doc / .ppt / .rtf files must be saved in the newer format first.

Then ask:

    gemma                                         # interactive
    gemma ask "What does the report say about pump maintenance? Cite the page."

Adding the same document again is harmless; changed documents are converted again.
Your original files are never modified.


COMMANDS
--------

    gemma                   chat in the current directory
    gemma -w DIR            chat in another directory
    gemma -c                continue the previous conversation
    gemma ask "..."         one question, answer printed, then exit (good for scripts;
                            the question can also come from a pipe)
    gemma add FILE...       convert documents (see above)
    gemma serve             run only the model server, with an OpenAI-compatible API on
                            http://127.0.0.1:8080/v1, for other programs
    gemma status | stop     show or stop the background model server
    gemma doctor            check accelerator, driver, memory
    gemma verify            check every file in the folder against its checksum
    gemma help              all options and settings

In the chat, the assistant can read, search, create and edit files in the working
directory. It asks before running any shell command. "gemma ask" never runs shell
commands unless you add --yes.

Several terminals can run gemma at the same time; they share one loaded model.


CHOOSING GPU OR CPU
-------------------

The launcher picks the GPU when a working NVIDIA driver is found, otherwise the CPU.

    gemma --cpu                     force the CPU
    gemma --gpu                     insist on a GPU (fail instead of falling back)
    GEMMA_GPU=2 gemma               use GPU number 2 (as listed by "gemma doctor")
    GEMMA_GPU=all gemma             spread over all GPUs (not needed: one is enough)

On a machine with several GPUs the one with the most free memory is used. If even that
one does not have room for the model (another job is using it), the CPU is used instead
and the launcher says so; "gemma doctor" shows the choice and the reason.

Other settings (environment variables), see "gemma help":

    GEMMA_CTX       how much text one conversation can hold, in tokens.
                    Default 131072 on GPU, 32768 on CPU. One token is about 3/4 of a word.
    GEMMA_THINK     on / off: let the model reason before it answers. Better answers,
                    slower. Default on for GPU, off for CPU.
    GEMMA_THREADS   CPU threads to use.
    GEMMA_VISION    off: do not load the vision part (saves about 1.2 GB of memory;
                    scanned pages and images can then not be read).
    GEMMA_STATE     where conversations, logs and temporary files are kept.


WHAT IS WRITTEN, AND WHERE
--------------------------

  state/ inside this folder   conversation history, logs, temporary files.
                              Delete it at any time to forget everything.
  ./docs in your directory    the text versions of documents you added.
  files you ask the assistant to create or edit, in your working directory.

Nothing is written to your home directory or to system directories, with two exceptions
that only apply when they are unavoidable:

  * If this folder cannot be written to (read-only drive), state is kept in a private
    temporary directory instead (/run/user/<you>/gemma-portable-<uid> or
    /tmp/gemma-portable-<uid>) and is gone after a reboot. Set GEMMA_STATE to keep it.
  * On drives that cannot hold links (exFAT, NTFS), a small directory of links to the
    machine's NVIDIA driver libraries is made under /run/user/<you> or /tmp while the
    model runs on a GPU, and removed afterwards.

No network connection is made except to the model server on this same machine
(127.0.0.1, random port, random key per start). Web search and web fetch are switched off.


LOCKED-DOWN MACHINES
--------------------

  * noexec: programs cannot be started from the drive, from /tmp or from /home on some
    hardened systems. The folder (and GEMMA_STATE, if you set it) must be on a filesystem
    that allows execution. "gemma doctor" tells you.
  * fapolicyd / SELinux / AppArmor policies that only allow known programs will block the
    bundled ones. An administrator has to allow this folder.
  * Containers and VMs: the GPU must be passed through with a working driver inside the
    guest; "nvidia-smi" has to work there.


TROUBLESHOOTING
---------------

  The model stops while loading          Look at state/logs/server.log (the last lines are
                                         printed). Usually not enough free memory: on GPU
                                         try GEMMA_GPU=<another>, or --cpu; on CPU close
                                         other programs or set GEMMA_VISION=off.
  "NVIDIA driver ... no usable GPU"      Run "nvidia-smi". If that fails, the driver is the
                                         problem, not this folder. If libcuda.so.1 is in an
                                         unusual place, set GEMMA_NVIDIA_LIBDIR to its
                                         directory.
  Very slow first answer                 Normal on CPU: the assistant's instructions (about
                                         5,000 tokens) are read once per conversation.
  The assistant says it cannot find      Run "gemma add" on the file and check docs/INDEX.md;
  something that is in a document        ask again naming the document. Long documents are
                                         searched by keyword, so use the document's own words.
  Garbled screen                         The interactive chat needs a normal terminal
                                         (xterm, GNOME Terminal, tmux, ssh). Over a serial
                                         console, use "gemma ask".


WHAT IS INSIDE
--------------

  models/      Gemma 4 model weights (GGUF) and the vision projector
  runtime/     llama.cpp, three builds: cpu, cuda12, cuda13, each with its own C library
               so that it does not depend on the host's
  opencode/    OpenCode, the terminal assistant
  bin/         ripgrep (file search), and a "gemma" shortcut for use inside sessions
  python/      a private Python with the document converter's libraries
  lib/         the document converter
  config/      instructions given to the assistant (AGENTS.md); edit to taste
  licenses/    licences of all the above; see licenses/README.txt
  VERSION, MANIFEST.sha256

The model was trained by Google and released under the Apache 2.0 licence. Its answers
can be wrong; check anything that matters against the source documents.
