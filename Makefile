SWIFT := /Library/Developer/CommandLineTools/usr/bin/swift
ifeq ($(wildcard $(SWIFT)),)
SWIFT := swift
endif

CLT_CXX := /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/include/c++/v1
ifneq ($(wildcard $(CLT_CXX)),)
SWIFT_FLAGS := -Xcxx -isystem -Xcxx $(CLT_CXX)
endif

.PHONY: build release test app install doctor demo bench clean

build:
	$(SWIFT) build $(SWIFT_FLAGS)

release:
	$(SWIFT) build -c release $(SWIFT_FLAGS)

test:
	$(SWIFT) run $(SWIFT_FLAGS) GlideSelfTest

app:
	./scripts/build-app.sh

install: app
	mkdir -p ~/Applications ~/.local/bin
	rm -rf ~/Applications/Pip.app
	cp -R dist/Pip.app ~/Applications/Pip.app
	ln -sf ~/Applications/Pip.app/Contents/Resources/bin/pip-voice ~/.local/bin/pip-voice
	@echo "Installed ~/Applications/Pip.app and ~/.local/bin/pip-voice"

doctor:
	$(SWIFT) run glide doctor

demo:
	$(SWIFT) run glide demo

bench:
	$(SWIFT) run glide bench

clean:
	rm -rf .build dist
