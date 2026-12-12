FIELDKIT
========

Language models that run on your own machine, with a terminal assistant (OpenCode) and an
offline knowledge base (the most-read part of English Wikipedia), in one folder. It runs
where it sits: nothing is installed, no administrator rights are needed, and no network
connection is used. Delete the folder and it is gone.

It runs on Linux (64-bit Intel or AMD) and on Macs with Apple silicon, on a GPU when there
is one that it can use and on the CPU otherwise. The folder holds several models of
different sizes. Which one to use is your choice; "fieldkit models" tells you how each one
fits the machine you are on and which one it recommends there.


QUICK START
-----------

    cd /path/to/your/documents
    /path/to/fieldkit/fieldkit

The first start loads the model (about a minute from an SSD, several minutes from a USB
stick) and then opens the assistant. Type a question and press Enter. Leave with Ctrl-C or
by typing /exit; the model is unloaded when the last session closes.

Check the machine first, if you like, and see which model suits it:

    /path/to/fieldkit/fieldkit doctor
    /path/to/fieldkit/fieldkit models

If you get "Permission denied", start it as:  bash /path/to/fieldkit/fieldkit


THE MODELS
----------

    fieldkit models         lists the models, how each fits this machine, and the one
                            recommended here
    fieldkit -m NAME        uses a model for this one run (part of a name is enough)
    fieldkit use NAME       makes a model the one this folder starts with from now on
    fieldkit                uses that model; Gemma 4 26B-A4B until you choose another

                                           memory it needs on a GPU        on disk
                                           short context   full context
  Gemma 4 26B-A4B (Google)                     18 GB           22 GB        16 GB
  Inkling 2 Mini (Thinking Machines Lab)       20 GB           27 GB        18 GB
  Gemma 4 12B (Google)                         10 GB           14 GB         7 GB
  Gemma 4 E4B (Google)                          6 GB           10 GB         6 GB

The larger a model, the better its answers and the more memory it takes. "Full context"
is 131,072 tokens for each of two conversations, about 300 pages of text each; "short" is
an eighth of that. Between the two figures a model still runs on the GPU, and its
conversations get as much context as the free memory allows; the launcher says how much.
The figures were measured on an NVIDIA RTX 3090 Ti and include room for reading images.

What that means for a few machines (the GPU must be free; "fieldkit models" looks at what
is free right now):

  GPU with 80 GB or more (H100, H200, B200, B300)   any model, also two at the same time
  GPU with 24 GB (RTX 3090, RTX 4090)               Gemma 4 26B-A4B with its full context;
                                                    Inkling 2 Mini with a shorter one
  GPU with 12 to 16 GB                              Gemma 4 12B
  GPU with 8 GB                                     Gemma 4 E4B, with a shorter context
  Mac with 32 GB of memory or more                  Gemma 4 26B-A4B (expected; see below)
  Mac with 16 or 24 GB                              Gemma 4 12B or E4B (expected)
  no GPU                                            any model that fits in the RAM (the
                                                    size on disk plus 3 GB); slow

Fieldkit does not choose for you and never switches models by itself. If the model you
picked does not fit the GPU at all, it runs on the CPU and the launcher says so, together
with the model it would recommend instead.

All models read text and images, call the assistant's tools, and take the same commands
and settings. -m works with every command (fieldkit -m inkling ask "...");
FIELDKIT_MODEL=inkling in the environment does the same. A conversation can be continued
with another model (fieldkit -m inkling -c). Inkling 2 Mini is stored in NVIDIA's 4-bit
NVFP4 format, as its maker published it.

Each model in use is loaded separately. Two terminals using two different models need
memory for both; if the GPU has no room for the second one, it runs on the CPU and the
launcher says so.


WHAT THE MACHINE NEEDS
----------------------

One of:

  * Linux on a 64-bit Intel or AMD processor (x86_64). Any distribution from about 2018
    on: RHEL / Rocky / Alma 8 and newer, Ubuntu 20.04 and newer, Debian 11 and newer,
    SUSE 15 and newer. Only bash and the basic system commands are used from the host.

  * A Mac with Apple silicon (M1 or later) and macOS 14 or newer. Nothing else is needed:
    the bash and the commands that macOS comes with are enough. Intel Macs are not
    supported.

