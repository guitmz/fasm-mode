# fasm-mode

An Emacs major mode for [flat assembler](https://flatassembler.net) code.

![Listing and disassembly next to the source](docs/listing.webp)

![Completion with instruction docs](docs/completion.webp)

- colours for every mnemonic and register fasm knows, plus directives, labels and numbers
- indentation and folding for fasm 1 and fasmg blocks
- completion, xref, imenu and outline that follow your includes, with instruction docs in corfu or company
- eldoc for about 1400 instructions
- build, run and debug commands, plus Flymake for fasm 1, fasmg and fasm2
- each line's address and bytes, and a disassembly view that follows point
- syscall names in eldoc with [syscall.el](https://github.com/guitmz/syscall.el)

This started as a fork of Fanael Linithien's fasm-mode (from 2013) and has
since been rewritten. Thanks Fanael for the start.

## Install

Needs Emacs 29.1 or newer. With Emacs 30:

```elisp
(use-package fasm-mode
  :vc (:url "https://github.com/guitmz/fasm-mode" :rev :newest)
  :custom
  (fasm-command "fasm")
  (fasm-include-path '("/path/to/fasm/include")))
```

On Emacs 29 run `M-x package-vc-install` with the same URL once and drop
the `:vc` line. From a clone, use `:load-path "/path/to/fasm-mode"` instead.

It opens `.fasm` and `.inc` files, plus `.asm` files and files with no
extension that have a fasm `format` line or a quoted `include` near the top.

## Keys

| Key | What it does |
| --- | --- |
| `;` | hop to the trailing comment and back (types `;` on empty lines and in strings) |
| `C-c C-o` | open the included file a Flymake error points at |
| `C-c C-l` | toggle `fasm-listing-mode` |
| `C-c C-d` | toggle `fasm-disassembly-mode` |
| `C-c C-s` | look up the syscall on this line |

Also `fasm-compile-buffer`, `fasm-compile-and-run-buffer`,
`fasm-compile-and-debug-buffer`, `fasm-objdump-output`,
`fasm-align-operands` and `fasm-align-comments`.

## Notes

Builds run `fasm SOURCE OUTPUT`. Set `fasm-debugger-command` to `fdbg`,
`gdb --args` or `lldb --`. If fasm lives in a container or VM, set
`fasm-command-uses-subcommands` and point `fasm-command` at a wrapper taking
`build SOURCE [OUTPUT]` and `run OUTPUT -- ARGS...`.

Includes are followed relative to the including file and then through
`fasm-include-path`. Flymake shows errors from included files on the
`include` line, and its folder has to be writable for the temporary copy.

The listing and disassembly read the `-s` symbols file, so they need fasm 1
and the disassembly needs GNU objdump.

With [syscall.el](https://github.com/guitmz/syscall.el) loaded, eldoc on
`syscall` or `int 0x80` names the call, taken from the last `mov eax, N`
before it.

## Hacking

```sh
make          # byte compile and test
make lint     # checkdoc and package-lint
scripts/gen-data.py fasm/source/tables.inc x86_64.xml > fasm-mode-data.el
```

The data comes from fasm's `TABLES.INC` and the
[Opcodes](https://github.com/Maratyszcza/Opcodes) database (BSD), which only
covers 64 bit, so x87 and old 32 bit instructions have no docs.
