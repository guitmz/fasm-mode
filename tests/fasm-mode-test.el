;;; fasm-mode-test.el --- Tests for fasm-mode -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for fasm-mode.

;;; Code:

(require 'ert)
(require 'flymake)
(require 'fasm-mode)

(defconst fasm-test--data
  (expand-file-name "data" (file-name-directory (or load-file-name buffer-file-name)))
  "Directory of test fixtures.")

(defun fasm-test--face-at (content needle)
  "Return the font-lock face applied to NEEDLE within CONTENT."
  (with-temp-buffer
    (insert content)
    (fasm-mode)
    (font-lock-ensure)
    (goto-char (point-min))
    (search-forward needle)
    (get-text-property (1- (point)) 'face)))

(ert-deftest fasm-test-highlights-struc-name ()
  (should (eq (fasm-test--face-at "struc IMAGE_HEADER\n" "IMAGE_HEADER")
              'fasm-label)))

(ert-deftest fasm-test-highlights-underscore-labels ()
  (should (eq (fasm-test--face-at "_start:\n" "_start")
              'fasm-label)))

(ert-deftest fasm-test-highlights-zmm-registers ()
  (should (eq (fasm-test--face-at "vmovdqa64 zmm0, zmm1\n" "zmm0")
              'fasm-register)))

(ert-deftest fasm-test-highlights-newer-vector-instructions ()
  (should (eq (fasm-test--face-at "vmovdqa64 zmm0, zmm1\n" "vmovdqa64")
              'fasm-instruction))
  (should (eq (fasm-test--face-at "vpternlogd zmm0, zmm1, zmm2, 0\n" "vpternlogd")
              'fasm-instruction)))

(ert-deftest fasm-test-indent-is-idempotent ()
  (with-temp-buffer
    (insert "  mov eax, 1\n  add ebx, 2")
    (fasm-mode)
    (goto-char (point-max))
    (beginning-of-line)
    (fasm-indent-line)
    (should (equal (buffer-string)
                   "  mov eax, 1\n  add ebx, 2"))))

(ert-deftest fasm-test-indent-after-if-block ()
  (with-temp-buffer
    (insert "if defined FOO\nmov eax, 1")
    (fasm-mode)
    (goto-char (point-max))
    (beginning-of-line)
    (fasm-indent-line)
    (should (equal (buffer-string)
                   "if defined FOO\n  mov eax, 1"))))

(ert-deftest fasm-test-dedent-end-keyword ()
  (with-temp-buffer
    (insert "if defined FOO\n  mov eax, 1\n  end")
    (fasm-mode)
    (goto-char (point-max))
    (beginning-of-line)
    (fasm-indent-line)
    (should (equal (buffer-string)
                   "if defined FOO\n  mov eax, 1\nend"))))

(ert-deftest fasm-test-highlights-include-target ()
  (should (eq (fasm-test--face-at "include 'win32a.inc'\n" "'win32a.inc'")
              'font-lock-string-face)))

(ert-deftest fasm-test-highlights-equ-definition-name ()
  (should (eq (fasm-test--face-at "STDOUT equ -11\n" "STDOUT")
              'fasm-constant)))

(ert-deftest fasm-test-imenu-finds-top-level-constructs ()
  (with-temp-buffer
    (insert "section '.text' code readable executable\n_start:\nmacro M arg\nstruc HDR\n")
    (fasm-mode)
    (let ((index (imenu--make-index-alist t)))
      (should (assoc "Sections" index))
      (should (assoc "Labels" index))
      (should (assoc "Macros" index))
      (should (assoc "Structures" index)))))

(ert-deftest fasm-test-imenu-separates-local-labels-and-finds-all-fields ()
  (with-temp-buffer
    (insert "start:\n.loop:\n.name du 'x'\n")
    (fasm-mode)
    (let ((index (imenu--make-index-alist t)))
      (should (equal (mapcar #'car (cdr (assoc "Labels" index))) '("start")))
      (should (assoc ".name" (cdr (assoc "Fields" index)))))))

(ert-deftest fasm-test-completion-tells-what-each-word-is ()
  (with-temp-buffer
    (insert "SIZE = 4\nmacro m arg {\n  m\n}\n")
    (fasm-mode)
    (search-backward "m\n")
    (forward-char)
    (pcase-let* ((`(,_ ,_ ,_ . ,props) (fasm-completion-at-point))
                 (annotate (plist-get props :annotation-function))
                 (kind (plist-get props :company-kind)))
      (should (equal (mapcar annotate '("mov" "rax" "SIZE" "arg" "invoke"))
                     '(" instruction" " register" " symbol" " argument" " macro")))
      (should (eq (funcall kind "rax") 'variable))
      (should (string-prefix-p "Move" (funcall (plist-get props :company-docsig) "mov"))))))

(ert-deftest fasm-test-completion-offers-keywords ()
  (with-temp-buffer
    (insert "vm")
    (fasm-mode)
    (let* ((completion (fasm-completion-at-point))
           (table (nth 2 completion))
           (candidates (all-completions "vm" table)))
      (should (member "vmovdqa64" candidates)))))

(ert-deftest fasm-test-completion-includes-buffer-symbols ()
  (with-temp-buffer
    (insert "STDOUT equ -11\nSTD")
    (fasm-mode)
    (let* ((completion (fasm-completion-at-point))
           (table (nth 2 completion))
           (candidates (all-completions "STD" table)))
      (should (member "STDOUT" candidates)))))

(ert-deftest fasm-test-completion-includes-macro-locals ()
  (with-temp-buffer
    (insert "macro M arg1, arg2\n  local .loop, temp\n  te\nend macro\n")
    (fasm-mode)
    (goto-char (point-min))
    (search-forward "te")
    (let* ((completion (fasm-completion-at-point))
           (table (nth 2 completion))
           (candidates (all-completions "te" table)))
      (should (member "temp" candidates)))))

(ert-deftest fasm-test-xref-finds-label-definitions ()
  (with-temp-buffer
    (insert "_start:\n  jmp _start\n")
    (fasm-mode)
    (let ((defs (xref-backend-definitions 'fasm "_start")))
      (should (= (length defs) 1)))))

(ert-deftest fasm-test-xref-finds-local-label-definitions ()
  (with-temp-buffer
    (insert "_start:\n  .loop:\n  jmp .loop\nnext:\n  .loop:\n")
    (fasm-mode)
    (goto-char (point-min))
    (search-forward "jmp .loop")
    (let ((defs (xref-backend-definitions 'fasm ".loop")))
      (should (= (length defs) 1)))))

(ert-deftest fasm-test-electric-indent-dedents-end ()
  (with-temp-buffer
    (insert "if defined FOO\n  mov eax, 1\n  en")
    (fasm-mode)
    (setq last-command-event ?d)
    (goto-char (point-max))
    (insert "d")
    (fasm--post-self-insert-electric-indent)
    (should (equal (buffer-string)
                   "if defined FOO\n  mov eax, 1\nend"))))

(ert-deftest fasm-test-indents-fasm1-brace-macro ()
  (with-temp-buffer
    (insert "macro foo\n{\nnop\n}")
    (fasm-mode)
    (indent-region (point-min) (point-max))
    (should (equal (buffer-string) "macro foo\n{\n  nop\n}"))))

(ert-deftest fasm-test-forward-sexp-skips-fasm1-brace-macro ()
  (with-temp-buffer
    (insert "macro foo {\n  nop\n}\nif 1\nend if\n")
    (fasm-mode)
    (goto-char (point-min))
    (fasm-forward-sexp)
    (should (= (line-number-at-pos) 3))))

(ert-deftest fasm-test-current-defun-finds-label ()
  (with-temp-buffer
    (insert "section '.text' code\n_start:\n  mov eax, 1\n")
    (fasm-mode)
    (goto-char (point-max))
    (should (equal (fasm-current-defun) "_start"))))

(ert-deftest fasm-test-eldoc-returns-instruction-doc ()
  (with-temp-buffer
    (insert "mov eax, 1")
    (fasm-mode)
    (goto-char (point-min))
    (should (string-match-p "mov  Move\\.  r8, imm8"
                            (fasm-eldoc-function)))))

(ert-deftest fasm-test-eldoc-returns-macro-arg-doc ()
  (with-temp-buffer
    (insert "macro M value\n  mov eax, value\nend macro\nmov ebx, value\n")
    (fasm-mode)
    (goto-char (point-min))
    (search-forward "value")
    (search-forward "value")
    (should (string-match-p "macro argument"
                            (fasm-eldoc-function)))
    (search-forward "value")
    (should-not (fasm-eldoc-function))))

(ert-deftest fasm-test-align-comments-keeps-comment-column ()
  (with-temp-buffer
    (insert "mov eax, 1 ; one\nadd ebx, 2      ; two\n")
    (fasm-align-comments (point-min) (point-max))
    (goto-char (point-min))
    (search-forward ";")
    (let ((first-column (1- (current-column))))
      (forward-line 1)
      (search-forward ";")
      (should (= first-column (1- (current-column)))))))

(ert-deftest fasm-test-buffer-detection-matches-fasm-directives ()
  (with-temp-buffer
    (insert "format ELF64 executable\nentry _start\n")
    (should (fasm-source-p))))

(ert-deftest fasm-test-buffer-detection-ignores-other-languages ()
  (dolist (text '("CC=cc\ninclude config.mk\n" "formatted = 1\n" "Section one\n"))
    (with-temp-buffer
      (insert text)
      (should-not (fasm-source-p))))
  (with-temp-buffer
    (insert "include ':app'\n")
    (let ((buffer-file-name "/tmp/settings.gradle"))
      (should-not (fasm-source-p)))))

(ert-deftest fasm-test-autoloads-carry-the-source-check ()
  ;; magic-mode-alist runs it for every file, before the mode is loaded.
  (let* ((dir (make-temp-file "fasm-autoloads" t))
         (file (expand-file-name "loaddefs.el" dir)))
    (unwind-protect
        (with-temp-buffer
          (loaddefs-generate (expand-file-name "../.." fasm-test--data) file)
          (insert-file-contents file)
          (should (search-forward "(defalias 'fasm-source-p (lambda" nil t)))
      (delete-directory dir t))))

(ert-deftest fasm-test-flymake-parses-fasm-output ()
  (with-temp-buffer
    (insert "format ELF64\nmacro foo {\n mov eax\n}\nnop\nfoo\n")
    (let ((diag (car (fasm--flymake-diagnostics
                      "flat assembler  version 1.73.32\n/tmp/n.asm [6]:\nfoo\n/tmp/n.asm [3] foo [1]:\n mov eax\nprocessed: mov eax\nerror: invalid operand.\n"
                      "n.asm"))))
      (should (equal (flymake-diagnostic-text diag) "invalid operand."))
      (should (= (line-number-at-pos (flymake-diagnostic-beg diag)) 6)))))

(ert-deftest fasm-test-flymake-places-include-errors-on-include-line ()
  (with-temp-buffer
    (insert "format ELF64\ninclude 'lib/macros.inc'\n")
    (let ((diag (car (fasm--flymake-diagnostics
                      "lib/macros.inc [3]:\nmov eax\nprocessed: mov eax\nerror: invalid operand.\n"
                      "main.asm"))))
      (should (equal (flymake-diagnostic-text diag)
                     "invalid operand. (lib/macros.inc:3)"))
      (should (= (line-number-at-pos (flymake-diagnostic-beg diag)) 2)))))

(ert-deftest fasm-test-flymake-parses-every-fasmg-error ()
  (with-temp-buffer
    (insert "nop\nmov eax\nfoo 1\n")
    (let ((diags (fasm--flymake-diagnostics
                  "flat assembler  version g.l8vn\nt.asm [2]:\n\tmov eax\nProcessed: mov eax\nError: invalid argument.\nt.asm [3] macro foo [2]:\n\tbar\nProcessed: bar\nError: illegal instruction.\n"
                  "t.asm")))
      (should (equal (mapcar #'flymake-diagnostic-text diags)
                     '("invalid argument." "illegal instruction.")))
      (should (equal (mapcar (lambda (d) (line-number-at-pos (flymake-diagnostic-beg d))) diags)
                     '(2 3))))))

(ert-deftest fasm-test-compile-command-is-buffer-local ()
  (with-temp-buffer
    (setq buffer-file-name "/tmp/example.asm")
    (fasm-mode)
    (should (string-match-p "fasm"
                            compile-command))
    (should (string-match-p "example\\.asm"
                            compile-command))
    (should (string-match-p "/tmp/example"
                            compile-command))
    (should (string-match-p "/tmp/example\\.asm /tmp/example"
                            compile-command))
    (should (string-match-p "chmod \\+x /tmp/example"
                            compile-command))))

(ert-deftest fasm-test-compile-run-command-string-chains-compile-and-run ()
  (let ((fasm-command "/tmp/fasm"))
    (should (equal (fasm--compile-run-command-string "/tmp/in.asm" "/tmp/in" "a b")
                   "/tmp/fasm /tmp/in.asm /tmp/in && chmod +x /tmp/in && exec /tmp/in a b"))))

(ert-deftest fasm-test-compile-run-command-string-uses-subcommands ()
  (let ((fasm-command "/tmp/fasm-wrapper")
        (fasm-command-uses-subcommands t))
    (should (equal (fasm--compile-run-command-string "/tmp/in.asm" "/tmp/in" "a b")
                   "/tmp/fasm-wrapper build /tmp/in.asm /tmp/in && chmod +x /tmp/in && /tmp/fasm-wrapper run /tmp/in -- a b"))))

(ert-deftest fasm-test-compile-debug-command-string-chains-compile-and-debug ()
  (let ((fasm-command "/tmp/fasm")
        (fasm-debugger-command "gdb --args"))
    (should (equal (fasm--compile-debug-command-string "/tmp/in.asm" "/tmp/in" "arg")
                   "/tmp/fasm /tmp/in.asm /tmp/in && chmod +x /tmp/in && gdb --args /tmp/in arg"))))

(ert-deftest fasm-test-compile-command-string-keeps-explicit-nondefault-output ()
  (let ((fasm-command "/tmp/fasm"))
    (should (equal (fasm--compile-command-string "/tmp/in.asm" "/tmp/in.bin")
                   "/tmp/fasm /tmp/in.asm /tmp/in.bin && chmod +x /tmp/in.bin"))))

(ert-deftest fasm-test-compile-command-string-uses-build-subcommand ()
  (let ((fasm-command "/tmp/fasm-wrapper")
        (fasm-command-uses-subcommands t))
    (should (equal (fasm--compile-command-string "/tmp/in.asm" "/tmp/in")
                   "/tmp/fasm-wrapper build /tmp/in.asm /tmp/in && chmod +x /tmp/in"))))

(ert-deftest fasm-test-run-output-command-string-expands-tilde ()
  (should (equal (fasm--run-output-command-string "~/tmp/out" "")
                 (format "exec %s"
                         (expand-file-name "~/tmp/out")))))

(ert-deftest fasm-test-run-output-command-string-uses-local-exec ()
  (should (equal (fasm--run-output-command-string "/tmp/out" "arg")
                 "exec /tmp/out arg")))

(ert-deftest fasm-test-debug-output-command-string-defaults-to-debugger ()
  (let ((fasm-debugger-command "gdb --args"))
    (should (equal (fasm--debug-output-command-string "/tmp/out" "arg")
                   "gdb --args /tmp/out arg"))))

(ert-deftest fasm-test-normalize-path-expands-tilde ()
  (should (equal (fasm--normalize-path "~/tmp/out")
                 (expand-file-name "~/tmp/out"))))

(ert-deftest fasm-test-default-output-file-prefers-known-extensions ()
  (let ((temp-dir (make-temp-file "fasm-out" t)))
    (unwind-protect
        (let* ((source (expand-file-name "demo.asm" temp-dir))
               (output (expand-file-name "demo.bin" temp-dir)))
          (with-temp-file source (insert "format binary"))
          (with-temp-file output (insert "bin"))
          (with-temp-buffer
            (setq buffer-file-name source)
            (should (equal (fasm--default-output-file) output))))
      (delete-directory temp-dir t))))

(ert-deftest fasm-test-default-output-file-falls-back-to-basename ()
  (with-temp-buffer
    (setq buffer-file-name "/tmp/input.asm")
    (should (equal (fasm--default-output-file) "/tmp/input"))
    (setq buffer-file-name "/tmp/input")
    (should (equal (fasm--default-output-file) "/tmp/input.bin"))))

(ert-deftest fasm-test-highlights-struct-fields-and-placeholders ()
  (should (eq (fasm-test--face-at ".field dd ?\n" ".field")
              'font-lock-variable-name-face))
  (should (eq (fasm-test--face-at ".field dd ?\n" "?")
              'fasm-constant)))

(ert-deftest fasm-test-recursive-includes-complete-and-navigate ()
  (let* ((dir (make-temp-file "fasm-includes-" t))
         (header (expand-file-name "header.inc" dir))
         (nested (expand-file-name "nested.inc" dir))
         (fasm-enable-flymake nil))
    (unwind-protect
        (progn
          (with-temp-file header
            (insert "include 'nested.inc'\nVALUE equ 42\n"))
          (with-temp-file nested
            (insert "include 'header.inc'\nhelper:\n"))
          (with-temp-buffer
            (setq buffer-file-name (expand-file-name "main.asm" dir))
            (insert "include 'missing.inc'\ninclude 'header.inc'\nVAL")
            (fasm-mode)
            (let* ((completion (fasm-completion-at-point))
                   (defs (xref-backend-definitions 'fasm "VALUE"))
                   (location (xref-item-location (car defs))))
              (should (member "VALUE" (all-completions "VAL" (nth 2 completion))))
              (should (= (length defs) 1))
              (should (equal (xref-file-location-file location) header))
              (should (= (xref-file-location-line location) 2))
              (should (= (length (xref-backend-apropos 'fasm "helper")) 1)))))
      (delete-directory dir t))))

(ert-deftest fasm-test-include-path-and-unsaved-header ()
  (let* ((dir (make-temp-file "fasm-include-path-" t))
         (header (expand-file-name "shared.inc" dir))
         (fasm-include-path (list dir))
         (buffer (generate-new-buffer " *fasm-header-test*")))
    (unwind-protect
        (progn
          (with-temp-file header (insert "OLD equ 1\n"))
          (with-current-buffer buffer
            (setq buffer-file-name header)
            (insert "NEW equ 2\n"))
          (with-temp-buffer
            (insert "include 'shared.inc'\n")
            (should (member "NEW" (fasm--buffer-symbols)))
            (should-not (member "OLD" (fasm--buffer-symbols)))))
      (kill-buffer buffer)
      (delete-directory dir t))))

(ert-deftest fasm-test-flymake-process-isolation-and-diagnostics ()
  (let* ((dir (make-temp-file "fasm-check-" t))
         (script (expand-file-name "compiler.sh" dir))
         (fasm-command (concat "sh " (shell-quote-argument script) " --fixed"))
         (fasm-command-uses-subcommands t)
         (first (generate-new-buffer " *fasm-first*"))
         (second (generate-new-buffer " *fasm-second*"))
         first-reports second-reports old-process first-process second-process)
    (unwind-protect
        (progn
          (with-temp-file script
            (insert "test \"$1\" = --fixed || exit 1\ntest \"$2\" = build || exit 1\nsleep 0.1\nprintf '%s [1]:\\nerror: test diagnostic\\n' \"$3\"\n"))
          (with-current-buffer first
            (setq buffer-file-name (expand-file-name "first.asm" dir))
            (insert "mov eax, 1\n")
            (fasm-flymake-backend (lambda (diags) (push diags first-reports)))
            (setq old-process fasm--flymake-process)
            (fasm-flymake-backend (lambda (diags) (push diags first-reports)))
            (setq first-process fasm--flymake-process))
          (with-current-buffer second
            (setq buffer-file-name (expand-file-name "second.asm" dir))
            (insert "mov ebx, 2\n")
            (fasm-flymake-backend (lambda (diags) (push diags second-reports)))
            (setq second-process fasm--flymake-process))
          (should-not (process-live-p old-process))
          (should (process-live-p first-process))
          (let ((deadline (+ (float-time) 5)))
            (while (and (< (float-time) deadline)
                        (or (not first-reports) (not second-reports)))
              (accept-process-output nil 0.05)))
          (should (= (length first-reports) 1))
          (should (= (length second-reports) 1))
          (should (eq (flymake-diagnostic-buffer (caar first-reports)) first))
          (should (eq (flymake-diagnostic-buffer (caar second-reports)) second))
          (should (equal (flymake-diagnostic-text (caar first-reports))
                         "test diagnostic"))
          (should-not (directory-files dir nil "^\\.fasm-")))
      (dolist (buffer (list first second))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer (fasm--flymake-cancel))
          (kill-buffer buffer)))
      (delete-directory dir t))))

(ert-deftest fasm-test-flymake-without-compiler-reports-empty ()
  (with-temp-buffer
    (let ((fasm-command "nonexistent-fasm-test-compiler") reported)
      (fasm-flymake-backend (lambda (diags) (setq reported (list diags))))
      (should (equal reported '(nil))))))

(ert-deftest fasm-test-comment-jumps-to-gutter-and-back ()
  (with-temp-buffer
    (fasm-mode)
    (insert "mov eax, 1")
    (let ((start (point)))
      (fasm-comment)
      (should (= (save-excursion (search-backward ";") (current-column)) 32))
      (fasm-comment)
      (should (= (point) start)))))

;; Fixtures made in tests/data by fasm 1.73.32 with
;; fasm -s listing.fas listing.asm listing
(ert-deftest fasm-test-listing-maps-lines-to-bytes ()
  (let* ((dir fasm-test--data)
         (listing (fasm--parse-fas (expand-file-name "listing.fas" dir)
                                   (expand-file-name "listing" dir))))
    (should (equal (fasm--listing-text (gethash 12 listing)) "00400078 48c7c001000000"))
    (let ((fasm-listing-max-bytes 4))
      (should (equal (fasm--listing-text (gethash 13 listing)) "0040007f bf000000+")))
    (should (= (length (nth 2 (gethash 13 listing))) 12))))

(ert-deftest fasm-test-syscall-number-from-earlier-load ()
  (dolist (case '(("mov eax, 60\nsyscall" ("x64" . 60))
                  ("xor eax, eax\nsyscall" ("x64" . 0))
                  ("mov rax, SYS_write\nmov edi, 1\nsyscall" ("x64" . "write"))
                  ("mov eax, 1\nint 0x80" ("x86" . 1))
                  ("mov eax, 60\nnext:\nsyscall" nil)))
    (with-temp-buffer
      (insert (car case))
      (fasm-mode)
      (should (equal (fasm--syscall-at-point) (cadr case))))))

(ert-deftest fasm-test-indents-around-labels-and-nested-blocks ()
  (dolist (text '("start:\n  mov eax, 1\n.loop:\n  dec eax\n  ret\nmsg db 'x'\nlen = 1\n"
                  "if 1\n  data import\n    dd 0\n  end data\n  nop\nend if\n"
                  "macro a {\n  macro b \\{\n    nop\n  \\}\n}\nnop\n"
                  "struct P\n  x dd ?\n  y dd ?\nends\n"))
    (with-temp-buffer
      (insert text)
      (fasm-mode)
      (indent-region (point-min) (point-max))
      (should (equal (buffer-string) text)))))

(ert-deftest fasm-test-newline-keeps-typed-indentation ()
  (with-temp-buffer
    (fasm-mode)
    (electric-indent-local-mode 1)
    (insert "nop\n    nop")
    (setq last-command-event ?\n)
    (call-interactively #'newline)
    (should (string-prefix-p "nop\n    nop\n" (buffer-string)))))

(ert-deftest fasm-test-defuns-and-outline-stop-at-labels ()
  (with-temp-buffer
    (insert "a:\n  nop\nb:\n  inc eax\n  ret\nc:\n  ret\n")
    (fasm-mode)
    (goto-char (point-min))
    (search-forward "inc")
    (beginning-of-line)
    (should-not (looking-at-p outline-regexp))
    (narrow-to-defun)
    (should (equal (buffer-string) "b:\n  inc eax\n  ret\n"))))

(ert-deftest fasm-test-finds-every-kind-of-definition ()
  (with-temp-buffer
    (insert "msg db 'x'\nmacro foo a\nproc main\nlabel x dword\npush dword 1\n")
    (fasm-mode)
    (should (equal (fasm--buffer-symbols) '("msg" "foo" "main" "x")))))

(ert-deftest fasm-test-macro-arguments-lose-their-marks ()
  (with-temp-buffer
    (insert "macro m a*, [b], c:1, d = 2 {\n  nop\n}\n")
    (fasm-mode)
    (search-backward "nop")
    (should (equal (fasm--macro-args-at-point) '("a" "b" "c" "d")))))

(ert-deftest fasm-test-build-errors-link-to-the-source ()
  (let ((regexp (cadr (assq 'fasm compilation-error-regexp-alist-alist))))
    (dolist (line '("/tmp/n.asm [3]:" "/tmp/n.asm [3] foo [1]:"))
      (should (string-match regexp line))
      (should (equal (match-string 1 line) "/tmp/n.asm"))
      (should (equal (match-string 2 line) "3")))))

(ert-deftest fasm-test-copy-has-the-whole-buffer-in-its-encoding ()
  (let* ((dir (make-temp-file "fasm-copy" t))
         (fasm-command "true")
         bytes)
    (unwind-protect
        (with-temp-buffer
          (setq buffer-file-name (expand-file-name "main.asm" dir)
                buffer-file-coding-system 'latin-1)
          (insert "db 'é'\nnop\n")
          (narrow-to-region (- (point) 4) (point))
          (fasm--assemble-copy "fasm-copy" nil
                               (lambda (_proc _log copy &rest _)
                                 (setq bytes (fasm--file-bytes copy))))
          (with-timeout (5)
            (while (not bytes) (accept-process-output nil 0.05)))
          (set-buffer-modified-p nil)
          (should (equal bytes "db '\351'\nnop\n")))
      (delete-directory dir t))))

(ert-deftest fasm-test-objdump-regions-split-on-code-size ()
  (with-temp-buffer
    (setq fasm--listing (make-hash-table))
    (puthash 2 '(#x7c00 16 "\x90" 0) fasm--listing)
    (puthash 4 '(#x7c01 32 "\x90" 1) fasm--listing)
    (should (equal (mapcar (lambda (args) (nth 6 args)) (fasm--objdump-regions "out"))
                   '("i8086" "i386")))))

(provide 'fasm-mode-test)
;; Two include levels, main.asm -> a.inc -> b.inc.
(defmacro fasm-test--with-includes (&rest body)
  "Run BODY in main.asm of a temporary project with nested includes."
  `(let ((dir (make-temp-file "fasm-inc" t)))
     (unwind-protect
         (progn
           (with-temp-file (expand-file-name "a.inc" dir) (insert "include 'b.inc'\n"))
           (with-temp-file (expand-file-name "b.inc" dir) (insert "B = 1\n"))
           (with-temp-buffer
             (insert "format ELF64\nnop\ninclude 'a.inc'\n")
             (setq default-directory (file-name-as-directory dir))
             (set-syntax-table fasm-mode-syntax-table)
             ,@body))
       (delete-directory dir t))))

(ert-deftest fasm-test-include-walk-leaves-no-modified-buffers ()
  (fasm-test--with-includes
   (let (modified)
     (fasm--map-source-buffers (lambda () (push (buffer-modified-p) modified)))
     (should (equal modified '(nil nil t))))))

(ert-deftest fasm-test-flymake-places-nested-include-errors ()
  (fasm-test--with-includes
   (let ((diag (car (fasm--flymake-diagnostics
                     (concat dir "/b.inc [1]:\nB = 1\nerror: symbol already defined.\n")
                     "main.asm"))))
     (should (= (line-number-at-pos (flymake-diagnostic-beg diag)) 3)))))

(ert-deftest fasm-test-objdump-regions-skip-headers ()
  (with-temp-buffer
    (insert-file-contents (expand-file-name "listing.asm" fasm-test--data))
    (setq fasm--listing (fasm--parse-fas (expand-file-name "listing.fas" fasm-test--data)
                                         (expand-file-name "listing" fasm-test--data)))
    (should (equal (fasm--objdump-regions "out")
                   '(("-D" "-b" "binary" "-M" "intel" "-m" "i386:x86-64"
                      "--adjust-vma=0x400000" "--start-address=0x400078"
                      "--stop-address=0x40008b" "out"))))))

(ert-deftest fasm-test-missing-objdump-cleans-up ()
  (let ((file (make-temp-file "fasm-dis"))
        (fasm-objdump-command "fasm-test-no-such-objdump"))
    (with-temp-buffer
      (fasm--objdump-next nil (current-buffer) file '(("x")))
      (should-not (file-exists-p file))
      (should (string-match-p "no-such-objdump" (buffer-string))))))

(ert-deftest fasm-test-no-flymake-in-includes ()
  (let ((buffer (find-file-noselect (expand-file-name "x.inc" temporary-file-directory))))
    (unwind-protect
        (with-current-buffer buffer
          (fasm-mode)
          (should-not flymake-mode))
      (kill-buffer buffer))))

;;; fasm-mode-test.el ends here