For GPU use on Linux: an NVIDIA GPU with the NVIDIA driver already installed.
        driver 580 or newer   -> CUDA 13 runtime (required for B300, best for B200)
        driver 570 to 579     -> CUDA 12 runtime (H100, H200, B200, RTX 3090 and the like)
        older driver, or none -> the CPU is used
    Nothing else: no CUDA toolkit, no container runtime. The driver is the one thing this
    folder cannot carry, because it must match the machine's kernel.
    How much GPU memory each model takes is in the table under THE MODELS.

On a Mac the GPU is always used (Metal). It shares the machine's memory: macOS lets it
    have about two thirds to three quarters of it, and the model has to fit into that
    share. This part has been built and checked as far as a Linux machine can check it,
    but at the time of writing it had not been run on a Mac: start with "fieldkit doctor"
    and "fieldkit models", and tell whoever gave you this folder what they say.

For CPU use: RAM for the whole model, which is its size on disk plus about 3 GB (24 GB of
    RAM for Gemma 4 26B-A4B, 32 GB for Inkling 2 Mini, 12 GB for the two smaller ones), and
    patience. Expect a few words per second on a workstation, more on a large server.
    Answers are slower still for the first question, when the model reads the assistant's
    instructions.

Disk: about 55 GB if you copy the folder off the drive it came on. A model you do not
    use can be left out of the copy or deleted (its directory under models/).


RUNNING FROM A USB DRIVE, OR COPYING IT
---------------------------------------

Both work. Running from the drive leaves nothing at all on the machine, but the model is
read from the drive on each start. Copying the folder to a local disk first makes starts
much faster:

    cp -r /media/$USER/DRIVE/fieldkit ~/fieldkit        # on a Mac: /Volumes/DRIVE/fieldkit
    ~/fieldkit/fieldkit verify     # optional: checks every file after the copy

The drive must be formatted ext4, exFAT or NTFS. FAT32 cannot hold the model file.
ext4 can be mounted by every Linux and is the safe choice when the drive only travels
between Linux machines. exFAT is the one format that Linux, macOS and Windows all read
and write, so use it when a Mac is involved; but older enterprise kernels (RHEL / Rocky 8)
have no exFAT driver, and the RHEL family has no NTFS driver.

On a Mac, copy the folder in the Terminal or the Finder. A folder that arrived through a
browser download, AirDrop or a zip archive is put in quarantine by macOS and its programs
will not start; "xattr -dr com.apple.quarantine /path/to/fieldkit" lifts that. The first
time, macOS may ask whether Terminal may access files on a removable volume: allow it.

If the drive is mounted read-only, or without permission to run programs from it
("noexec", common on locked-down servers), the launcher says so. Copy the folder to a
place where you are allowed to run programs.


YOUR DOCUMENTS
--------------

The assistant works on files in the directory you start it from (or the one you name with
-w). It can search and read plain text directly. Other formats are turned into text first:

    fieldkit add report.pdf minutes.docx budget.xlsx slides.pptx
    fieldkit add scans/              # a whole directory

Each document becomes a text file under ./docs (report.pdf -> docs/report.pdf.md) and
docs/INDEX.md lists them all. PDF page numbers are kept, so answers can point to a page.
Scanned pages and pictures (PNG, JPEG, TIFF) are read by the model itself; that takes
from seconds (GPU) to minutes (CPU) per page, and transcriptions of poor scans should be
checked against the original. Supported: PDF, Word (.docx), PowerPoint (.pptx), Excel
(.xlsx, .xls), HTML, EPUB, Outlook messages (.msg), images, and any text file.
Old .doc / .ppt / .rtf files must be saved in the newer format first.

Then ask:

    fieldkit                                      # interactive
    fieldkit ask "What does the report say about pump maintenance? Cite the page."

Adding the same document again is harmless; changed documents are converted again.
Your original files are never modified.


THE KNOWLEDGE BASE
------------------

The folder carries a reference work that the assistant looks things up in, so that answers
about the world rest on a text you can check and not only on what the model remembers:

    English Wikipedia: the 96,000 most-read articles, as they stood on 13 May 2026,
    cut into 2 million passages (2.6 GB). Text under CC BY-SA 4.0; see
    licenses/README.txt for the terms and the attribution.

    fieldkit kb              shows what is there

Ask as usual. When a question is about facts (people, places, dates, numbers, how something
works), the assistant searches the knowledge base by itself, answers from the passages it
finds and names the articles. You can run the same search yourself:

    fieldkit search "how high are the tides in the Bay of Fundy"
    fieldkit search -n 10 "..."       more passages       --json  for scripts

