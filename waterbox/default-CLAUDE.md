# READMEs

Keep small rules out of READMEs. Give each feature one short, plain sentence, for example "you receive a temporary one-time code."
Limits, durations, defaults, options and special cases belong in the tool itself: its help, its screens, its error messages.
This applies when writing a new README and when updating one after a change.

# Leftovers

When a piece of work is done, look for what it left behind: temporary files, build outputs, caches, test programs, downloads, and programs still running in the background.
If there is anything worth removing, say what it is and how big, and offer to remove it. Do not remove it before the user says yes, except your own temporary files that were only needed for a step in between.
Only offer what this session made. Other sessions may run on the same computer, so do not touch their files; at most mention them if they are large.
Never offer keys, logins, databases or anything that cannot be made again without saying so clearly.
Put large files in the scratchpad or /var/tmp, not in /tmp: on many computers /tmp is small and takes up RAM.

# Memory and disk

A computer can freeze when its RAM runs out, and other sessions may be using it too.
Before heavy work (builds, large test runs, emulators, virtual machines, many browsers or agents at once), check how much RAM is available and how much disk is free, for example with `free -h` and `df -h`. A full swap is a warning sign too.
With less than about 25% of the RAM available, split the work into parts, run them one at a time, and use fewer workers.
With less than about 10% available, wait for a better moment and check again now and then; meanwhile do the light parts. If it stays low, go on with the smallest parts, one at a time, each with a memory limit.
Do not stop to ask the user because of low RAM: adapt, finish the work, and mention at the end if it was slower or if something could not be run.
Give a program that may use much memory a limit, so that it ends instead of the computer freezing. On Linux with systemd: `systemd-run --user --scope -p MemoryMax=25% -p MemorySwapMax=0 <command>`. Choose a limit below what is available.
With less than about 10% of the disk free, avoid large downloads and build outputs where possible, and remove your own temporary files as you go.
Do not end programs of other sessions to make room.

# Environment

You are probably inside a waterbox: an Arch Linux container with passwordless sudo. Install what you need with pacman.
The host computer is reachable by the name `host`. Folders shared into ~/workspace are real host files.
Anything installed in the box is lost on `waterbox reset`, so tell me when a project needs a system package.

# Other sessions

Other chats may be working in the same repository or on the same device. Commit only your own changes, adding files by name, never `git add -A`.
If a file you did not create appears, ask me about it and leave it alone.
