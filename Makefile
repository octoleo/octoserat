SHELL := /bin/bash
DOC_DIR := $(DESTDIR)/usr/share/doc/octoserat

.PHONY: test check deb install

test:
	bash tests/run-tests.sh

check:
	@for file in src/octoserat lib/octoserat/* completions/octoserat scripts/*.sh tests/*.sh packaging/debian/{postinst,prerm,postrm}; do bash -n "$$file" || exit; done
	./src/octoserat --config config/octoserat.conf.example --check

deb:
	bash scripts/build-deb.sh

# Package maintainers may stage the common files without running any systemd commands.
install:
	install -Dm755 src/octoserat "$(DESTDIR)/usr/bin/octoserat"
	install -Dm644 completions/octoserat "$(DESTDIR)/usr/share/bash-completion/completions/octoserat"
	install -dm755 "$(DESTDIR)/usr/share/man/man1"
	gzip -9nc man/man1/octoserat.1 > "$(DESTDIR)/usr/share/man/man1/octoserat.1.gz"
	install -Dm755 lib/octoserat/configure "$(DESTDIR)/usr/lib/octoserat/configure"
	install -Dm644 lib/octoserat/commands "$(DESTDIR)/usr/lib/octoserat/commands"
	install -m644 lib/octoserat/{stages,coordinator} "$(DESTDIR)/usr/lib/octoserat/"
	install -Dm644 VERSION "$(DESTDIR)/usr/share/octoserat/VERSION"
	install -Dm644 systemd/octoserat.service "$(DESTDIR)/usr/lib/systemd/user/octoserat.service"
	install -Dm644 systemd/50-octoserat.preset "$(DESTDIR)/usr/lib/systemd/user-preset/50-octoserat.preset"
	install -Dm644 README.md "$(DOC_DIR)/README.md"
	install -Dm644 LICENSE "$(DOC_DIR)/copyright"
	gzip -9nc CHANGELOG.md > "$(DOC_DIR)/changelog.gz"
	install -Dm644 config/octoserat.conf.example "$(DOC_DIR)/examples/octoserat.conf.example"
	install -Dm644 examples/project/octoserat-demo.service "$(DOC_DIR)/examples/project/octoserat-demo.service"
	install -Dm644 examples/project/schedule.conf "$(DOC_DIR)/examples/project/schedule.conf"
