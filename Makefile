EMACS ?= emacs
ELS = orgwise.el orgwise-core.el orgwise-parse.el orgwise-index.el \
	orgwise-author.el orgwise-review.el orgwise-digest.el orgwise-browse.el \
	orgwise-missing.el orgwise-actions.el orgwise-sources.el orgwise-import.el
export LANG := C.UTF-8

.PHONY: all compile test checkdoc lint clean

all: compile checkdoc test

compile:
	$(EMACS) -Q --batch -L . --eval '(setq byte-compile-error-on-warn t)' \
		-f batch-byte-compile $(ELS)

test:
	$(EMACS) -Q --batch -L . -L test -l orgwise-tests -f ert-run-tests-batch-and-exit

checkdoc:
	$(EMACS) -Q --batch -L . -l test/checkdoc.el $(ELS)

lint:
	$(EMACS) -Q --batch -L . -l test/package-lint.el $(ELS)

clean:
	rm -f $(ELS:.el=.elc)
