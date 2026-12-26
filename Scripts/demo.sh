#!/bin/bash
# Runs the app without real repos, see Packages/GitgemKit/Sources/GitgemDemo: Scripts/demo.sh run --demo
cd "$(dirname "$0")/../Packages/GitgemKit" && exec swift run --scratch-path ../../DerivedData/Package GitgemDemo "$@"
