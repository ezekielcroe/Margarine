#!/bin/zsh
# Runs Margarine's logic tests. Needs Xcode (for swiftc) and Node.js. No simulator.
#   Tests/run-tests.sh
set -euo pipefail
cd "$(dirname "$0")/.."
app=Margarine
result=0

echo "== Reader page (md-plugins.js)"
node Tests/reader/md-plugins.test.js || result=1

echo "== Swift logic"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
xcrun swiftc -swift-version 6 -o "$build/tests" \
  "$app/Export/AnnotationExport.swift" \
  "$app/Folder/DeepLink.swift" \
  "$app/Folder/FolderSearch.swift" \
  "$app/Models/FrontMatter.swift" \
  "$app/Folder/FolderScanner.swift" \
  "$app/Folder/FolderAccess.swift" \
  "$app/Folder/ZipArchive.swift" \
  "$app/Folder/HTMLTree.swift" \
  "$app/Folder/Epub.swift" \
  "$app/Folder/Contents.swift" \
  "$app/Folder/ShelfList.swift" \
  "$app/Folder/ReadingSpan.swift" \
  "$app/Folder/EpubMarkdown.swift" \
  "$app/Models/LenientDecoding.swift" \
  "$app/Models/ReadingClock.swift" \
  Tests/swift/*.swift
"$build/tests" || result=1

exit $result
