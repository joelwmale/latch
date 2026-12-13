#!/bin/zsh
# Builds, signs, notarizes and packages a release: build/release/<version>/ ends up with
# Latch-<version>.dmg, appcast.xml and latch.rb (the Homebrew cask).
#
#   Tools/release.sh 0.2.0            build and notarize only
#   Tools/release.sh 0.2.0 --publish  also create the GitHub release and upload both files
#
# Needs: the "Developer ID Application" certificate, notarization credentials stored with
#   xcrun notarytool store-credentials latch-notary --apple-id <id> --team-id FJBJWD9MD8
# and the Sparkle signing key in the login keychain (generate_keys --account latch).
set -euo pipefail

VERSION=${1:?usage: Tools/release.sh <version> [--publish]}
PUBLISH=${2:-}
REPO=joelwmale/latch
IDENTITY="Developer ID Application: Joel Male (FJBJWD9MD8)"
NOTARY_PROFILE=latch-notary
ROOT=${0:A:h:h}
OUT=$ROOT/build/release/$VERSION
DD=$ROOT/build/release-dd
APP=$DD/Build/Products/Release/Latch.app
DMG=$OUT/Latch-$VERSION.dmg
SPARKLE_BIN=$DD/SourcePackages/artifacts/sparkle/Sparkle/bin

cd $ROOT
if [[ -n $(git status --porcelain) ]]; then
    echo "Commit or stash your changes first: a release is built from what is committed." >&2
    exit 1
fi
if [[ $PUBLISH == --publish ]] && gh release view v$VERSION --repo $REPO >/dev/null 2>&1; then
    echo "v$VERSION is already released." >&2
    exit 1
fi
# Sparkle compares build numbers, so each release needs a higher one than the last.
BUILD=$(git rev-list --count HEAD)

rm -rf $OUT && mkdir -p $OUT
xcodegen generate --quiet
xcodebuild -project Latch.xcodeproj -scheme Latch -configuration Release -derivedDataPath $DD \
    MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD \
    CODE_SIGN_IDENTITY="$IDENTITY" OTHER_CODE_SIGN_FLAGS="--timestamp" \
    clean build -quiet

# Notarization needs every nested executable signed with the Developer ID, a timestamp and
# the hardened runtime. Sparkle's helpers ship signed by Sparkle, so they are re-signed,
# innermost first, then the app itself.
SPARKLE=$APP/Contents/Frameworks/Sparkle.framework
sign() { codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"; }
sign $SPARKLE/Versions/B/XPCServices/Installer.xpc
sign --preserve-metadata=entitlements $SPARKLE/Versions/B/XPCServices/Downloader.xpc
sign $SPARKLE/Versions/B/Autoupdate
sign $SPARKLE/Versions/B/Updater.app
sign $SPARKLE
sign $APP/Contents/Frameworks/LatchCore.framework
sign --entitlements Latch/Latch.entitlements $APP
codesign --verify --deep --strict $APP

ditto -c -k --keepParent $APP $OUT/Latch.zip
xcrun notarytool submit $OUT/Latch.zip --keychain-profile $NOTARY_PROFILE --wait
xcrun stapler staple $APP
rm $OUT/Latch.zip

STAGING=$OUT/dmg
mkdir -p $STAGING
ditto $APP $STAGING/Latch.app
ln -s /Applications $STAGING/Applications
hdiutil create -volname Latch -srcfolder $STAGING -ov -format UDZO $DMG -quiet
rm -rf $STAGING
codesign --timestamp --sign "$IDENTITY" $DMG
xcrun notarytool submit $DMG --keychain-profile $NOTARY_PROFILE --wait
xcrun stapler staple $DMG
spctl --assess --type open --context context:primary-signature -v $DMG

$SPARKLE_BIN/generate_appcast --account latch \
    --download-url-prefix https://github.com/$REPO/releases/download/v$VERSION/ \
    --link https://github.com/$REPO $OUT

SHA=$(shasum -a 256 $DMG | cut -d' ' -f1)
sed -e "s/{{VERSION}}/$VERSION/g" -e "s/{{SHA256}}/$SHA/g" Tools/latch.rb.template > $OUT/latch.rb

echo "Built $DMG (build $BUILD)"
if [[ $PUBLISH == --publish ]]; then
    gh release create v$VERSION $DMG $OUT/appcast.xml --repo $REPO --title "Latch $VERSION" --generate-notes
    echo "Published https://github.com/$REPO/releases/tag/v$VERSION"
fi
