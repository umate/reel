# The macOS app lives in macos/ (XcodeGen spec: macos/project.yml); build output goes to build/.
# Finder only loads Quick Action extensions from an installed app, so `make install` builds and copies Reel to ~/Applications.
APP = $(HOME)/Applications/Reel.app
BUILT = build/Build/Products/Release/Reel.app
# Optional: export DEVELOPMENT_TEAM=<your team ID> to sign with your Apple Development identity. A stable identity
# keeps macOS's Screen Recording and folder permissions across rebuilds; ad-hoc builds ask again after each one.
SIGN = $(if $(DEVELOPMENT_TEAM),CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM))
LSREGISTER = /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

install:
	xcodegen generate --quiet --spec macos/project.yml
	xcodebuild -project macos/Reel.xcodeproj -scheme Reel -configuration Release -derivedDataPath build -quiet $(SIGN)
	pkill -x Reel || true
	rm -rf "$(APP)" && mkdir -p "$(HOME)/Applications"
	cp -R "$(BUILT)" "$(APP)"
	$(LSREGISTER) -f "$(APP)"
	for ext in "$(BUILT)"/Contents/PlugIns/*.appex; do pluginkit -r "$$ext" 2>/dev/null || true; done # Xcode registers the build copy too; drop it so Finder has no duplicates
	for ext in "$(APP)"/Contents/PlugIns/*.appex; do pluginkit -a "$$ext"; pluginkit -e use -i "$$(defaults read "$$ext/Contents/Info" CFBundleIdentifier)"; done
	open "$(APP)"

test:
	xcodegen generate --quiet --spec macos/project.yml
	xcodebuild test -project macos/Reel.xcodeproj -scheme Reel -derivedDataPath build -quiet $(SIGN)

# Landing page: static files in website/, served by Cloudflare Pages. First run asks you to log in to Cloudflare.
site:
	npx wrangler pages deploy website --project-name reel
