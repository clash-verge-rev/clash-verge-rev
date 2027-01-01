.PHONY: build release test app run clean

build:
	swift build --product ClashVerge
	swift build --product ClashVergeScriptRunner

release:
	swift build -c release --product ClashVerge
	swift build -c release --product ClashVergeScriptRunner

test:
	./scripts/run-tests.sh

run: build
	CLASH_VERGE_DEV=1 swift run --skip-build ClashVerge

# Builds build/ClashVerge.app. Set MIHOMO_BINARY=/path/to/mihomo to embed a core.
app:
	./scripts/build-app.sh release

clean:
	swift package clean
	rm -rf build
