;;; fasm-mode.el --- Major mode for the flat assembler -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Guilherme Thomazi Bonicontro

;; Author: Guilherme Thomazi Bonicontro <thomazi@linux.com>
;; Version: 0.3.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: languages, assembly
;; URL: https://github.com/guitmz/fasm-mode
;; SPDX-License-Identifier: MIT

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Major mode for flat assembler code.  You get colours for every
;; mnemonic and register fasm 1 knows, indentation and folding, completion
;; and jump to definition across includes, and eldoc for instructions.
;; It also builds, runs and debugs your program, checks it with Flymake
;; (fasm 1, fasmg or fasm2) and shows the bytes and disassembly of each
;; line.  Load syscall.el too and eldoc tells you which syscall you make.
;;
;; See the README for setup.

;;; Code:

(require 'cl-lib)
(require 'compile)
(require 'flymake)
(require 'hideshow)
(require 'imenu)
(require 'subr-x)
(require 'term)
(require 'xref)
(require 'fasm-mode-data)

(defgroup fasm nil
  "Major mode for editing FASM assembly."
  :group 'languages)

(defface fasm-instruction '((t :inherit font-lock-builtin-face))
  "Face for instruction mnemonics."
  :group 'fasm)

(defface fasm-register '((t :inherit font-lock-variable-name-face))
  "Face for registers."
  :group 'fasm)

(defface fasm-type '((t :inherit font-lock-type-face))
  "Face for sizes and data definitions."
  :group 'fasm)

(defface fasm-directive '((t :inherit font-lock-keyword-face))
  "Face for assembler directives and operators."
  :group 'fasm)

(defface fasm-preprocessor '((t :inherit font-lock-preprocessor-face))
  "Face for preprocessor directives."
  :group 'fasm)

(defface fasm-macro '((t :inherit font-lock-preprocessor-face))
  "Face for the macros of the fasm Windows headers, such as invoke and proc."
  :group 'fasm)

(defface fasm-label '((t :inherit font-lock-function-name-face))
  "Face for labels and macro names."
  :group 'fasm)

(defface fasm-constant '((t :inherit font-lock-constant-face))
  "Face for numbers and constants."
  :group 'fasm)

(defface fasm-listing '((t :inherit shadow))
  "Face for addresses and bytes shown by `fasm-listing-mode'."
  :group 'fasm)

(defvar fasm-mode-syntax-table
  (let ((table (make-syntax-table)))
    ;; Names can hold these too.
    (dolist (char '(?_ ?. ?$ ?@ ?? ?! ?% ?^))
      (modify-syntax-entry char "_" table))
    ;; These split names apart, and fasm strings have no escapes.
    (dolist (char '(?\\ ?+ ?- ?* ?/ ?= ?< ?> ?| ?& ?~ ?# ?`))
      (modify-syntax-entry char "." table))
    (modify-syntax-entry ?' "\"" table)
    (modify-syntax-entry ?\; "<" table)
    (modify-syntax-entry ?\n ">" table)
    table)
  "Syntax table for `fasm-mode'.")

(defvar-keymap fasm-mode-map
  :doc "Keymap for `fasm-mode'."
  ";" #'fasm-comment
  "C-c C-o" #'fasm-visit-error-origin
  "C-c C-l" #'fasm-listing-mode
  "C-c C-d" #'fasm-disassembly-mode
  "C-c C-s" #'fasm-describe-syscall)

(defcustom fasm-basic-offset 2
  "How many columns a block indents its body."
  :type 'integer
  :group 'fasm)

(defcustom fasm-command "fasm"
  "Command that assembles a source, called as COMMAND SOURCE OUTPUT."
  :type 'string
  :group 'fasm)

(defcustom fasm-command-uses-subcommands nil
  "Non-nil if `fasm-command' is a wrapper with build and run subcommands.
It then gets called as COMMAND build SOURCE [OUTPUT] and
COMMAND run OUTPUT -- ARGS, which is handy for containers or VMs."
  :type 'boolean
  :group 'fasm)

(defcustom fasm-debugger-command
  "fdbg"
  "Debugger for `fasm-debug-output', fixed arguments included.
For example \"fdbg\", \"gdb --args\" or \"lldb --\"."
  :type 'string
  :group 'fasm)

(defcustom fasm-objdump-command "objdump"
  "The objdump for `fasm-objdump-output' and `fasm-disassembly-mode'.
Fixed arguments are fine, like \"objdump --no-show-raw-insn\"."
  :type 'string
  :group 'fasm)

(defcustom fasm-enable-flymake t
  "Turn on `flymake-mode' in FASM buffers."
  :type 'boolean
  :group 'fasm)

(defcustom fasm-align-comment-column 32
  "Column where trailing comments go."
  :type 'integer
  :group 'fasm)

(defcustom fasm-listing-max-bytes 8
  "How many bytes `fasm-listing-mode' shows per line at most."
  :type 'integer
  :group 'fasm)

(defconst fasm-imenu-generic-expression
  `(("Sections" "^[ \t]*section[ \t]+\\([^ \t;]+\\)" 1)
    ("Labels" "^[ \t]*\\([[:word:]_$@~?!][[:word:]_.$@~?!]*\\):" 1)
    ("Local Labels" "^[ \t]*\\(\\.[[:word:]_.$@~?!]+\\):" 1)
    ("Macros" "^[ \t]*macro[ \t]+\\([[:word:]_.$@~?!]+\\)" 1)
    ("Structures" "^[ \t]*struc[ \t]+\\([[:word:]_.$@~?!]+\\)" 1)
    ("Fields" ,(concat "^[ \t]*\\(\\.[[:word:]_.$@~?!]+\\)[ \t]+"
                       (regexp-opt fasm-data-sizes 'symbols))
     1))
  "Imenu expressions for `fasm-mode'.")

(defconst fasm--definition-regexp
  (let ((name "\\(?1:[[:word:]_.$@~?!]+\\)"))
    (concat "^[ \t]*\\(?:\\(?:macro\\|struct?\\|proc\\|label\\)[ \t]+" name
            "\\|" name "\\(?:\\s-*[:=]\\|\\s-+\\(?:equ\\|fix\\|du\\|[dr][bwdpfqt]\\)\\_>\\)\\)"))
  "Regexp matching definitional forms understood by xref.")

(defconst fasm--nonlocal-label-regexp
  (rx line-start
      (* (in " " "\t"))
      (group (not (in "." " " "\t" "\n"))
             (* (or (syntax word) (syntax symbol))))
      ":")
  "Regexp matching non-local labels, indented or not.")

(defconst fasm--eldoc-table
  '(("section" . "section name attrs...: declare an output section.")
    ("format" . "format target: choose output format such as ELF/PE/COFF.")
    ("macro" . "macro name args...: define a reusable macro block.")
    ("struc" . "struc name: define a structure template.")
    ("include" . "include 'file': include another source file.")
    ("match" . "match pattern, text: pattern-match text in the preprocessor.")
    ("local" . "local a, b: declare macro-local symbols.")
    ("equ" . "name equ value: define a symbolic constant."))
  "Short documentation strings used by `fasm-eldoc-function'.")

(defconst fasm--block-opening-keywords
  '("if" "while" "repeat" "virtual" "data"
    ;; fasmg closes these with end, fasm 1 wraps them in braces.
    "macro" "struc" "rept" "irp" "irps" "irpv" "match" "postpone"
    "iterate" "namespace" "calminstruction"
    ;; Macros from the fasm Windows headers.
    "proc" "struct" "union" "locals" "frame" ".if" ".while" ".repeat")
  "Words that start a block.")

(defconst fasm--block-middle-keywords
  '("else" ".else" ".elseif")
  "Words that end one branch of a block and start the next.")

(defconst fasm--block-closing-keywords
  '("end" "endp" "ends" "endl" "endf" ".endif" ".endw" ".until")
  "Words that end a block.")

(defconst fasm--windows-macros
  '("invoke" "cinvoke" "stdcall" "ccall" "comcall" "cominvk" "proc" "endp"
    "uses" "locals" "endl" "frame" "endf" "struct" "union" "ends" "import"
    "library" "interface" ".if" ".elseif" ".else" ".endif" ".while" ".endw"
    ".repeat" ".until" ".code" ".data" ".end")
  "Macros from the fasm Windows headers.")

(defconst fasm-font-lock-keywords
  (let ((name "\\(\\(?:\\sw\\|\\s_\\)+\\)"))
    `((,(concat "^[ \t]*" name ":") 1 'fasm-label)
      (,(concat "\\_<\\(?:macro\\|struc\\)[ \t]+" name) 1 'fasm-label)
      (,(concat "^[ \t]*" name "[ \t]*\\(?:=\\|\\_<\\(?:equ\\|fix\\)\\_>\\)")
       1 'fasm-constant)
      ;; Struct fields like .x dd ?
      (,(concat "^[ \t]*\\(\\." name "\\)[ \t]+"
                (regexp-opt fasm-data-sizes 'symbols))
       1 font-lock-variable-name-face)
      ;; Macro parameters and local names
      (,(concat "^[ \t]*\\(?:macro[ \t]+\\(?:\\sw\\|\\s_\\)+\\|local\\)"
                "[ \t]+\\([^;{\n]+\\)")
       1 font-lock-variable-name-face)
      (,(regexp-opt fasm-data-instructions 'symbols) . 'fasm-instruction)
      (,(regexp-opt fasm-data-registers 'symbols) . 'fasm-register)
      (,(regexp-opt fasm-data-sizes 'symbols) . 'fasm-type)
      (,(regexp-opt fasm-data-preprocessor 'symbols) . 'fasm-preprocessor)
      (,(regexp-opt fasm--windows-macros 'symbols) . 'fasm-macro)
      (,(regexp-opt fasm-data-directives 'symbols) . 'fasm-directive)
      ;; 0x1f, $1f, 1fh, 1010b, 17o, 42 and 1.5e3
      (,(rx symbol-start
            (or (seq (or "0x" "$") (+ hex))
                (seq digit (* hex) (in "hH"))
                (seq (+ (in "01")) (in "bB"))
                (seq (+ (in "0-7")) (in "oOqQ"))
                (seq (+ digit) (? "." (* digit))
                     (? (in "eE") (? (in "+-")) (+ digit))))
            symbol-end)
       . 'fasm-constant)
      ("\\_<\\?\\_>" . 'fasm-constant)
      ("[][]" . 'fasm-instruction)))
  "Font lock rules for `fasm-mode'.")

(defun fasm--line-code ()
  "Return the code on this line, without indentation or comment."
  (save-excursion
    (end-of-line)
    (let ((end (or (nth 8 (syntax-ppss)) (point))))
      (back-to-indentation)
      (string-trim-right
       (buffer-substring-no-properties (point) (max (point) end))))))

(defun fasm--first-word (code)
  "Return the first word of CODE in lower case, or nil."
  (when (string-match "\\`[^ \t,{}]+" code)
    (downcase (match-string 0 code))))

(defun fasm--opens-block-p (code)
  "Return non-nil if the line CODE leaves a block open."
  (and (not (string-search "}" code))
       (or (string-suffix-p "{" code)
           (member (fasm--first-word code)
                   (append fasm--block-opening-keywords
                           fasm--block-middle-keywords)))))

(defun fasm--dedents-p (code)
  "Return non-nil if the line CODE sits one level left of its body."
  (or (string-match-p "\\`\\\\?[{}]" code)
      (member (fasm--first-word code)
              (append fasm--block-middle-keywords
                      fasm--block-closing-keywords))))

(defun fasm--stays-put-p (code)
  "Return non-nil if the line CODE often sits left of the code around it."
  (string-match-p (concat fasm--definition-regexp
                          "\\|^\\(?:section\\|segment\\|include\\)\\_>")
                  code))

(defun fasm--indentation ()
  "Return the column this line should be indented to."
  (let* ((code (fasm--line-code))
         (own (current-indentation))
         (column
          (save-excursion
            (catch 'found
              (while (zerop (forward-line -1))
                (let ((above (fasm--line-code))
                      (column (current-indentation)))
                  (unless (string-empty-p above)
                    (throw 'found
                           (cond ((fasm--opens-block-p above)
                                  (+ column fasm-basic-offset))
                                 ((fasm--stays-put-p code)
                                  (if (fasm--stays-put-p above) column own))
                                 ((string-suffix-p ":" above)
                                  (+ column fasm-basic-offset))
                                 (t column))))))
              0))))
    (max 0 (if (fasm--dedents-p code)
               (- column fasm-basic-offset)
             column))))

(defun fasm-indent-line ()
  "Indent this line as FASM code."
  (interactive)
  (let ((column (fasm--indentation)))
    (if (<= (current-column) (current-indentation))
        (indent-line-to column)
      (save-excursion (indent-line-to column)))))

(defcustom fasm-include-path nil
  "Directories searched after the source directory for literal includes."
  :type '(repeat directory)
  :group 'fasm)

(defun fasm--resolve-include (name directory)
  "Return the readable file that include NAME refers to from DIRECTORY.
Look in DIRECTORY first, then in `fasm-include-path'."
  (seq-find #'file-readable-p
            (mapcar (lambda (dir) (expand-file-name name dir))
                    (cons directory (mapcar #'expand-file-name fasm-include-path)))))

(defconst fasm--include-regexp "^[ \t]*include[ \t]+['\"]\\([^'\"\n]+\\)['\"]"
  "Regexp matching a literal include, with the path in group 1.")

(defun fasm--map-source-buffers (function &optional file)
  "Call FUNCTION in this buffer, or FILE, and every source it includes.
Only quoted literal paths are followed.  Missing files are skipped and
each file is visited once, so include cycles are fine."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-labels
        ((visit (file)
           (if-let* ((existing (find-buffer-visiting file)))
               (with-current-buffer existing (walk))
             (with-temp-buffer
               (insert-file-contents file)
               (setq buffer-file-name file)
               ;; Or killing the temp buffer asks to save it.
               (set-buffer-modified-p nil)
               (set-syntax-table fasm-mode-syntax-table)
               (walk))))
         (walk ()
           (let ((key (if buffer-file-name
                          (file-truename buffer-file-name)
                        (current-buffer))))
             (unless (gethash key seen)
               (puthash key t seen)
               (save-excursion
                 (funcall function)
                 (goto-char (point-min))
                 (let ((directory (if buffer-file-name
                                      (file-name-directory buffer-file-name)
                                    default-directory))
                       files)
                   (while (re-search-forward fasm--include-regexp nil t)
                     (when-let* ((file (fasm--resolve-include
                                        (match-string-no-properties 1) directory)))
                       (push file files)))
                   (mapc #'visit (nreverse files))))))))
      (if file (visit file) (walk)))))

(defun fasm--include-line-leading-to (target)
  "Return the line of this buffer's include that leads to file TARGET.
The include may reach it through other includes."
  (save-excursion
    (goto-char (point-min))
    (let ((name (file-name-nondirectory target))
          (directory (if buffer-file-name
                         (file-name-directory buffer-file-name)
                       default-directory))
          line)
      (while (and (not line) (re-search-forward fasm--include-regexp nil t))
        (let* ((here (line-number-at-pos))
               (path (match-string-no-properties 1))
               (file (fasm--resolve-include path directory)))
          (if (equal (file-name-nondirectory path) name)
              (setq line here)
            (when file
              (save-excursion
              (fasm--map-source-buffers
               (lambda ()
                 (when (equal (file-name-nondirectory buffer-file-name) name)
                     (setq line here)))
                 file))))))
      line)))

(defun fasm--buffer-symbols ()
  "Return identifiers defined in this buffer and its included sources."
  (let (symbols)
    (fasm--map-source-buffers
     (lambda ()
       (goto-char (point-min))
       (while (re-search-forward fasm--definition-regexp nil t)
         (push (match-string-no-properties 1) symbols))))
    (nreverse (delete-dups symbols))))

(defun fasm--current-global-label ()
  "Return the nearest enclosing non-local label name."
  (save-excursion
    (when (re-search-backward fasm--nonlocal-label-regexp nil t)
      (match-string-no-properties 1))))

(defun fasm--local-label-targets (label)
  "Return xref targets for local LABEL near the current global label."
  (save-excursion
    (let ((anchor (fasm--current-global-label))
          matches)
      (when anchor
        (re-search-backward
         (rx line-start (* (in " " "\t")) (literal anchor) ":")
         nil t)
        (forward-line 1)
        (while (and (not (eobp))
                    (not (looking-at-p fasm--nonlocal-label-regexp)))
          (when (looking-at (concat "^[ \t]*\\(" (regexp-quote label) "\\):"))
            (push (xref-make label
                             (xref-make-buffer-location
                              (current-buffer)
                              (match-beginning 1)))
                  matches))
          (forward-line 1)))
      (nreverse matches))))

(defun fasm--macro-args-at-point ()
  "Return arguments and locals of the macro enclosing point."
  (save-excursion
    (let ((pos (point))
          ;; Drops defaults and marks, so [a*] gives a.
          (separator "\\(?:[:=][^,\n]*\\|[], \t*&[]\\)+")
          args)
      (when (re-search-backward
             (rx line-start
                 (* (in " " "\t"))
                 "macro"
                 (+ (in " " "\t"))
                 (+ (or (syntax word) (syntax symbol)))
                 (? (+ (in " " "\t")) (group (+ (not (in "{;\n"))))))
             nil t)
        (let ((header (match-string-no-properties 1))
              (end (save-excursion (fasm-forward-sexp) (point))))
          (when (> end pos)
            (setq args (split-string (or header "") separator t))
            (while (re-search-forward
                    (rx line-start (* (in " " "\t")) "local" (+ (in " " "\t"))
                        (group (+ (not (in ";\n")))))
                    end t)
              (setq args (append args (split-string (match-string-no-properties 1)
                                                    separator t)))))))
      (delete-dups args))))

(defun fasm--struct-fields ()
  "Return structure field names defined in the buffer."
  (save-excursion
    (goto-char (point-min))
    (let (fields)
      (while (re-search-forward
              (rx line-start (* (in " " "\t"))
                  (group "." (+ (or (syntax word) (syntax symbol))))
                  (+ (in " " "\t"))
                  (regexp (regexp-opt fasm-data-sizes 'symbols)))
              nil t)
        (push (match-string-no-properties 1) fields))
      (nreverse (delete-dups fields)))))

(defconst fasm--keyword-kinds
  (let ((kinds (make-hash-table :test #'equal)))
    ;; Earlier groups win, so the instruction `or' isn't an operator.
    (pcase-dolist (`(,kind . ,words)
                   `((instruction . ,fasm-data-instructions)
                     (register . ,fasm-data-registers)
                     (size . ,fasm-data-sizes)
                     (macro . ,fasm--windows-macros)
                     (directive . ,(append fasm-data-preprocessor
                                           fasm-data-directives
                                           fasm--block-opening-keywords
                                           fasm--block-middle-keywords
                                           fasm--block-closing-keywords))))
      (dolist (word words)
        (unless (gethash word kinds)
          (puthash word kind kinds))))
    kinds)
  "What each fasm keyword is, for completion.")

(defconst fasm--company-kinds
  '((instruction . function) (register . variable) (size . keyword)
    (macro . macro) (directive . keyword) (symbol . constant)
    (argument . variable) (field . field))
  "Completion kinds, the icons corfu and company show, for each word kind.")

(defun fasm-completion-at-point ()
  "Complete keywords, mnemonics, registers and symbols at point.
Candidates carry their kind and, for instructions, their summary."
  (when-let* ((bounds (bounds-of-thing-at-point 'symbol)))
    (let ((kinds (make-hash-table :test #'equal)))
      (dolist (group `((symbol . ,(fasm--buffer-symbols))
                       (field . ,(fasm--struct-fields))
                       (argument . ,(fasm--macro-args-at-point))))
        (dolist (word (cdr group))
          (puthash word (car group) kinds)))
      (let ((kind (lambda (word)
                    (or (gethash word kinds) (gethash word fasm--keyword-kinds))))
            (doc (lambda (word) (cdr (assoc word fasm-data-docs)))))
        (list (car bounds) (cdr bounds)
              (append (hash-table-keys kinds) (hash-table-keys fasm--keyword-kinds))
              :exclusive 'no
              :annotation-function
              (lambda (word) (format " %s" (funcall kind word)))
              :company-kind
              (lambda (word) (alist-get (funcall kind word) fasm--company-kinds))
              :company-docsig
              (lambda (word)
                (when-let* ((text (funcall doc word)))
                  (car (split-string text "\\.  "))))
              :company-doc-buffer
              (lambda (word)
                (when-let* ((text (funcall doc word)))
                  (with-current-buffer (get-buffer-create " *fasm-doc*")
                    (erase-buffer)
                    (insert word "\n\n" text)
                    (current-buffer)))))))))

(defun fasm--default-output-file ()
  "Infer a likely output filename for the current buffer."
  (when buffer-file-name
    (let* ((base (file-name-sans-extension buffer-file-name))
           ;; A source without an extension must not be its own output.
           (candidates (remove buffer-file-name
                               (list base
                                     (concat base ".bin")
                                     (concat base ".o")
                                     (concat base ".obj")
                                     (concat base ".exe")))))
      (or (seq-find #'file-exists-p candidates)
          (car candidates)))))

(defun fasm--command-string (&rest args)
  "Build a shell-safe command string from ARGS."
  (string-join (mapcar #'shell-quote-argument (delq nil args)) " "))

(defun fasm--tool-command-string (command &rest args)
  "Build a shell-safe command string from COMMAND and ARGS.
COMMAND may include its own fixed arguments."
  (apply #'fasm--command-string
         (append (split-string-and-unquote command)
                 (delq nil args))))

(defun fasm--chain-command-string (&rest commands)
  "Join COMMANDS with shell `&&'."
  (string-join (delq nil commands) " && "))

(defun fasm--normalize-path (path)
  "Expand PATH to an absolute filename when non-nil."
  (when path
    (expand-file-name path)))

(defun fasm--compile-command-string (input output)
  "Return the compile command string for INPUT and OUTPUT."
  ;; Always name the output, since fasm adds .o, .exe or .bin on its own.
  (let ((program (fasm--normalize-path output)))
    (fasm--chain-command-string
     (fasm--tool-command-string fasm-command
                                (and fasm-command-uses-subcommands "build")
                                (fasm--normalize-path input)
                                program)
     (format "chmod +x %s" (shell-quote-argument program)))))

(defun fasm--compile-run-command-string (input output &optional args)
  "Return the compile-and-run command string for INPUT, OUTPUT, and ARGS."
  (fasm--chain-command-string
   (fasm--compile-command-string input output)
   (fasm--run-output-command-string output args)))

(defun fasm--run-output-command-string (output &optional args)
  "Return the run command string for OUTPUT and ARGS."
  (let ((program (fasm--normalize-path output))
        (parts (split-string-and-unquote (or args ""))))
    (if fasm-command-uses-subcommands
        (apply #'fasm--tool-command-string fasm-command "run" program "--" parts)
      (let ((quoted-program (shell-quote-argument program)))
        (string-trim
         (format "exec %s%s"
                 quoted-program
                 (if parts
                     (concat " "
                             (mapconcat #'shell-quote-argument parts " "))
                   "")))))))

(defun fasm--compile-debug-command-string (input output &optional args)
  "Return the compile-and-debug command string for INPUT, OUTPUT, and ARGS."
  (fasm--chain-command-string
   (fasm--compile-command-string input output)
   (fasm--debug-output-command-string output args)))

(defun fasm--debug-output-command-string (output &optional args)
  "Return the debug command string for OUTPUT and ARGS."
  (apply #'fasm--tool-command-string
         fasm-debugger-command
         (fasm--normalize-path output)
         (split-string-and-unquote (or args ""))))

(defun fasm--read-run-args ()
  "Prompt for runtime arguments."
  (read-string "Program args: "))

(defun fasm--start-term-command (buffer-name command)
  "Run COMMAND in an interactive terminal buffer named BUFFER-NAME."
  (let* ((shell (or explicit-shell-file-name shell-file-name
                    (getenv "SHELL")
                    "/bin/sh"))
         (buffer (ansi-term shell buffer-name)))
    (with-current-buffer buffer
      (term-char-mode)
      (goto-char (point-max))
      (term-send-raw-string (concat command "\n")))
    (pop-to-buffer buffer)
    buffer))

(defun fasm-set-compile-command ()
  "Set a buffer-local `compile-command' for the current FASM source."
  (interactive)
  (unless buffer-file-name
    (user-error "Buffer is not visiting a file"))
  (setq-local compile-command
              (fasm--compile-command-string
               buffer-file-name
               (fasm--default-output-file))))

(defun fasm-compile-buffer ()
  "Compile the current buffer with `fasm-command'."
  (interactive)
  (unless buffer-file-name
    (user-error "Buffer is not visiting a file"))
  (save-buffer)
  (fasm-set-compile-command)
  (compile compile-command))

(defun fasm-compile-and-run-buffer (args)
  "Compile the current buffer and run the produced output with ARGS."
  (interactive (list (fasm--read-run-args)))
  (unless buffer-file-name
    (user-error "Buffer is not visiting a file"))
  (save-buffer)
  (let ((output (fasm--default-output-file)))
    (compilation-start
     (fasm--compile-run-command-string buffer-file-name output args)
     'compilation-mode
     (lambda (_) "*fasm-run*"))))

(defun fasm--read-output-file ()
  "Read an output file path, defaulting to the current source output."
  (fasm--normalize-path
   (read-file-name "Output file: "
                   (or (and buffer-file-name (file-name-directory buffer-file-name))
                       default-directory)
                   (fasm--default-output-file)
                   t)))

(defun fasm-run-output (file args)
  "Run FILE with ARGS using `fasm-command'."
  (interactive (list (fasm--read-output-file)
                     (fasm--read-run-args)))
  (compilation-start
   (fasm--run-output-command-string file args)
   'compilation-mode
   (lambda (_) "*fasm-output-run*")))

(defun fasm-compile-and-debug-buffer (args)
  "Compile the current buffer and debug the produced output with ARGS."
  (interactive (list (fasm--read-run-args)))
  (unless buffer-file-name
    (user-error "Buffer is not visiting a file"))
  (save-buffer)
  (let ((output (fasm--default-output-file)))
    (fasm--start-term-command
     "*fasm-debug*"
     (fasm--compile-debug-command-string buffer-file-name output args))))

(defun fasm-debug-output (file args)
  "Debug FILE with ARGS using `fasm-command'."
  (interactive (list (fasm--read-output-file)
                     (fasm--read-run-args)))
  (fasm--start-term-command
   "*fasm-debug*"
   (fasm--debug-output-command-string file args)))

(defun fasm-objdump-output (file)
  "Run `fasm-objdump-command' on FILE in compilation mode."
  (interactive (list (fasm--read-output-file)))
  (compilation-start
   (fasm--tool-command-string fasm-objdump-command "-d" "-M" "intel"
                              (fasm--normalize-path file))
   'compilation-mode
   (lambda (_) "*fasm-objdump*")))

(defun fasm--line-only-keyword-p ()
  "Return non-nil when the current line only contains a dedenting keyword."
  (save-excursion
    (back-to-indentation)
    (looking-at
     (rx (or (seq (or "else" "end") symbol-end) (seq (? "\\") (in "{}")))
         (* (in " " "\t"))
         (? ";" (* nonl))
         line-end))))

(defun fasm--post-self-insert-electric-indent ()
  "Dedent `else', `end' and brace lines after they are typed."
  (when (and (not (minibufferp))
             (memq last-command-event '(?d ?e ?{ ?}))
             (fasm--line-only-keyword-p))
    (indent-according-to-mode)))

(defun fasm-eldoc-function (&rest _)
  "Return a short documentation string for the symbol at point."
  (when-let* ((symbol (thing-at-point 'symbol t)))
    (let ((key (downcase symbol)))
      (or (and (member key '("syscall" "int")) (fasm--syscall-eldoc))
          (when-let* ((doc (cdr (assoc key fasm-data-docs))))
            (concat (propertize key 'face 'fasm-instruction) "  " doc))
          (cdr (assoc key fasm--eldoc-table))
          (when (member symbol (fasm--macro-args-at-point))
            (format "%s: macro argument in scope." symbol))))))

(defun fasm-outline-level ()
  "Compute outline level for FASM constructs."
  (save-excursion
    (back-to-indentation)
    (cond
     ((looking-at-p (rx (or "section" "segment" "struc" "macro") symbol-end)) 1)
     ((looking-at-p (rx (+ (or (syntax word) (syntax symbol))) ":")) 2)
     (t 3))))

(defun fasm--xref-backend ()
  "Return the xref backend of `fasm-mode'."
  'fasm)

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql fasm)))
  "Return the symbol at point."
  (thing-at-point 'symbol t))

(defun fasm--xref-matches (pattern &optional exact)
  "Find definitions matching PATTERN in this source and its includes.
When EXACT is non-nil, match the complete identifier."
  (let ((origin (current-buffer)) matches)
    (fasm--map-source-buffers
     (lambda ()
       (goto-char (point-min))
       (while (re-search-forward fasm--definition-regexp nil t)
         (let ((identifier (match-string-no-properties 1))
               (position (match-beginning 1)))
           (when (if exact (equal identifier pattern)
                   (string-match-p pattern identifier))
             (push (xref-make
                    identifier
                    (if (eq (current-buffer) origin)
                        (xref-make-buffer-location origin position)
                      (save-excursion
                        (goto-char position)
                        (xref-make-file-location buffer-file-name
                                                 (line-number-at-pos)
                                                 (current-column)))))
                   matches))))))
    (nreverse matches)))

(cl-defmethod xref-backend-definitions ((_backend (eql fasm)) identifier)
  "Return the definitions of IDENTIFIER in this source and its includes."
  (if (string-prefix-p "." identifier)
      (fasm--local-label-targets identifier)
    (fasm--xref-matches identifier t)))

(cl-defmethod xref-backend-apropos ((_backend (eql fasm)) pattern)
  "Return the definitions whose names match the regexp PATTERN."
  (fasm--xref-matches pattern))

(defun fasm-beginning-of-defun (&optional arg)
  "Move to the beginning of the current or previous definition.
With ARG, move backward ARG definitions."
  (interactive "p")
  (let ((count (or arg 1)))
    (if (< count 0)
        (fasm-end-of-defun (- count))
      (dotimes (_ count)
        (re-search-backward
         (rx line-start
             (* (in " " "\t"))
             (or "section" "macro" "struc"
                 (seq (+ (or (syntax word) (syntax symbol))) ":")))
         nil 'move)))))

(defun fasm-end-of-defun (&optional arg)
  "Move to the end of the current or next definition.
With ARG, move forward ARG definitions."
  (interactive "p")
  (let ((count (or arg 1)))
    (if (< count 0)
        (fasm-beginning-of-defun (- count))
      (dotimes (_ count)
        (fasm-beginning-of-defun 1)
        (forward-line 1)
        (while (and (not (eobp))
                    (not (looking-at-p
                          (rx line-start
                              (* (in " " "\t"))
                              (or "section" "macro" "struc"
                                  (seq (+ (or (syntax word) (syntax symbol))) ":"))))))
          (forward-line 1))
        (unless (bobp)
          (forward-line -1)
          (end-of-line))))))

(defun fasm-current-defun ()
  "Return the current section, macro, structure, or label name."
  (save-excursion
    (when (re-search-backward
           (rx line-start
               (* (in " " "\t"))
               (or (seq "section" (+ (in " " "\t")) (group (+ (not (in " " "\t" ";")))))
                   (seq (or "macro" "struc") (+ (in " " "\t"))
                        (group (+ (or (syntax word) (syntax symbol)))))
                   (seq (group (+ (or (syntax word) (syntax symbol)))) ":")))
           nil t)
      (or (match-string-no-properties 1)
          (match-string-no-properties 2)
          (match-string-no-properties 3)))))

(defun fasm--assemble-copy (name symbols callback)
  "Assemble a copy of this buffer next to its file, in process NAME.
Next to it so relative includes still work.  With SYMBOLS, fasm 1 also
writes a symbols file.  When done, CALLBACK gets the process, the output
text, the copy, the binary and the symbols file, then they all get
deleted."
  (let* ((source (current-buffer))
         (default-directory (file-name-directory buffer-file-name))
         (copy (make-temp-file (expand-file-name ".fasm-" default-directory) nil ".asm"))
         (output (concat copy ".out"))
         (fas (concat copy ".fas"))
         (log (generate-new-buffer (format " *%s*" name)))
         (cleanup (lambda ()
                    (when (buffer-live-p log) (kill-buffer log))
                    (dolist (file (list copy output fas))
                      (ignore-errors (delete-file file))))))
    (let ((coding-system-for-write buffer-file-coding-system))
      (without-restriction (write-region nil nil copy nil 'silent)))
    (condition-case err
        (make-process
         :name name :noquery t :buffer log :connection-type 'pipe
         :command (append (split-string-and-unquote fasm-command)
                          (and fasm-command-uses-subcommands '("build"))
                          (list copy output)
                          (and symbols (list "-s" fas)))
         :sentinel
         (lambda (proc _event)
           (when (memq (process-status proc) '(exit signal))
             (unwind-protect
                 (when (buffer-live-p source)
                   (with-current-buffer source
                     (without-restriction
                       (funcall callback proc
                                (with-current-buffer log (buffer-string))
                                copy output fas))))
               (funcall cleanup)))))
      (error (funcall cleanup)
             (signal (car err) (cdr err))))))

(defun fasm--flymake-diagnostics (output main)
  "Return Flymake diagnostics for compiler OUTPUT on file MAIN.
fasm 1 stops at the first error, fasmg and fasm2 can report several."
  (let ((case-fold-search t)
        (start 0)
        diags)
    (while (string-match "^\\(?:custom \\)?error: \\(.*\\)" output start)
      (let ((message (match-string 1 output))
            (locations (substring output start (match-beginning 0))))
        (setq start (match-end 0))
        (push (fasm--flymake-diagnostic locations message main) diags)))
    (delq nil (nreverse diags))))

(defun fasm--flymake-diagnostic (locations message main)
  "Return a diagnostic for MESSAGE at the first line of MAIN in LOCATIONS.
An error in an included file goes on the include line and names the
real spot, so `fasm-visit-error-origin' can jump there."
  (let ((start 0) line other)
    (while (and (not line)
                (string-match "^\\(.+?\\) \\[\\([0-9]+\\)\\].*:$" locations start))
      (setq start (match-end 0))
      (let ((file (match-string 1 locations))
            (number (string-to-number (match-string 2 locations))))
        (if (string= (file-name-nondirectory file) main)
            (setq line number)
          (setq other (or other (cons file number))))))
    (when (and other (not line))
      (setq message (format "%s (%s:%d)" message (car other) (cdr other))
            line (or (fasm--include-line-leading-to (car other)) 1)))
    (when-let* ((region (flymake-diag-region (current-buffer) (or line 1))))
      (flymake-make-diagnostic (current-buffer) (car region) (cdr region)
                               :error message))))

(defun fasm-visit-error-origin ()
  "Jump to the included file line the Flymake error here points at."
  (interactive)
  (let ((origin (seq-some
                 (lambda (diag)
                   (let ((text (flymake-diagnostic-text diag)))
                     (and (string-match "(\\([^()]+\\):\\([0-9]+\\))\\'" text)
                          (cons (match-string 1 text)
                                (string-to-number (match-string 2 text))))))
                 (flymake-diagnostics (line-beginning-position) (line-end-position)))))
    (unless origin
      (user-error "No error from an included file on this line"))
    (find-file-other-window
     (or (fasm--resolve-include (car origin) default-directory)
         (user-error "Cannot find %s" (car origin))))
    (goto-char (point-min))
    (forward-line (1- (cdr origin)))))

(defvar-local fasm--flymake-process nil
  "Compiler process for this buffer's current Flymake check.")

(defun fasm--flymake-cancel ()
  "Cancel this buffer's outstanding compiler check."
  (when (process-live-p fasm--flymake-process)
    (delete-process fasm--flymake-process))
  (setq fasm--flymake-process nil))

(defun fasm-flymake-backend (report-fn &rest _args)
  "Check this buffer with `fasm-command' and pass the result to REPORT-FN.
The command may include fixed arguments."
  (fasm--flymake-cancel)
  (let ((program (car (split-string-and-unquote fasm-command))))
    (if (not (and buffer-file-name program (executable-find program)))
        (funcall report-fn nil)
      (setq fasm--flymake-process
            (fasm--assemble-copy
             "fasm-flymake" nil
             (lambda (proc log copy _output _fas)
               (when (eq proc fasm--flymake-process)
                 (setq fasm--flymake-process nil)
                 (when (eq (process-status proc) 'exit)
                   (funcall report-fn (fasm--flymake-diagnostics
                                       log (file-name-nondirectory copy)))))))))))

(defun fasm-comment (&optional arg)
  "Hop to this line's trailing comment, or back from it.
On empty lines and in the indentation it just types a semicolon.
With ARG, kill the comment instead."
  (interactive "*P")
  (let ((state (syntax-ppss))
        (code (save-excursion (back-to-indentation) (not (looking-at-p ";\\|$")))))
    (cond (arg (comment-kill nil))
          ((or (not code) (nth 3 state) (<= (current-column) (current-indentation)))
           (self-insert-command 1 ?\;))
          ((nth 4 state)
           (when (mark t)
             (goto-char (mark t))
             (pop-mark)))
          (t (push-mark)
             (comment-indent)
             (when (and (eolp) (stringp comment-padding))
               (insert comment-padding))))))

;;; syscall.el integration

(declare-function syscall--ready-p "ext:syscall")
(declare-function syscall-ensure-data "ext:syscall")
(declare-function syscall-find "ext:syscall")
(declare-function syscall-find-number "ext:syscall")
(declare-function syscall-lookup-number "ext:syscall")
(declare-function syscall-signature "ext:syscall")

(defun fasm--parse-number (text)
  "Return the integer TEXT spells in FASM syntax, or nil."
  (let ((case-fold-search t))
    (cond ((string-match "\\`\\(?:0x\\|\\$\\)\\([0-9a-f]+\\)\\'" text)
           (string-to-number (match-string 1 text) 16))
          ((string-match "\\`\\([0-9][0-9a-f]*\\)h\\'" text)
           (string-to-number (match-string 1 text) 16))
          ((string-match "\\`[0-9]+\\'" text)
           (string-to-number text)))))

(defun fasm--syscall-at-point ()
  "Return (ARCH . NUMBER) or (ARCH . NAME) for the syscall on this line.
The number comes from the last `mov eax, 60', `xor eax, eax' or
`mov rax, SYS_exit' before it, up to a label or another syscall.
`syscall' means x64 and `int 0x80' means x86."
  (save-excursion
    (back-to-indentation)
    (let* ((case-fold-search t)
           (arch (cond ((looking-at-p "syscall\\_>") "x64")
                       ((looking-at-p "int[ \t]+\\(?:0x80\\|80h\\|\\$80\\)\\_>") "x86")))
           (stop (concat fasm--nonlocal-label-regexp "\\|^[ \t]*\\(?:syscall\\|int\\)\\_>"))
           (load "^[ \t]*\\(?:mov[ \t]+[er]?ax[ \t]*,[ \t]*\\([^ \t;\n]+\\)\\|xor[ \t]+\\([er]?ax\\)[ \t]*,[ \t]*\\2\\_>\\)"))
      (when arch
        (catch 'found
          (while (and (zerop (forward-line -1)) (not (looking-at-p stop)))
            (when (looking-at load)
              (let ((value (if (match-beginning 2) "0" (match-string-no-properties 1))))
                (throw 'found
                       (cons arch
                             (or (fasm--parse-number value)
                                 (and (string-match "\\`\\(?:sys_\\|__nr_\\)\\(.+\\)" value)
                                      (downcase (match-string 1 value)))))))))
          nil)))))

(defun fasm--syscall-find (call)
  "Return the syscall.el entry for CALL from `fasm--syscall-at-point'."
  (when (cdr call)
    (if (numberp (cdr call))
        (syscall-find-number (car call) (cdr call))
      (syscall-find (car call) (cdr call)))))

(defun fasm--syscall-eldoc ()
  "Describe the syscall made on this line when syscall.el has its data."
  (when (and (featurep 'syscall) (syscall--ready-p))
    (ignore-errors
      (let* ((call (fasm--syscall-at-point))
             (entry (fasm--syscall-find call)))
        (when entry
          (format "%s  %s %d" (syscall-signature entry) (car call)
                  (alist-get 'nr entry)))))))

(defun fasm-describe-syscall ()
  "Describe the syscall made on this line with syscall.el."
  (interactive)
  (unless (require 'syscall nil t)
    (user-error "This needs syscall.el, see https://github.com/guitmz/syscall.el"))
  (syscall-ensure-data)
  (let* ((call (fasm--syscall-at-point))
         (entry (fasm--syscall-find call)))
    (unless entry
      (user-error "No syscall number found before this line"))
    (syscall-lookup-number (car call) (alist-get 'nr entry))))

;;; Listing and disassembly

(defvar-local fasm--listing nil
  "Hash table from source line to (ADDRESS BITS BYTES OFFSET).
It comes from the last symbols file fasm 1 wrote for this buffer.")

(defvar-local fasm--disassembly-buffer nil
  "Buffer showing the disassembly of this source.")

(defvar-local fasm--disassembly-overlay nil
  "Overlay marking the followed line in the disassembly buffer.")

(defvar-local fasm--disassembly-address nil
  "Address the disassembly view shows.")

(defvar-local fasm--disassembly-process nil
  "Running objdump of the disassembly view.")

(defvar-local fasm--listing-process nil
  "Assembler run for the listing views, so a newer save can stop it.")

(define-minor-mode fasm-disassembly-mode
  "Show the disassembly in a side window that follows point.
Needs fasm 1 and GNU objdump.  Refreshes on save."
  :lighter " Dis"
  (if fasm-disassembly-mode
      (add-hook 'post-command-hook #'fasm--disassembly-follow nil t)
    (remove-hook 'post-command-hook #'fasm--disassembly-follow t)
    (when (buffer-live-p fasm--disassembly-buffer)
      (kill-buffer fasm--disassembly-buffer))
    (setq fasm--disassembly-overlay nil))
  (fasm--listing-setup))

(define-minor-mode fasm-listing-mode
  "Show the address and bytes of each line at the right edge.
Needs fasm 1.  Refreshes on save."
  :lighter " Lst"
  (fasm--listing-setup))

(defun fasm--file-bytes (file)
  "Return the contents of FILE as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(defun fasm--le (data pos size)
  "Return the SIZE byte little endian number at POS in unibyte DATA."
  (let ((n 0))
    (dotimes (i size)
      (setq n (logior n (ash (aref data (+ pos i)) (* 8 i)))))
    n))

(defun fasm--fas-line (fas source offset)
  "Return the main file line behind the preprocessed line at OFFSET.
FAS is the symbols file and SOURCE where its preprocessed part starts.
Macro lines lead back to the macro call, included lines give nil."
  (let ((pos (+ source offset)))
    (while (/= 0 (logand (fasm--le fas (+ pos 4) 4) #x80000000))
      (setq pos (+ source (fasm--le fas (+ pos 8) 4))))
    (and (zerop (fasm--le fas pos 4))
         (fasm--le fas (+ pos 4) 4))))

(defun fasm--parse-fas (fas-file output-file)
  "Map each source line to what fasm 1 assembled for it.
FAS-FILE is the symbols file from -s and OUTPUT-FILE the binary.  Return
a hash table from line to (ADDRESS BITS BYTES OFFSET), BITS being the
code size and OFFSET the spot in OUTPUT-FILE.  See TOOLS/FAS.TXT in the
fasm package for the format."
  (let* ((fas (fasm--file-bytes fas-file))
         (out (if (file-exists-p output-file) (fasm--file-bytes output-file) ""))
         (source (fasm--le fas 32 4))
         (dump (fasm--le fas 40 4))
         (count (/ (max 0 (- (fasm--le fas 44 4) 4)) 28))
         (next (if (> count 0) (fasm--le fas (+ dump (* 28 count)) 4) 0))
         (lines (make-hash-table))
         rows)
    (unless (= (fasm--le fas 0 4) #x1a736166)
      (error "%s is not a fasm symbols file" fas-file))
    ;; Walk backwards, so the bytes of a row end where the next real one starts.
    (dotimes (i count)
      (let* ((row (+ dump (* 28 (- count i 1))))
             (offset (fasm--le fas row 4))
             (real (zerop (aref fas (+ row 26))))
             (end (min next (length out))))
        (push (list (fasm--fas-line fas source (fasm--le fas (+ row 4) 4))
                    (fasm--le fas (+ row 8) 8)
                    (aref fas (+ row 25))
                    (if (and real (< offset end)) (substring out offset end) "")
                    offset)
              rows)
        (when real (setq next offset))))
    (dolist (row rows lines)
      (when-let* ((line (car row)))
        (let ((seen (gethash line lines)))
          (puthash line
                   (if seen
                       (list (nth 0 seen) (nth 1 seen) (concat (nth 2 seen) (nth 3 row))
                             (nth 3 seen))
                     (cdr row))
                   lines))))))

(defun fasm--listing-text (entry)
  "Return the margin text for listing ENTRY."
  (let ((bytes (nth 2 entry)))
    (format "%08x %s%s" (car entry)
            (mapconcat (lambda (b) (format "%02x" b))
                       (substring bytes 0 (min (length bytes) fasm-listing-max-bytes))
                       "")
            (if (> (length bytes) fasm-listing-max-bytes) "+" ""))))

(defun fasm--listing-show ()
  "Show the last listing at the right edge while `fasm-listing-mode' is on.
Not the margin, since Flymake uses it on terminals."
  (remove-overlays nil nil 'fasm-listing t)
  (when (and fasm-listing-mode fasm--listing)
    (save-excursion
      (goto-char (point-min))
      (let ((current 1))
        (dolist (line (sort (hash-table-keys fasm--listing) #'<))
          (forward-line (- line current))
          (setq current line)
          (unless (eobp)
            (let ((overlay (make-overlay (point) (line-end-position) nil nil t))
                  (text (fasm--listing-text (gethash line fasm--listing))))
              (overlay-put overlay 'fasm-listing t)
              (overlay-put overlay 'after-string
                           (concat (propertize " " 'display
                                               `(space :align-to (- right ,(+ 12 (* 2 fasm-listing-max-bytes)))))
                                   (propertize text 'face 'fasm-listing))))))))))

(defun fasm--listing-refresh ()
  "Assemble this buffer with a symbols file and update the listing views."
  (unless buffer-file-name
    (user-error "Buffer is not visiting a file"))
  (when (process-live-p fasm--listing-process)
    (delete-process fasm--listing-process))
  (setq fasm--listing-process
        (fasm--assemble-copy
         "fasm-listing" t
         #'fasm--listing-update)))

(defun fasm--listing-update (proc log _copy output fas)
  "Take the listing from the run PROC with compiler LOG, OUTPUT and FAS."
  (when (and (eq proc fasm--listing-process)
             (eq (process-status proc) 'exit))
    (setq fasm--listing-process nil)
    (let ((listing (and (file-exists-p fas) (fasm--parse-fas fas output))))
      (if (not (and listing (> (hash-table-count listing) 0)))
          (message "No listing, the assembler said %s"
                   (string-trim (or (car (last (split-string log "\n" t))) "nothing")))
        (setq fasm--listing listing
              fasm--disassembly-address nil)
        (fasm--listing-show)
        (when fasm-disassembly-mode
          (fasm--disassemble output))))))

(defun fasm--objdump-regions (file)
  "Return objdump argument lists for the parts of FILE the listing covers.
Each ELF segment or PE section gets disassembled as raw bytes at its
real address, so files with no section headers work too.  A change of
code size starts a new part.  Headers from `format' are skipped."
  (let ((case-fold-search t)
        headers entries regions)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^[ \t]*format\\_>" nil t)
        (push (line-number-at-pos) headers)))
    (maphash
     (lambda (line entry)
       (unless (or (string-empty-p (nth 2 entry)) (memq line headers))
         (push entry entries)))
     fasm--listing)
    (pcase-dolist (`(,address ,bits ,bytes ,offset)
                   (sort entries (lambda (a b) (< (nth 3 a) (nth 3 b)))))
      (let* ((start (max address offset))
             (end (+ start (length bytes)))
             (key (list (- start offset) bits))
             (region (car regions)))
        (if (equal key (car region))
            (setf (nth 2 region) (max end (nth 2 region)))
          (push (list key start end) regions))))
    (mapcar (lambda (region)
              (pcase-let ((`((,shift ,bits) ,start ,end) region))
                (list "-D" "-b" "binary" "-M" "intel"
                      "-m" (pcase bits (64 "i386:x86-64") (16 "i8086") (_ "i386"))
                      (format "--adjust-vma=0x%x" shift)
                      (format "--start-address=0x%x" start)
                      (format "--stop-address=0x%x" end)
                      file)))
            (nreverse regions))))

(defun fasm--disassemble (output)
  "Disassemble OUTPUT into the disassembly view of this buffer."
  (let ((file (concat output ".dis"))
        (buffer (get-buffer-create (format "*fasm-disassembly %s*" (buffer-name)))))
    (when (process-live-p fasm--disassembly-process)
      (delete-process fasm--disassembly-process))
    ;; Keep the output past the cleanup of `fasm--assemble-copy'.
    (rename-file output file t)
    (setq fasm--disassembly-buffer buffer)
    (with-current-buffer buffer
      (setq buffer-read-only nil)
      (erase-buffer))
    (fasm--objdump-next (current-buffer) buffer file (fasm--objdump-regions file))
    (display-buffer buffer '(display-buffer-in-side-window
                             (side . right) (window-width . 0.4)))))

(defun fasm--objdump-next (source buffer file regions)
  "Disassemble the first of REGIONS of FILE into BUFFER, then the rest.
SOURCE is the buffer the view follows.  FILE is deleted at the end, or
when objdump can't start."
  (let ((process
         (and regions
              (condition-case err
                  (make-process
                   :name "fasm-objdump" :buffer buffer :noquery t :connection-type 'pipe
                   :command (append (split-string-and-unquote fasm-objdump-command)
                                    (car regions))
                   :sentinel
                   (lambda (proc _event)
                     (pcase (process-status proc)
                       ('exit (fasm--objdump-next source buffer file (cdr regions)))
                       ('signal (ignore-errors (delete-file file))))))
                (error
                 (with-current-buffer buffer
                   (insert (error-message-string err) "\n"))
                 nil)))))
    (when (buffer-live-p source)
      (with-current-buffer source
        (setq fasm--disassembly-process process)))
    (unless process
      (ignore-errors (delete-file file))
      (with-current-buffer buffer
        (special-mode)
        (setq truncate-lines t))
      (when (buffer-live-p source)
        (with-current-buffer source
          (fasm--disassembly-follow))))))

(defun fasm--disassembly-follow ()
  "Show the instruction of the current line in the disassembly view."
  (when-let* ((buffer fasm--disassembly-buffer)
              ((buffer-live-p buffer))
              (entry (and fasm--listing (gethash (line-number-at-pos nil t) fasm--listing)))
              (address (max (car entry) (nth 3 entry)))
              ((not (eql address fasm--disassembly-address))))
    (setq fasm--disassembly-address address)
    (unless fasm--disassembly-overlay
      (setq fasm--disassembly-overlay (make-overlay 1 1 buffer))
      (overlay-put fasm--disassembly-overlay 'face 'highlight))
    (let ((overlay fasm--disassembly-overlay))
      (with-current-buffer buffer
        (save-excursion
          (goto-char (point-min))
          (when (re-search-forward (format "^ *%x:" address) nil t)
            (move-overlay overlay (line-beginning-position) (1+ (line-end-position)) buffer)
            (dolist (window (get-buffer-window-list buffer nil t))
              (set-window-point window (line-beginning-position)))))))))

(defun fasm--listing-setup ()
  "Refresh on save while a listing or disassembly view is on."
  (if (or fasm-listing-mode fasm-disassembly-mode)
      (progn
        (add-hook 'after-save-hook #'fasm--listing-refresh nil t)
        (fasm--listing-refresh))
    (remove-hook 'after-save-hook #'fasm--listing-refresh t))
  (without-restriction (fasm--listing-show)))

(defun fasm-align-operands (beg end)
  "Align operands within the active region from BEG to END."
  (interactive "r")
  (align-regexp beg end
                (rx (group (+ (in " " "\t")))
                    (group (or (syntax word) (syntax symbol))))
                1 1 t))

(defun fasm-align-comments (beg end)
  "Align trailing comments in the region from BEG to END."
  (interactive "r")
  (let ((comment-column fasm-align-comment-column))
    (align-regexp beg end
                  (rx (group (* (in " " "\t"))) ";")
                  1 1 t)))

(defun fasm--setup-hideshow ()
  "Configure block folding for the current FASM buffer."
  (let ((start (concat "^[ \t]*" (regexp-opt fasm--block-opening-keywords 'symbols)))
        (end (concat "^[ \t]*" (regexp-opt fasm--block-closing-keywords 'symbols))))
    (if (>= emacs-major-version 31)
        (progn
          (setq-local hs-block-start-regexp start)
          (setq-local hs-block-end-regexp end)
          (setq-local hs-c-start-regexp ";")
          (setq-local hs-forward-sexp-function #'fasm-forward-sexp))
      (with-suppressed-warnings ((obsolete hs-special-modes-alist))
        (unless (assoc 'fasm-mode hs-special-modes-alist)
          (add-to-list 'hs-special-modes-alist
                       `(fasm-mode ,start ,end ";" fasm-forward-sexp nil)))))))

(defun fasm-forward-sexp (&optional arg)
  "Move forward over one FASM block, or ARG of them.
Blocks end with a keyword like `end' or a fasm 1 brace.  From inside a
block, move past its end."
  (interactive "p")
  (let ((tokens (concat "^[ \t]*\\("
                        (regexp-opt (append fasm--block-opening-keywords
                                            fasm--block-closing-keywords))
                        "\\)\\_>\\|[{}]")))
    (dotimes (_ (or arg 1))
      (let ((depth 0) started)
        (while (and (or (not started) (> depth 0))
                    (re-search-forward tokens nil 'move))
          (let* ((keyword (match-string 1))
                 (closing (or (equal (match-string 0) "}")
                              (member (downcase (or keyword "")) fasm--block-closing-keywords))))
            ;; A keyword whose body sits in braces is counted by its brace.
            (unless (or (and keyword
                             (not closing)
                             (looking-at-p "[^;\n]*\\(?:{\\|\\(?:;.*\\)?\n[ \t\n]*{\\)"))
                        (nth 8 (save-excursion (syntax-ppss (match-beginning 0)))))
              (setq started t
                    depth (if closing (1- depth) (1+ depth))))))))))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.fasm\\'" . fasm-mode))
;;;###autoload
(add-to-list 'auto-mode-alist '("\\.inc\\'" . fasm-mode))
;; The check sits in the autoloads, so other files don't load the mode.
;;;###autoload
(defalias 'fasm-source-p
  (lambda ()
    ;; This runs before the extension rules, so leave other files to them.
    (when (member (file-name-extension (downcase (or buffer-file-name "")))
                  '(nil "asm"))
      (save-excursion
        (goto-char (point-min))
        (let ((case-fold-search t))
          (re-search-forward
           (concat "^[ \t]*\\(?:format[ \t]+\\(?:ELF\\|PE\\|MZ\\|COFF\\|MS\\|binary\\)"
                   "\\|include[ \t]+['\"]\\)")
           (min (point-max) (+ (point-min) 2048))
           t)))))
  "Return non-nil when the current buffer looks like FASM source.")
;;;###autoload
(add-to-list 'magic-mode-alist '(fasm-source-p . fasm-mode))

(add-to-list 'compilation-error-regexp-alist-alist
             '(fasm "^\\([^[\n]+\\) \\[\\([0-9]+\\)\\].*:$" 1 2 nil 2))
(add-to-list 'compilation-error-regexp-alist 'fasm)

;;;###autoload
(define-derived-mode fasm-mode prog-mode "Fasm"
  "Major mode for flat assembler code.

\\{fasm-mode-map}"
  (fasm--setup-hideshow)
  (setq-local font-lock-defaults '(fasm-font-lock-keywords nil t))
  (setq-local indent-line-function #'fasm-indent-line)
  ;; RET must not move the line just typed.
  (setq-local electric-indent-inhibit t)
  (setq-local comment-start-skip ";+[ \t]*")
  (setq-local comment-use-syntax t)
  (setq-local comment-start ";")
  (setq-local comment-end "")
  (setq-local comment-column fasm-align-comment-column)
  (setq-local imenu-generic-expression fasm-imenu-generic-expression)
  (setq-local outline-regexp
              (rx line-start
                  (* (in " " "\t"))
                  (or "section" "segment" "macro" "struc"
                      (seq (+ (or (syntax word) (syntax symbol))) ":"))))
  (setq-local outline-level #'fasm-outline-level)
  (setq-local completion-at-point-functions '(fasm-completion-at-point))
  (add-hook 'eldoc-documentation-functions #'fasm-eldoc-function nil t)
  (setq-local xref-backend-functions '(fasm--xref-backend))
  (setq-local add-log-current-defun-function #'fasm-current-defun)
  (setq-local beginning-of-defun-function #'fasm-beginning-of-defun)
  (setq-local end-of-defun-function #'fasm-end-of-defun)
  (add-hook 'post-self-insert-hook #'fasm--post-self-insert-electric-indent nil t)
  (add-hook 'kill-buffer-hook #'fasm--flymake-cancel nil t)
  ;; Includes use names from the file that includes them, so skip them.
  (when (and fasm-enable-flymake
             (not (and buffer-file-name
                       (string-suffix-p ".inc" buffer-file-name t))))
    (add-hook 'flymake-diagnostic-functions #'fasm-flymake-backend nil t)
    (flymake-mode 1))
  (when buffer-file-name
    (fasm-set-compile-command)))

(provide 'fasm-mode)
;;; fasm-mode.el ends here
