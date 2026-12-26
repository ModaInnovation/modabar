#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$HOME/agent-output/scratch"
work=$(mktemp -d "$HOME/agent-output/scratch/modabar-menu.XXXXXX")
trap 'rm -rf "$work"' EXIT
swift build >/dev/null
bin_dir=$(swift build --show-bin-path)
swift_flags=(-I "$bin_dir")
[[ -d "$bin_dir/Modules" ]] && swift_flags+=(-I "$bin_dir/Modules")
kit_objects=()
shopt -s nullglob
for module in ModaAppCore ModaDesign ModaDiagnostics ModaPermissions; do
    if [[ -f "$bin_dir/${module}.o" ]]; then
        kit_objects+=("$bin_dir/${module}.o")
    else
        kit_objects+=("$bin_dir/${module}.build/"*.o)
    fi
done
shopt -u nullglob
swiftc "${swift_flags[@]}" \
    Sources/modaBar/{AccessGuide,Appearance,BarPresentation,Diagnostics,Display,DrawerLayout,FloatingBarPanel,Hover,IconLayout,LiveReadings,Localization,MenuAccess,MenuArtwork,MenuClick,MenuItems,MenuSearch,WindowListSampler}.swift \
    Tests/LiveMenu/Stress.swift "${kit_objects[@]}" -o "$work/Stress"
swiftc Tests/LiveMenu/Fixture.swift -o "$work/BarFixture"
swiftc Tests/LiveMenu/Verify.swift -o "$work/Verify"
cd "$work"
./Stress
./Verify "$@"
