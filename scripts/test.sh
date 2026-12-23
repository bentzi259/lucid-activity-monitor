#!/bin/zsh
# Runs the unit tests (Swift Testing). With Command Line Tools only, the Testing framework
# path must be given explicitly; with Xcode selected it is found automatically.
set -euo pipefail
cd "${0:A:h}/.."
EXTRA=()
if [[ "$(xcode-select -p)" == *CommandLineTools* ]]; then
  F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
  L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
  EXTRA=(-Xswiftc -F -Xswiftc $F -Xlinker -F -Xlinker $F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L)
fi
swift test --scratch-path "${SCRATCH:-.build}" "${EXTRA[@]}" "$@"
