#!/bin/bash
# Clicks through the app on throwaway repos, in the background, and compares what it did with what git says: Scripts/scenarios.sh [name …]
cd "$(dirname "$0")/.." || exit 1
swift build --quiet --package-path Packages/GitgemKit --scratch-path DerivedData/Package --product GitgemDemo && exec python3 Scripts/scenarios/run.py "$@"
