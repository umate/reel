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

# Signed, notarized download on GitHub Releases: `make release VERSION=1.1`. Needs DEVELOPMENT_TEAM, a Developer ID
# Application certificate, and notary credentials stored once with
# `xcrun notarytool store-credentials reel-notary --apple-id <email> --team-id <team>`, and the umate account in gh
# (`gh auth login`), used for the upload without switching the active gh account.
release:
	@test -n "$(VERSION)" -a -n "$(DEVELOPMENT_TEAM)" || { echo "usage: DEVELOPMENT_TEAM=<team> make release VERSION=1.1"; exit 1; }
	xcodegen generate --quiet --spec macos/project.yml
	xcodebuild -project macos/Reel.xcodeproj -scheme Reel -configuration Release -derivedDataPath build -quiet \
		CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
		MARKETING_VERSION=$(VERSION) CURRENT_PROJECT_VERSION=$(VERSION)
	rm -f build/Reel-$(VERSION).zip
	ditto -c -k --keepParent "$(BUILT)" build/Reel-$(VERSION).zip
	xcrun notarytool submit build/Reel-$(VERSION).zip --keychain-profile reel-notary --wait
	xcrun stapler staple "$(BUILT)" # fails unless Apple accepted the upload
	rm build/Reel-$(VERSION).zip && ditto -c -k --keepParent "$(BUILT)" build/Reel-$(VERSION).zip # re-zip with the ticket
	GH_TOKEN=$$(gh auth token --user umate) gh release create v$(VERSION) build/Reel-$(VERSION).zip --title "Reel $(VERSION)" --generate-notes

# Landing page: static files in website/, served by Cloudflare Workers (wrangler.jsonc). Pushes to main deploy it;
# this deploys by hand. First run asks you to log in to Cloudflare.
site:
	npx wrangler deploy
