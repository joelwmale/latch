APP := Latch.app
BUILT := build/dd/Build/Products/Release/$(APP)
INSTALLED := /Applications/$(APP)
BUNDLE_ID := com.joelmale.Latch
DATA := $(HOME)/Library/Application Support/Latch
XCODEBUILD := xcodebuild -project Latch.xcodeproj -scheme Latch -derivedDataPath build/dd

.PHONY: project build test test-release install fresh restore release

project:
	xcodegen generate --quiet

build: project
	$(XCODEBUILD) -configuration Release build -quiet

test: project
	$(XCODEBUILD) test

# Runs the latency targets too, which only apply to optimized code.
test-release: project
	$(XCODEBUILD) -configuration Release ENABLE_TESTABILITY=YES test

install: build
	-pkill -x Latch; sleep 0.5
	rm -rf "$(INSTALLED)"
	ditto "$(BUILT)" "$(INSTALLED)"
	codesign --verify --deep --strict "$(INSTALLED)"
	open "$(INSTALLED)"

# First launch as if newly downloaded: settings, permissions and the welcome tour reset.
# History, aliases and query memory are moved aside, not deleted: `make restore` brings them back.
fresh: build
	-pkill -x Latch; sleep 0.5
	rm -rf "$(INSTALLED)"
	-defaults delete $(BUNDLE_ID)
	-tccutil reset Accessibility $(BUNDLE_ID)
	-tccutil reset AppleEvents $(BUNDLE_ID)
	if [ -d "$(DATA)" ]; then mv "$(DATA)" "$(DATA) backup $$(date +%Y%m%d-%H%M%S)"; fi
	ditto "$(BUILT)" "$(INSTALLED)"
	codesign --verify --deep --strict "$(INSTALLED)"
	open "$(INSTALLED)"

# Puts the newest backup from `make fresh` back, keeping the welcome tour done.
restore:
	-pkill -x Latch; sleep 0.5
	latest="$$(ls -d "$(DATA) backup "* 2>/dev/null | sort | tail -1)"; \
	if [ -z "$$latest" ]; then echo "No backup found"; exit 1; fi; \
	rm -rf "$(DATA)"; mv "$$latest" "$(DATA)"
	open "$(INSTALLED)"

# Signed, notarized DMG, appcast and Homebrew cask in build/release/$(VERSION).
# PUBLISH=1 also creates the GitHub release.
release:
	Tools/release.sh $(VERSION) $(if $(PUBLISH),--publish)
