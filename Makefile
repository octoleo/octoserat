SHELL := /usr/bin/env bash

.PHONY: test check

test:
	bash tests/run-tests.sh

check:
	bash -n octoserat.sh src/octoserat tests/*.sh
	./src/octoserat --config config/octoserat.conf.example --check
