#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$HOME/agent-output/scratch"
work=$(mktemp -d "$HOME/agent-output/scratch/modabar-menu.XXXXXX")
trap 'rm -rf "$work"' EXIT
swift build --build-tests >/dev/null
bin_dir=$(swift build --show-bin-path)
swift_flags=(-I "$bin_dir" -F "$bin_dir" -Xlinker -rpath -Xlinker "$bin_dir")
[[ -d "$bin_dir/Modules" ]] && swift_flags+=(-I "$bin_dir/Modules")
kit_objects=()
shopt -s nullglob
# 使用和单元测试相同的应用模块，避免手写源文件列表漏掉依赖。
app_objects=("$bin_dir"/ExecutableModules/modaBar-*-testable.o)
if [[ ${#app_objects[@]} -eq 0 ]]; then
    app_objects=("$bin_dir"/modaBar.build/*.o)
fi
for module in ModaAppCore ModaDesign ModaDiagnostics ModaPermissions ModaUpdate ModaHotKey; do
    if [[ -f "$bin_dir/${module}.o" ]]; then
        kit_objects+=("$bin_dir/${module}.o")
    else
        kit_objects+=("$bin_dir/${module}.build/"*.o)
    fi
done
shopt -u nullglob
swiftc -parse-as-library "${swift_flags[@]}" -framework Sparkle \
    Tests/LiveMenu/Stress.swift "${app_objects[@]}" "${kit_objects[@]}" -o "$work/Stress"
swiftc Tests/LiveMenu/Fixture.swift -o "$work/BarFixture"
swiftc Tests/LiveMenu/Verify.swift -o "$work/Verify"
cd "$work"
./Stress
./Verify "$@"
