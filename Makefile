.PHONY: test build app install run clean

test:
	swift test --parallel

build:
	swift build -c release

app:
	./Scripts/build_app.sh --no-install

install:
	./Scripts/build_app.sh

run: install
	open -a /Applications/SPLBar.app

clean:
	rm -rf .build dist