The search goes by meaning, not by matching words: a question finds passages that answer
it even when they use other words. A second, small model does this (EmbeddingGemma 2 by
Google; about 0.5 GB of memory, always on the CPU). It starts the first time something is
looked up, which takes a few seconds, and stops with the last session.

Things to know:

  * It is a snapshot. It knows nothing newer than its date, and Wikipedia can be wrong.
  * Passages are excerpts of articles; the assistant can read on in an article, and every
    passage carries the address of the full article for when you are online.
  * FIELDKIT_KNOWLEDGE=off keeps the assistant from using it.
  * Your own documents are a separate matter: see YOUR DOCUMENTS. Questions about "the
    documents" are answered from ./docs, not from the knowledge base.

You can add knowledge bases of your own. Any text will do: .txt and .md files, or the
.md files that "fieldkit add" wrote under ./docs:

    fieldkit kb build handbook  manuals/ notes.md   # -> knowledge/handbook.db in this folder
    fieldkit kb build mydocs    docs/               # your converted documents, by meaning

Building reads every text through the embedding model once: about 100 passages (some 20
pages) a second on a GPU, one or two a second on a CPU. A build can be interrupted and
continued with the same command, and running it again with more files adds them. All
knowledge bases in the folder are searched together. If the folder cannot be written to,
new ones are kept with the state (see WHAT IS WRITTEN, AND WHERE).


COMMANDS
--------

    fieldkit                chat in the current directory
    fieldkit -w DIR         chat in another directory
    fieldkit -c             continue the previous conversation
    fieldkit -m NAME        use another model (see THE MODELS); works with every command
    fieldkit models         list the models in the folder
    fieldkit ask "..."      one question, answer printed, then exit (good for scripts;
                            the question can also come from a pipe)
    fieldkit add FILE...    convert documents (see above)
    fieldkit search "..."   look something up in the knowledge base
    fieldkit kb             list the knowledge bases; "fieldkit kb build NAME FILE..." makes one
    fieldkit serve          run only the model server, with an OpenAI-compatible API on
                            http://127.0.0.1:8080/v1, for other programs
    fieldkit status | stop  show or stop the background model servers
    fieldkit doctor         check accelerator, driver, memory
    fieldkit verify         check every file in the folder against its checksum
    fieldkit help           all options and settings

In the chat, the assistant can read, search, create and edit files in the working
directory. It asks before running any shell command. "fieldkit ask" never runs shell
commands unless you add --yes.

Several terminals can run fieldkit at the same time; those using the same model share one
loaded copy of it.


CHOOSING GPU OR CPU
-------------------

The launcher picks the GPU when a working NVIDIA driver is found (on a Mac: always),
otherwise the CPU.

    fieldkit --cpu                force the CPU
    fieldkit --gpu                insist on a GPU (fail instead of falling back)
    FIELDKIT_GPU=2 fieldkit       use GPU number 2 (as listed by "fieldkit doctor")
    FIELDKIT_GPU=all fieldkit     spread over all GPUs (not needed: one is enough)

On a machine with several GPUs the one with the most free memory is used. If even that
one does not have room for the model (another job is using it), the CPU is used instead
and the launcher says so; "fieldkit doctor" shows the choice and the reason.

Other settings (environment variables), see "fieldkit help":

    FIELDKIT_CTX        how much text one conversation can hold, in tokens. One token is
                        about 3/4 of a word. Default on a GPU: 131072, or as much as the
                        free memory allows when that is less; on the CPU 32768. A number
                        you set is taken as it is, and the model does not load if it
                        does not fit.
    FIELDKIT_MODEL      the model to use, like -m.
    FIELDKIT_THINK      on / off: let the model reason before it answers. Better answers,
                        slower. Default on for GPU, off for CPU. Inkling also takes an effort
                        level: minimal, low, medium, high (what "on" means), xhigh, max.
    FIELDKIT_THREADS    CPU threads to use.
    FIELDKIT_VISION     off: do not load the vision part (saves about 1 GB of memory;
                        scanned pages and images can then not be read).
    FIELDKIT_STATE      where conversations, logs and temporary files are kept.
    FIELDKIT_KNOWLEDGE  off: the assistant does not use the knowledge base.


WHAT IS WRITTEN, AND WHERE
--------------------------

  state/ inside this folder   conversation history, logs, temporary files.
                              Delete it at any time to forget everything.
  ./docs in your directory    the text versions of documents you added.
  files you ask the assistant to create or edit, in your working directory.

