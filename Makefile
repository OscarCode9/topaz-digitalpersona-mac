APP := .build/USBCapture.app
BIN := $(APP)/Contents/MacOS/USBCapture
SOURCES := Sources/Readers.swift Sources/main.swift

.PHONY: build test probe check signature fingerprint
build: $(BIN)

$(BIN): $(SOURCES) Sources/Info.plist Makefile
	@mkdir -p "$(APP)/Contents/MacOS"
	@cp Sources/Info.plist "$(APP)/Contents/Info.plist"
	@xcrun swiftc -O $(SOURCES) -o "$(BIN)"
	@codesign --force --sign - "$(APP)"

test: .build/ReadersTests
	@.build/ReadersTests

.build/ReadersTests: Sources/Readers.swift Tests/ReadersTests.swift
	@mkdir -p .build
	@xcrun swiftc $^ -o "$@"

probe check signature fingerprint: $(BIN)
	@"$(BIN)" $@
