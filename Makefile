.PHONY: app run install clean

app:
	./scripts/build-app.sh

run: app
	open Vision.app

install: app
	rm -rf /Applications/Vision.app
	cp -R Vision.app /Applications/

clean:
	rm -rf .build Vision.app
