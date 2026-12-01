#!/bin/bash
# Creates an application and component archive from the locally compiled release.
set -euo pipefail
cd "$(dirname "$0")"
component='Taktwerft W8.component'
app='Taktwerft W8 Audition.app'
# Finder/iCloud may attach FinderInfo to named bundles on a Documents volume.
# The signed, extensionless bundles are the authoritative native build outputs.
for bundle in sealed-unit sealed-audition 'sealed-audition/Contents/Resources/W8 Unit'; do
    /usr/bin/codesign --verify --strict "build/$bundle"
done
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "build/sealed-unit/Contents/Info.plist")
out="$PWD/build/packages"
mkdir -p "$out"
name="Taktwerft W8 Studio $version - Native"
stage=$(mktemp -d "$out/staging.XXXXXX")
mkdir -p "$stage/$name"
/usr/bin/ditto --norsrc --noextattr build/sealed-unit "$stage/$name/$component"
/usr/bin/ditto --norsrc --noextattr build/sealed-audition "$stage/$name/$app"
# --norsrc prevents the creation of a __MACOSX resource-fork tree for these bundles.
/usr/bin/ditto --norsrc --noextattr -c -k --keepParent "$stage/$name" "$stage/native.zip"
mkdir "$stage/unpacked"
/usr/bin/ditto -x -k "$stage/native.zip" "$stage/unpacked"
unpacked="$stage/unpacked/$name"
/usr/bin/ditto --norsrc --noextattr "$unpacked/$component" "$stage/checked-unit"
/usr/bin/ditto --norsrc --noextattr "$unpacked/$app" "$stage/checked-audition"
for bundle in checked-unit checked-audition 'checked-audition/Contents/Resources/W8 Unit'; do
    /usr/bin/codesign --verify --strict "$stage/$bundle"
done
build/bridge_tests "$unpacked/$component"
"$unpacked/$app/Contents/MacOS/Audition" --check-audition
mv "$stage/native.zip" "$out/$name.zip"
printf 'Verified %s/%s.zip\n' "$out" "$name"
