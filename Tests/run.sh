#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/SpoolroomTests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
cache="$test_dir/module-cache"
xcrun swiftc -swift-version 5 -module-cache-path "$cache" \
  Native/Model.swift Native/InventoryMerge.swift Tests/merge/InventoryMergeTests.swift \
  -o "$test_dir/merge"
"$test_dir/merge"
xcrun swiftc -swift-version 5 -module-cache-path "$cache" \
  Native/Model.swift Native/Store.swift Tests/store/InventoryStoreTests.swift \
  -o "$test_dir/store"
"$test_dir/store"
xcrun swiftc -swift-version 5 -module-cache-path "$cache" \
  Native/Model.swift Mobile/BarcodeCatalog.swift Tests/barcode/BarcodeCatalogTests.swift \
  -o "$test_dir/catalog"
"$test_dir/catalog"
xcrun swiftc -swift-version 5 -D SPOOLROOM_ICLOUD -module-cache-path "$cache" \
  Native/Model.swift Native/Store.swift Native/InventoryMerge.swift Native/CloudSync.swift \
  Tests/sync/CloudSyncTests.swift -o "$test_dir/sync"
"$test_dir/sync"
