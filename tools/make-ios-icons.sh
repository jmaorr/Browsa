#!/bin/zsh
# Draws the app icons people can pick on iPhone and iPad (HomeIcon in BrowserCore) into App/Icons.xcassets, with the
# same code that draws them in the app. They're about 30 MB, so they're made here and not kept in the repository.
# XcodeGen runs this each time it makes the project (preGenCommand in project.yml). It takes about 15 seconds the first
# time, and does nothing until something it draws from changes.
set -euo pipefail
cd "${0:A:h}/.."

core=Packages/BrowserKit/Sources/BrowserCore
core_files=($core/{HomeIcon,AppIconDesign,OrbShape,OrbColors,SpaceRGB}.swift)
shader=Mac/Sources/Views/EmptyOrb.metal
view_files=(Mac/Sources/Views/OrbPicture.swift App/Sources/Shell/HomeIconPicture.swift)
out=App/Icons.xcassets
work=.build/ios-icons
stamp=$out/.drawn-from

now="$(cat tools/make-ios-icons.sh tools/ios-icons/main.swift $core_files $view_files $shader App/Browsa.icon/icon.json App/Browsa.icon/Assets/* | shasum -a 256)"
[[ -f $stamp && "$(<$stamp)" == "$now" ]] && exit 0

echo "Drawing the iPhone and iPad app icons…"
mkdir -p $work
# The grain can't be seen at this size, and nearly doubles the files.
xcrun -sdk macosx metal -DORB_GRAIN=0 -c $shader -o $work/orb.air 2>$work/metal.log || { cat $work/metal.log >&2; exit 1 }
xcrun -sdk macosx metallib $work/orb.air -o $work/default.metallib
# BrowserCore, only as much of it as this needs.
xcrun -sdk macosx swiftc -swift-version 5 -O -parse-as-library -emit-library -static -emit-module -module-name BrowserCore \
  -emit-module-path $work/BrowserCore.swiftmodule $core_files -o $work/libBrowserCore.a
xcrun -sdk macosx swiftc -swift-version 5 -O -I $work -L $work -lBrowserCore tools/ios-icons/main.swift $view_files -o $work/draw
$work/draw $out

# The standard icon, for its place beside the others in Settings: an app can't get a large picture of its own.
standard=$out/StandardIcon.imageset
composer="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
mkdir -p $standard
for style in Default Dark; do
  "$composer" App/Browsa.icon --export-image --output-file $PWD/$standard/$style.png --platform iOS --rendition $style \
    --width 420 --height 420 --scale 1 > $work/ictool.log 2>&1 && [[ -s $standard/$style.png ]] || { cat $work/ictool.log >&2; exit 1 }
done
cat > $standard/Contents.json <<'JSON'
{
  "images" : [
    { "idiom" : "universal", "filename" : "Default.png" },
    { "idiom" : "universal", "filename" : "Dark.png", "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ] }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
echo "$now" > $stamp
