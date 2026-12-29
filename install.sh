#!/bin/zsh
# Copies the app that Xcode built from this checkout to ~/Applications and installs the /local-rev command.
set -e
setopt null_glob
checkout=${0:A:h}

# Every checkout of LocalRev has its own build folder, and only its info.plist says which one it belongs to.
for info in ~/Library/Developer/Xcode/DerivedData/LocalRev-*/info.plist; do
    project=$(plutil -extract WorkspacePath raw $info 2>/dev/null) || continue
    [[ ${project:A} == $checkout/LocalRev.xcodeproj ]] && build=${info:h}/Build/Products/Release/LocalRev.app
done
[[ -d $build ]] || { print -u2 "Build LocalRev in Xcode first (⌘B)."; exit 1 }

newer=($(find $checkout/LocalRev $checkout/LocalRev.xcodeproj/project.xcproj -type f ! -name .DS_Store -newer $build/Contents/MacOS/LocalRev))
if [[ -n $newer ]]; then
    print -u2 "The code changed after the last build, such as ${newer[1]#$checkout/}. Build it again in Xcode (⌘B), then repeat this."
    exit 1
fi

app=~/Applications/LocalRev.app
mkdir -p ~/Applications
rm -rf $app
ditto $build $app
rm -rf $app/Contents/PlugIns
codesign --force --sign - $app
$app/Contents/MacOS/LocalRev install-command
