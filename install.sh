#!/bin/zsh
# Copies the app that Xcode built last to ~/Applications and installs the /local-rev command.
set -e
setopt null_glob
builds=(~/Library/Developer/Xcode/DerivedData/LocalRev-*/Build/Products/Release/LocalRev.app(om))
[[ -n $builds ]] || { print -u2 "Build LocalRev in Xcode first."; exit 1 }
app=~/Applications/LocalRev.app
mkdir -p ~/Applications
rm -rf $app
ditto $builds[1] $app
rm -rf $app/Contents/PlugIns
codesign --force --sign - $app
$app/Contents/MacOS/LocalRev install-command
