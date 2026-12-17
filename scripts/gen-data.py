#!/usr/bin/env python3
"""Build fasm-mode-data.el.

Usage: gen-data.py TABLES.INC x86_64.xml > fasm-mode-data.el

TABLES.INC from the fasm 1 source has every mnemonic and register fasm
takes. x86_64.xml from https://github.com/Maratyszcza/Opcodes gives the
eldoc summaries.
"""

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

OPCODES_NOTICE = """Opcodes Database, 2-clause BSD license
Copyright (c) 2017 Facebook Inc.
Copyright (c) 2014-2017, Georgia Institute of Technology
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice,
   this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE
LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE."""

MAX_FORMS = 6
LINE_WIDTH = 74
NAMED_ENTRY = re.compile(r"^ db (?:\d+,)?'([a-z][^']*)'", re.M)
HANDLER_ENTRY = re.compile(
    r"^ db '([^']+)',[^\n]*\n dw (\w+)-instruction_handler", re.M
)
SYMBOL_ENTRY = re.compile(r"^ db '([^']+)',([0-9A-F]+)h,", re.M)


def table(text: str, start: str, end: str | None = None) -> str:
    """Return the table at label START, up to label END or its closing db 0."""
    rest = text[text.index(f"\n{start}:") :]
    return rest[: rest.index(f"\n{end}:") if end else rest.index("\n db 0\n")]


def words(text: str, *tables: str) -> set[str]:
    """Return the names in the zero ended TABLES."""
    return {word for name in tables for word in NAMED_ENTRY.findall(table(text, name))}


def fasm_tables(path: Path) -> dict[str, list[str]]:
    """Return the words fasm 1 knows, grouped by how they get coloured."""
    text = path.read_text(encoding="latin-1")
    groups = {
        "instructions": set(),
        "registers": set(),
        "sizes": set(),
        "directives": words(
            text, "operators", "single_operand_operators", "directive_operators"
        ),
        # equ and fix are handled inline by the preprocessor, not in a table
        "preprocessor": words(text, "preprocessor_directives", "macro_directives")
        | {"equ", "fix"},
    }
    for name, handler in HANDLER_ENTRY.findall(
        table(text, "data_directives_2", "data_directives_end")
    ):
        groups["directives" if handler == "data_file" else "sizes"].add(name)
    for name, handler in HANDLER_ENTRY.findall(
        table(text, "instructions_2", "instructions_end")
    ):
        directive = handler.endswith("_directive")
        groups["directives" if directive else "instructions"].add(name)
    for name, kind in SYMBOL_ENTRY.findall(table(text, "symbols_1", "symbols_end")):
        match kind:
            case "10" | "14":
                groups["registers"].add(name)
            case "11":
                groups["sizes"].add(name)
            # 1Fh are the EVEX decorators that only appear inside braces
            case "1F":
                pass
            case _:
                groups["directives"].add(name)
    return {key: sorted(group) for key, group in groups.items()}


def summary(insn: ET.Element) -> str:
    """Describe INSN as its summary, operand forms and ISA extensions."""
    forms = list(
        dict.fromkeys(
            ", ".join(op.get("type") for op in form.findall("Operand"))
            for form in insn.iter("InstructionForm")
        )
    )
    isas = list(dict.fromkeys(isa.get("id") for isa in insn.iter("ISA")))
    shown = [form or "no operands" for form in forms[:MAX_FORMS]]
    if len(forms) > MAX_FORMS:
        shown.append("...")
    text = f"{insn.get('summary')}.  {' | '.join(shown)}"
    return f"{text}  [{' '.join(isas)}]" if isas else text


def docs(path: Path) -> dict[str, str]:
    """Return eldoc text for every instruction in the Opcodes database."""
    return {
        insn.get("name").lower(): summary(insn) for insn in ET.parse(path).getroot()
    }


def lisp_string(s: str) -> str:
    """Quote S as a Lisp string."""
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def lisp_list(items: list[str]) -> str:
    """Return ITEMS as Lisp strings, wrapped to fit LINE_WIDTH."""
    lines, line = [], ""
    for item in map(lisp_string, items):
        if line and len(line) + len(item) > LINE_WIDTH:
            lines.append(line)
            line = ""
        line += f" {item}" if line else item
    lines.append(line)
    return "\n    ".join(lines)


TABLES = (
    ("instructions", "Mnemonics fasm 1 accepts."),
    ("registers", "Registers fasm 1 accepts."),
    ("sizes", "Size operators and data definitions."),
    ("directives", "Assembler directives, operators and format words."),
    ("preprocessor", "Preprocessor and macro directives."),
)


def render(tables: dict[str, list[str]], notes: dict[str, str]) -> str:
    """Return the whole data file."""
    notice = "\n".join(f";; {line}".rstrip() for line in OPCODES_NOTICE.splitlines())
    consts = "\n\n".join(
        f"(defconst fasm-data-{key}\n"
        f"  '({lisp_list(tables[key])})\n"
        f"  {lisp_string(doc)})"
        for key, doc in TABLES
    )
    entries = "\n".join(
        f"    ({lisp_string(name)} . {lisp_string(notes[name])})"
        for name in sorted(notes)
    )
    return f"""\
;;; fasm-mode-data.el --- Generated tables for fasm-mode -*- lexical-binding: t; -*-

;; Generated by scripts/gen-data.py.  Do not edit.
;; Keywords, mnemonics and registers come from fasm SOURCE/TABLES.INC.
;; Instruction summaries come from the Opcodes database.
;;
{notice}

;;; Code:

{consts}

(defconst fasm-data-docs
  '(
{entries}
    )
  "Instruction summaries and operand forms, keyed by mnemonic.")

(provide 'fasm-mode-data)
;;; fasm-mode-data.el ends here
"""


def main() -> None:
    """Print the data file for the paths on the command line."""
    match sys.argv[1:]:
        case [tables, opcodes]:
            data = render(fasm_tables(Path(tables)), docs(Path(opcodes)))
            sys.stdout.write(data)
        case _:
            sys.exit(__doc__)


if __name__ == "__main__":
    main()
