#!/bin/sh
set -eu

developer_dir="$(xcode-select -p 2>/dev/null || true)"
testing_frameworks="$developer_dir/Library/Developer/Frameworks"
testing_runtime="$developer_dir/Library/Developer/usr/lib"

if [ -d "$testing_frameworks/Testing.framework" ] && [ -f "$testing_runtime/lib_TestingInterop.dylib" ]; then
    exec swift test \
        -Xswiftc -F -Xswiftc "$testing_frameworks" \
        -Xlinker -rpath -Xlinker "$testing_frameworks" \
        -Xlinker -rpath -Xlinker "$testing_runtime" \
        "$@"
fi

exec swift test "$@"
