# fasm-mode

An Emacs major mode for [flat assembler](https://flatassembler.net) code.

This started in 2013 as a fork of Fanael Linithien's fasm-mode and has
since been rewritten over the years. Thanks Fanael for the start.

What you get:

- colours for every mnemonic and register fasm knows, plus directives, labels, numbers and the Windows header macros, each with its own face
- indentation and folding for fasm 1 and fasmg blocks, braces included
- completion, xref, imenu, outline and which-func, following your includes
- eldoc with a summary and operand forms for about 1400 instructions
- build, run and debug commands, plus Flymake for fasm 1, fasmg and fasm2
- the address and bytes of each line, and a disassembly view that follows point
- a `;` key that hops to the trailing comment and back
- syscall names in eldoc when [syscall.el](https://github.com/guitmz/syscall.el) is around
- `fasm-ts-mode` when you have the `asm` tree-sitter grammar

## Install

Needs Emacs 29.1 or newer.

With `use-package` on Emacs 30 or newer, straight from GitHub:

```elisp
(use-package fasm-mode
  :vc (:url "https://github.com/guitmz/fasm-mode" :rev :newest)
  :custom
  (fasm-command "fasm")
  (fasm-include-path '("/path/to/fasm/include")))
```

On Emacs 29, run `M-x package-vc-install` with the same URL once, then drop
the `:vc` line.

From a local clone:

```elisp
(use-package fasm-mode
  :load-path "/path/to/fasm-mode")
```

Or without `use-package`:

```elisp
(add-to-list 'load-path "/path/to/fasm-mode")
(require 'fasm-mode)
```

It opens `.fasm` and `.inc` files, plus any file with a fasm `format` line or
a quoted `include` near the top.

## Keys

| Key | Command | What it does |
| --- | --- | --- |
| `;` | `fasm-comment` | hop to the line's trailing comment, or back |
| `C-c C-o` | `fasm-visit-error-origin` | open the included file line a Flymake error points at |
| `C-c C-l` | `fasm-listing-mode` | show the address and bytes of each line |
| `C-c C-d` | `fasm-disassembly-mode` | show the disassembly next to the source |
| `C-c C-s` | `fasm-describe-syscall` | look up the syscall on this line |

`;` still types a semicolon on empty lines, in strings and in the
indentation, so commenting out code works as usual. With a prefix it kills
the comment.

Other commands worth knowing: `fasm-compile-buffer`,
`fasm-compile-and-run-buffer`, `fasm-run-output`,
`fasm-compile-and-debug-buffer`, `fasm-debug-output`, `fasm-objdump-output`,
`fasm-align-operands` and `fasm-align-comments`.

## Building and running

Tell it where fasm and your debugger live:

```elisp
(setq fasm-command "/path/to/fasm")
(setq fasm-debugger-command "fdbg") ; or "gdb --args", "lldb --"
```

Builds run `fasm SOURCE OUTPUT` and make the output executable. The output
is the source name without its extension, unless a sibling like `input.bin`
already exists.

If fasm lives somewhere awkward, use a wrapper with `build` and `run`
subcommands:

```elisp
(setq fasm-command "/path/to/wrapper")
(setq fasm-command-uses-subcommands t)
```

It gets called as `wrapper build SOURCE [OUTPUT]` and
`wrapper run OUTPUT -- ARGS...`, handy when fasm lives in a container or VM.

The disassembly view needs GNU objdump. The one macOS ships can't read raw
binaries, so install GNU binutils with `brew install binutils` and point
`fasm-objdump-command` at its objdump, or at a wrapper that runs it elsewhere.

## Includes and errors

Completion and xref follow quoted `include` paths, relative to the file
that includes them and then through `fasm-include-path`. Unsaved buffers
count, missing files are skipped and cycles are fine. Computed paths and
preprocessor conditions aren't evaluated.

```elisp
(setq fasm-include-path '("/path/to/fasm/include"))
```

Flymake assembles a temporary copy next to your file so relative includes
work, which means that folder has to be writable. An error inside an
included file shows on the `include` line with the real file and line, and
`C-c C-o` takes you there. fasmg and fasm2 can report several errors at
once and you'll see them all.

## Listing and disassembly

`fasm-listing-mode` shows each line's address and first
`fasm-listing-max-bytes` bytes at the right edge. A macro call shows
everything it expanded to. `fasm-disassembly-mode` opens a side window and
highlights where the current line's code starts.

Both read the symbols file fasm 1 writes with `-s`, so they need fasm 1.
fasmg and fasm2 don't have one. Both refresh on save. The disassembly needs
GNU objdump.

## syscall.el

Load [syscall.el](https://github.com/guitmz/syscall.el) and eldoc on a
`syscall` or `int 0x80` shows what it calls. The number comes from the last
`mov eax, 60`, `xor eax, eax` or `mov rax, SYS_exit` before it, stopping at
a label or another syscall. `syscall` uses the x64 table, `int 0x80` the x86
one. `C-c C-s` opens the full entry.

## Tree-sitter

With the `asm` grammar installed, `fasm-mode` switches to `fasm-ts-mode` by
itself. It does font-lock and basic indentation. The classic mode covers
everything else.

## Hacking

```sh
make          # byte compile and test
make lint     # checkdoc and package-lint
```

`fasm-mode-data.el` is generated from `SOURCE/TABLES.INC` in the fasm 1
source and `x86_64.xml` from the [Opcodes](https://github.com/Maratyszcza/Opcodes)
database, whose BSD notice it carries:

```sh
scripts/gen-data.py fasm/source/tables.inc x86_64.xml > fasm-mode-data.el
```

Opcodes only covers 64 bit, so x87 and old 32 bit instructions have no
eldoc summary.
