APP := .build/USBCapture.app
BIN := $(APP)/Contents/MacOS/USBCapture
SOURCES := Sources/Readers.swift Sources/main.swift

.PHONY: build test probe check signature fingerprint
build: $(BIN)

$(BIN): $(SOURCES) Sources/DP5300.h Sources/Info.plist Makefile
	@mkdir -p "$(APP)/Contents/MacOS"
	@cp Sources/Info.plist "$(APP)/Contents/Info.plist"
	@xcrun swiftc -import-objc-header Sources/DP5300.h -O $(SOURCES) -o "$(BIN)"
	@codesign --force --sign - "$(APP)"

test: .build/ReadersTests
	@.build/ReadersTests

.build/ReadersTests: Sources/Readers.swift Tests/ReadersTests.swift Sources/DP5300.h
	@mkdir -p .build
	@xcrun swiftc -import-objc-header Sources/DP5300.h $(filter %.swift,$^) -o "$@"

probe check signature fingerprint: $(BIN)
	@"$(BIN)" $@
