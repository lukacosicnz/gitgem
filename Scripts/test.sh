#!/bin/bash
# Runs the tests, or some of them: Scripts/test.sh --filter GitKitTests
cd "$(dirname "$0")/../Packages/GitgemKit" && exec swift test --scratch-path ../../DerivedData/Package "$@"
