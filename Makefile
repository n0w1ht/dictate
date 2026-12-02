# dictate: test and build the manual.
#
#   make test   run all the tests
#   make info   build doc/dictate.info from doc/dictate.texi
#   make ibus   install the IBus input method for dictate-desktop (sudo)
#
# dictate.info and doc/dir are committed, so that C-h R dictate works
# without building anything.

EMACS ?= emacs
LAYOUT ?= us
COMPONENT_DIR ?= /usr/share/ibus/component

.PHONY: test info ibus

test:
	$(EMACS) -Q --batch -L . -l test/dictate-test.el -f ert-run-tests-batch-and-exit

info:
	cd doc && makeinfo --no-split dictate.texi -o dictate.info
	cd doc && rm -f dir && install-info dictate.info dir

# IBus reads input methods only from $(COMPONENT_DIR); the engine itself
# stays here.  Log out and in, or run `ibus restart', to see it.
ibus:
	sed -e 's|@EXEC@|$(CURDIR)/ibus/dictate-ibus.py|' -e 's|@LAYOUT@|$(LAYOUT)|' \
	  ibus/dictate.xml.in > ibus/dictate.xml
	sudo install -m 644 ibus/dictate.xml $(COMPONENT_DIR)/dictate.xml
	rm -f ibus/dictate.xml
