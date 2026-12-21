#!/bin/bash
mkdir -p "$PWD/.build/cache" "$PWD/.build/modules"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
export XDG_CACHE_HOME="$PWD/.build/cache"
