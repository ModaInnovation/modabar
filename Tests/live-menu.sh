#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$HOME/agent-output/scratch"
work=$(mktemp -d "$HOME/agent-output/scratch/modabar-menu.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc Sources/modaBar/{Appearance,BarPresentation,Display,DrawerLayout,DrawerPanel,Hover,IconLayout,LiveReadings,Localization,MenuAccess,MenuArtwork,MenuClick,MenuItems}.swift \
    Tests/LiveMenu/Stress.swift -o "$work/Stress"
swiftc Tests/LiveMenu/Fixture.swift -o "$work/BarFixture"
swiftc Tests/LiveMenu/Verify.swift -o "$work/Verify"
cd "$work"
./Stress
./Verify "$@"
