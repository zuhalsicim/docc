#!/usr/bin/env bash
# Checks the fix for daisytuner/docc#1274 with the real docc linker driver (llvm/driver/linker.cpp) and a stand-in
# DOCC plugin. LLVM 24: plugin options go through --pass-plugin-arg. LLVM 21: the command line is unchanged.
set -euo pipefail

here=$(pwd)
work=$here/work
rm -rf "$work"
mkdir -p "$work"
failures=0

expect() { # expect <file> <fixed string>
    if grep -qF -- "$2" "$1"; then echo "  ok: has '$2'"; else echo "  FAIL: missing '$2'"; failures=$((failures + 1)); fi
}
reject() { # reject <file> <fixed string>
    if grep -qF -- "$2" "$1"; then echo "  FAIL: has '$2'"; failures=$((failures + 1)); else echo "  ok: no '$2'"; fi
}

# The ParseArguments callback, taken verbatim from the patched llvm/src/plugin.cpp
awk '/^#if LLVM_PLUGIN_API_VERSION >= 3$/ {p = 1} p {print} p && /^#endif$/ {exit}' \
    docc-fix/llvm/src/plugin.cpp > "$work/parse_plugin_arguments.inc"
echo "== callback taken from docc-fix/llvm/src/plugin.cpp"
cat "$work/parse_plugin_arguments.inc"

build() { # build <name> <llvm major> <docc checkout>
    local name=$1 v=$2 src=$3 cfg=llvm-config-$2
    local dir=$work/$name
    mkdir -p "$dir/root" "$dir/out"
    cp "$src/llvm/driver/linker.cpp" "$src/llvm/driver/utils.h" "$dir/"
    # linker.cpp hard-codes ld.lld-21; the copy runs the lld of the LLVM it is built against
    sed -i "s/\"ld\.lld-21\"/\"ld.lld-$v\"/" "$dir/linker.cpp"
    clang++-$v $($cfg --cxxflags) -std=c++20 -fexceptions -O1 "$dir/linker.cpp" -o "$dir/docc-ld" \
        $($cfg --ldflags) $($cfg --link-shared --libs) -Wl,-rpath,"$($cfg --libdir)"
    clang++-$v $($cfg --cxxflags) -std=c++20 -fPIC -shared -I"$work" plugin/test_plugin.cpp \
        -o "$dir/root/libdocc_llvm_pass.so"
    clang-$v -flto=thin -O2 -c plugin/test.c -o "$dir/test.o"
}

link() { # link <name> <extra driver args...>; the driver's stderr goes to <name>/log.txt
    local name=$1
    shift
    local dir=$work/$name
    (cd "$dir" && ./docc-ld -v -shared test.o -o out/libtest.so -mllvm=-docc-root=CMake:"$dir/root" "$@") \
        > "$dir/log.txt" 2>&1 && echo "  ok: link succeeded" || { echo "  FAIL: link failed"; failures=$((failures + 1)); }
    cat "$dir/log.txt"
    grep '^ lto: ' "$dir/log.txt" > "$dir/lto.txt" || true
}

build fix-24 24 docc-fix
build fix-21 21 docc-fix
build main-21 21 docc-main
build main-24 24 docc-main

echo
echo "== 1. Fix, LLVM 24: plugin options become --pass-plugin-arg=DOCC,<arg>"
link fix-24 -mllvm=-docc-einsum
expect "$work/fix-24/lto.txt" "--load-pass-plugin="
expect "$work/fix-24/lto.txt" "--pass-plugin-arg=DOCC,-docc-root=CMake:"
expect "$work/fix-24/lto.txt" "--pass-plugin-arg=DOCC,-docc-einsum"
expect "$work/fix-24/lto.txt" "--pass-plugin-arg=DOCC,-docc-combined-index=out/libtest.so.index.bc"
reject "$work/fix-24/lto.txt" "-mllvm=-load="
reject "$work/fix-24/lto.txt" "-mllvm=-docc"
expect "$work/fix-24/log.txt" "plugin saw: docc-einsum=1 print-globalcfgs= docc-combined-index=out/libtest.so.index.bc"

echo
echo "== 2. Fix, LLVM 24: the documented global CFG option without the docc- prefix (single link)"
link fix-24 -mllvm=-docc-link=single -mllvm=-print-globalcfgs=main
expect "$work/fix-24/lto.txt" "--pass-plugin-arg=DOCC,-print-globalcfgs=main"
expect "$work/fix-24/log.txt" "plugin saw: docc-einsum=0 print-globalcfgs=main"

echo
echo "== 3. Fix, LLVM 21: same command line as main"
link fix-21 -mllvm=-docc-einsum
link main-21 -mllvm=-docc-einsum
expect "$work/fix-21/lto.txt" "-mllvm=-load="
expect "$work/fix-21/lto.txt" "-mllvm=-docc-einsum"
reject "$work/fix-21/lto.txt" "--pass-plugin-arg"
expect "$work/fix-21/log.txt" "plugin saw: docc-einsum=1"
if diff <(sed "s|$work/fix-21|DIR|g" "$work/fix-21/lto.txt") <(sed "s|$work/main-21|DIR|g" "$work/main-21/lto.txt"); then
    echo "  ok: lto command identical to main"
else
    echo "  FAIL: lto command differs from main"
    failures=$((failures + 1))
fi

echo
echo "== 4. Main, LLVM 24: the old -mllvm=-load= command still works on LLVM 24"
link main-24 -mllvm=-docc-einsum
expect "$work/main-24/lto.txt" "-mllvm=-load="
expect "$work/main-24/log.txt" "plugin saw: docc-einsum=1"

echo
echo "== 5. lld 24 without -mllvm=-load= (what LLVM 25 leaves): -mllvm cannot reach the plugin's options"
dir=$work/fix-24
if ld.lld-24 -shared --load-pass-plugin="$dir/root/libdocc_llvm_pass.so" -mllvm=-docc-einsum \
    "$dir/test.o" -o "$dir/out/no-load.so" > "$dir/no-load.txt" 2>&1; then
    echo "  FAIL: link succeeded"
    failures=$((failures + 1))
else
    echo "  ok: link failed"
fi
cat "$dir/no-load.txt"
expect "$dir/no-load.txt" "Unknown command line argument '-docc-einsum'"

echo
echo "== 6. lld 24: an unknown plugin option is reported through ParseArguments"
if ld.lld-24 -shared --load-pass-plugin="$dir/root/libdocc_llvm_pass.so" --pass-plugin-arg=DOCC,-docc-nope \
    "$dir/test.o" -o "$dir/out/unknown.so" > "$dir/unknown.txt" 2>&1; then
    echo "  FAIL: link succeeded"
    failures=$((failures + 1))
else
    echo "  ok: link failed"
fi
cat "$dir/unknown.txt"
expect "$dir/unknown.txt" "-docc-nope"

echo
if [ "$failures" -ne 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
