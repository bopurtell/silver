EMACS ?= emacs
package := silver-0.3.0
archive := ../_build/emacs/$(package).tar
sources := silver-pkg.el silver-client.el silver-data.el silver-overview.el silver-asic.el silver-dashboard.el silver-share.el silver-share-fs.py silver.el

.PHONY: package install test test-live
package: $(archive)

$(archive): $(sources) Makefile
	mkdir -p $(dir $@)
	tar -cf $@ --transform='s,^,$(package)/,' $(sources)

install: package
	$(EMACS) -Q --batch -l package --eval '(package-initialize)' \
	  --eval "(setq package-selected-packages '(silver))" \
	  --eval '(package-install-file (expand-file-name "$(archive)"))'

test:
	$(EMACS) -Q --batch -L . -l test/silver-client-test.el \
	  -l test/silver-share-test.el \
	  -l test/silver-data-test.el -l test/silver-ui-test.el \
	  -l test/silver-asic-test.el -l test/silver-overview-test.el \
	  -l test/silver-dashboard-test.el \
	  -f ert-run-tests-batch-and-exit

test-live:
	python3 -B test/run-live-smoke.py --emacs "$(EMACS)"
	python3 -B test/run-live-share.py --emacs "$(EMACS)"
