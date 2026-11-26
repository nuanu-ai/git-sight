#!/bin/sh
# Drives the app's actions end to end through WorkspaceModel on a throwaway folder in .build: a push, a push git
# rejects, a worktree removed with its branch, and the workspace sync script, working and failing.
#   sh Scripts/actions_e2e.sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BUILD="$ROOT/.build/ActionsE2E"
mkdir -p "$BUILD"
cd "$BUILD"

# The app is an executable target, so its model is compiled straight into the driver.
swiftc -O -parse-as-library -module-name GitSightCore -emit-module -emit-library -static \
    "$ROOT"/Sources/GitSightCore/*.swift -o libGitSightCore.a
swiftc -O -parse-as-library -I . -L . -lGitSightCore \
    $(ls "$ROOT"/Sources/GitSight/*.swift | grep -v -e GitSightApp.swift) "$ROOT/VisualTests/ActionsEndToEnd.swift" -o actions-e2e

cd "$ROOT"
"$BUILD/actions-e2e" "$BUILD/workspace"
