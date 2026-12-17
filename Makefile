EMACS ?= emacs
BATCH = $(EMACS) -Q --batch -L .

.PHONY: all compile test lint clean

all: compile test

compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile fasm-mode-data.el fasm-mode.el

test:
	$(BATCH) -l tests/fasm-mode-test.el -f ert-run-tests-batch-and-exit

# package-lint comes from MELPA into a throwaway dir
lint:
	$(BATCH) --eval '(checkdoc-file "fasm-mode.el")'
	$(BATCH) --eval "(progn (setq package-user-dir (make-temp-file \"elpa\" t)) \
	  (require 'package) (add-to-list 'package-archives '(\"melpa\" . \"https://melpa.org/packages/\") t) \
	  (package-initialize) (package-refresh-contents) (package-install 'package-lint))" \
	  -f package-lint-batch-and-exit fasm-mode.el

clean:
	rm -f *.elc tests/*.elc