Nothing is written to your home directory or to system directories, with two exceptions
that only apply when they are unavoidable:

  * If this folder cannot be written to (read-only drive), state is kept in a private
    temporary directory instead (/run/user/<you>/fieldkit-<uid> or
    /tmp/fieldkit-<uid>; on a Mac under its per-user temporary directory) and is gone
    after a reboot. Set FIELDKIT_STATE to keep it.
  * On drives that cannot hold links (exFAT, NTFS), a small directory of links to the
    machine's NVIDIA driver libraries is made under /run/user/<you> or /tmp while the
    model runs on a GPU, and removed afterwards.

No network connection is made except to the model server and the embedding server on this
same machine (127.0.0.1, random port, random key per start). Web search and web fetch are
switched off.


LOCKED-DOWN MACHINES
--------------------

  * noexec: programs cannot be started from the drive, from /tmp or from /home on some
    hardened systems. The folder (and FIELDKIT_STATE, if you set it) must be on a filesystem
    that allows execution. "fieldkit doctor" tells you.
  * fapolicyd / SELinux / AppArmor policies that only allow known programs will block the
    bundled ones. An administrator has to allow this folder.
  * Containers and VMs: the GPU must be passed through with a working driver inside the
    guest; "nvidia-smi" has to work there. A macOS virtual machine has no GPU to use.
  * macOS quarantine: see RUNNING FROM A USB DRIVE, OR COPYING IT.


TROUBLESHOOTING
---------------

  The model stops while loading          Look at state/logs/server-<model>.log (the last
                                         lines are printed). Usually not enough free
                                         memory: see what "fieldkit models" recommends, or
                                         on GPU try FIELDKIT_GPU=<another> or --cpu; on CPU
                                         close other programs or set FIELDKIT_VISION=off.
  Answers stop making use of earlier     The conversation has outgrown its context. On a
  parts of a long conversation           GPU with little free memory the context is short
                                         (the launcher says how long at the start); a
                                         smaller model leaves room for a longer one.
  "NVIDIA driver ... no usable GPU"      Run "nvidia-smi". If that fails, the driver is the
                                         problem, not this folder. If libcuda.so.1 is in an
                                         unusual place, set FIELDKIT_NVIDIA_LIBDIR to its
                                         directory.
  Very slow first answer                 Normal on CPU: the assistant's instructions (about
                                         5,000 tokens) are read once per conversation.
  The assistant says it cannot find      Run "fieldkit add" on the file and check docs/INDEX.md;
  something that is in a document        ask again naming the document. Long documents are
                                         searched by keyword, so use the document's own words.
  Garbled screen                         The interactive chat needs a normal terminal
                                         (xterm, GNOME Terminal, tmux, ssh). Over a serial
                                         console, use "fieldkit ask".


WHAT IS INSIDE
--------------

  models/      one directory per model: weights (model.gguf), vision projector
               (mmproj.gguf) and settings (model.conf). A model you do not need can be
               deleted; "fieldkit verify" will then report its files as missing.
  runtime/     llama.cpp: three builds for Linux (cpu, cuda12, cuda13), each with its own
               C library so that it does not depend on the host's, and one for macOS (metal)
  opencode/    OpenCode, the terminal assistant
  bin/         ripgrep (file search), and a "fieldkit" shortcut for use inside sessions
  python/      a private Python with the document converter's libraries
  macos/       OpenCode, ripgrep and Python once more, for macOS
  lib/         the document converter and the knowledge base search
  knowledge/   knowledge bases (one .db file each, SQLite) and the embedding model that
               searches them (embed.gguf). A knowledge base you do not want can be deleted.
  config/      instructions given to the assistant (AGENTS.md, and AGENTS.knowledge.md when
               there is a knowledge base); edit to taste
  licenses/    licences of all the above; see licenses/README.txt
  VERSION, MANIFEST.sha256

Gemma 4 was trained by Google, Inkling 2 Mini by Thinking Machines Lab; all are released
under the Apache 2.0 licence, as is Google's EmbeddingGemma 2 (see licenses/README.txt).
Wikipedia's text is used under the Creative Commons Attribution-ShareAlike 4.0 licence; it
was written by Wikipedia's contributors, and what is here are excerpts of their articles.
The models' answers can be wrong, with or without the knowledge base; check anything that
matters against the source.
