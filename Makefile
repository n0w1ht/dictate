# dictate: test and build the manual.
#
#   make test   run all the tests
#   make info   build doc/dictate.info from doc/dictate.texi
#
# dictate.info and doc/dir are committed, so that C-h R dictate works
# without building anything.

EMACS ?= emacs

.PHONY: test info

test:
	$(EMACS) -Q --batch -L . -l test/dictate-test.el -f ert-run-tests-batch-and-exit

info:
	cd doc && makeinfo --no-split dictate.texi -o dictate.info
	cd doc && rm -f dir && install-info dictate.info dir
