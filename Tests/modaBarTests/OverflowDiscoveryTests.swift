import AppKit
import Foundation
import MachO
import os
import Testing
@testable import modaBar

struct OverflowDiscoveryTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("modabar-overflow-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeAppBundle(at url: URL, executableName: String = "TestApp", lsUIElement: Any? = true,
                               lsBackgroundOnly: Any? = nil, executableData: Data? = nil) throws -> URL {
        let macOSDir = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        var plist: [String: Any] = ["CFBundleExecutable": executableName, "CFBundleIdentifier": "com.example.\(executableName.lowercased())"]
        if let lsUIElement { plist["LSUIElement"] = lsUIElement }
        if let lsBackgroundOnly { plist["LSBackgroundOnly"] = lsBackgroundOnly }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        try (executableData ?? makeThinMachO64(sectionName: "__objc_methname", content: "statusItemWithLength:"))
            .write(to: macOSDir.appendingPathComponent(executableName))
        return url
    }

    private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private func appendBE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    private func appendFixedCString(_ data: inout Data, _ text: String, length: Int) {
        var bytes = Array(text.utf8.prefix(length))
        if bytes.count < length { bytes.append(contentsOf: repeatElement(0, count: length - bytes.count)) }
        data.append(contentsOf: bytes)
    }

    private func makeThinMachO64(cputype: Int32 = CPU_TYPE_ARM64, sectionName: String, content: String) -> Data {
        let payload = Data((content + "\0").utf8)
        let segmentCmdSize: UInt32 = 72 + 80
        let sectionOffset: UInt32 = 32 + segmentCmdSize
        var data = Data()
        appendLE(&data, MH_MAGIC_64); appendLE(&data, UInt32(bitPattern: cputype)); appendLE(&data, UInt32(0))
        appendLE(&data, UInt32(MH_EXECUTE)); appendLE(&data, UInt32(1)); appendLE(&data, segmentCmdSize)
        appendLE(&data, UInt32(0)); appendLE(&data, UInt32(0))
        appendLE(&data, UInt32(LC_SEGMENT_64)); appendLE(&data, segmentCmdSize)
        appendFixedCString(&data, "__TEXT", length: 16)
        appendLE(&data, UInt64(0x100000000)); appendLE(&data, UInt64(payload.count)); appendLE(&data, UInt64(0))
        appendLE(&data, UInt64(UInt64(sectionOffset) + UInt64(payload.count)))
        appendLE(&data, UInt32(5)); appendLE(&data, UInt32(5)); appendLE(&data, UInt32(1)); appendLE(&data, UInt32(0))
        appendFixedCString(&data, sectionName, length: 16); appendFixedCString(&data, "__TEXT", length: 16)
        appendLE(&data, UInt64(0x100000000)); appendLE(&data, UInt64(payload.count)); appendLE(&data, sectionOffset)
        for _ in 0..<7 { appendLE(&data, UInt32(0)) }
        data.append(payload)
        return data
    }

    private func makeFatMachO(slices: [(cputype: Int32, data: Data)], is64BitFat: Bool) -> Data {
        var out = Data()
        appendBE(&out, is64BitFat ? FAT_MAGIC_64 : FAT_MAGIC)
        appendBE(&out, UInt32(slices.count))
        var offset = UInt64(8 + slices.count * (is64BitFat ? 32 : 20))
        let aligned = slices.map { slice -> (Int32, UInt64, Data) in
            offset += (8 - (offset % 8)) % 8
            defer { offset += UInt64(slice.data.count) }
            return (slice.cputype, offset, slice.data)
        }
        for (cpu, sliceOffset, sliceData) in aligned {
            appendBE(&out, UInt32(bitPattern: cpu)); appendBE(&out, UInt32(0))
            if is64BitFat {
                appendBE(&out, sliceOffset); appendBE(&out, UInt64(sliceData.count)); appendBE(&out, UInt32(3)); appendBE(&out, UInt32(0))
            } else {
                appendBE(&out, UInt32(sliceOffset)); appendBE(&out, UInt32(sliceData.count)); appendBE(&out, UInt32(3))
            }
        }
        for (_, sliceOffset, sliceData) in aligned {
            if UInt64(out.count) < sliceOffset { out.append(contentsOf: repeatElement(0, count: Int(sliceOffset - UInt64(out.count)))) }
            out.append(sliceData)
        }
        return out
    }

    private func entry(pid: pid_t = 100, key: String, section: MenuSection = .drawer, isOverflow: Bool = false,
                       obscured: Bool = false, omitted: Bool = false, ephemeral: Bool = false,
                       overflowExpanded: Bool = false, canMove: Bool = true,
                       frame: CGRect = CGRect(x: 100, y: 0, width: 24, height: 24)) -> MenuEntry {
        MenuEntry(pid: pid, name: key, systemSymbol: nil, frame: frame,
                  element: AXUIElementCreateApplication(pid), isOverflow: isOverflow, inDrawer: section != .visible,
                  key: key, alwaysHidden: section == .hidden, canMove: canMove, obscured: obscured,
                  overflowExpanded: overflowExpanded, omitted: omitted, ephemeral: ephemeral)
    }

    private var overflowControl: MenuEntry { entry(pid: 99, key: "", isOverflow: true, canMove: false) }

    @Test func machOScannerDetectsThinFatAndRejectsInvalidBinariesAndInvalidatesCache() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scanner = MachOStatusBarScanner()

        let methURL = dir.appendingPathComponent("meth")
        try makeThinMachO64(sectionName: "__objc_methname", content: "statusItemWithLength:").write(to: methURL)
        #expect(scanner.referencesStatusBar(executableURL: methURL))

        let cstrURL = dir.appendingPathComponent("cstring")
        try makeThinMachO64(sectionName: "__cstring", content: "SwiftUI.MenuBarExtra").write(to: cstrURL)
        #expect(scanner.referencesStatusBar(executableURL: cstrURL))

        #if arch(arm64)
        let hostCPU = CPU_TYPE_ARM64
        let otherCPU = CPU_TYPE_X86_64
        #else
        let hostCPU = CPU_TYPE_X86_64
        let otherCPU = CPU_TYPE_ARM64
        #endif

        let fat32URL = dir.appendingPathComponent("fat32")
        try makeFatMachO(slices: [
            (otherCPU, makeThinMachO64(cputype: otherCPU, sectionName: "__cstring", content: "noMatch")),
            (hostCPU, makeThinMachO64(cputype: hostCPU, sectionName: "__objc_classname", content: "NSStatusBar")),
        ], is64BitFat: false).write(to: fat32URL)
        #expect(scanner.referencesStatusBar(executableURL: fat32URL))

        let fat64URL = dir.appendingPathComponent("fat64")
        try makeFatMachO(slices: [
            (otherCPU, makeThinMachO64(cputype: otherCPU, sectionName: "__cstring", content: "noMatch")),
            (hostCPU, makeThinMachO64(cputype: hostCPU, sectionName: "__cstring", content: "MenuBarExtra")),
        ], is64BitFat: true).write(to: fat64URL)
        #expect(scanner.referencesStatusBar(executableURL: fat64URL))

        let plainURL = dir.appendingPathComponent("plain")
        try makeThinMachO64(sectionName: "__cstring", content: "helloWorld").write(to: plainURL)
        #expect(!scanner.referencesStatusBar(executableURL: plainURL))

        let scriptURL = dir.appendingPathComponent("script")
        try Data("#!/bin/sh\necho NSStatusBar\n".utf8).write(to: scriptURL)
        #expect(!scanner.referencesStatusBar(executableURL: scriptURL))

        let truncatedURL = dir.appendingPathComponent("truncated")
        try Data([0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01, 0x00]).write(to: truncatedURL)
        #expect(!scanner.referencesStatusBar(executableURL: truncatedURL))
        #expect(!scanner.referencesStatusBar(executableURL: dir.appendingPathComponent("missing")))

        // Overwrite plain binary with a larger status-bar binary to verify cache invalidation.
        try makeThinMachO64(sectionName: "__objc_methname", content: "statusItemWithLength:").write(to: plainURL)
        #expect(scanner.referencesStatusBar(executableURL: plainURL))
    }

    @Test func unseenOmittedFiltersStrictCandidatesIncludingRegularWindowLSUIElement() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let appsDir = dir.appendingPathComponent("Applications", isDirectory: true)
        let utilsDir = appsDir.appendingPathComponent("Utilities", isDirectory: true)
        let outsideDir = dir.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: utilsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let validApp = try makeAppBundle(at: appsDir.appendingPathComponent("modaNitor.app"), executableName: "modaNitor")
        let nonUIApp = try makeAppBundle(at: appsDir.appendingPathComponent("Regular.app"), executableName: "Regular", lsUIElement: false)
        let bgApp = try makeAppBundle(at: appsDir.appendingPathComponent("Daemon.app"), executableName: "Daemon", lsUIElement: true, lsBackgroundOnly: true)
        let utilApp = try makeAppBundle(at: utilsDir.appendingPathComponent("Util.app"), executableName: "Util")
        let outsideApp = try makeAppBundle(at: outsideDir.appendingPathComponent("Outside.app"), executableName: "Outside")
        let noRefApp = try makeAppBundle(at: appsDir.appendingPathComponent("NoRef.app"), executableName: "NoRef",
                                         executableData: makeThinMachO64(sectionName: "__cstring", content: "nothing"))
        let parentApp = try makeAppBundle(at: appsDir.appendingPathComponent("Docker.app"), executableName: "Docker")
        let nestedHelper = try makeAppBundle(at: parentApp.appendingPathComponent("Contents/MacOS/Docker Desktop.app"), executableName: "DockerDesktop")
        let inVisible = try makeAppBundle(at: appsDir.appendingPathComponent("Visible.app"), executableName: "Visible")
        let inDrawer = try makeAppBundle(at: appsDir.appendingPathComponent("Drawer.app"), executableName: "Drawer")
        let inHidden = try makeAppBundle(at: appsDir.appendingPathComponent("Hidden.app"), executableName: "Hidden")
        let liveApp = try makeAppBundle(at: appsDir.appendingPathComponent("Live.app"), executableName: "Live")
        let selfApp = try makeAppBundle(at: appsDir.appendingPathComponent("modaBar.app"), executableName: "modaBar")
        let appleApp = try makeAppBundle(at: appsDir.appendingPathComponent("AppleTool.app"), executableName: "AppleTool")

        var layout = IconLayout()
        layout.newItems = .drawer
        layout.order = [.visible: ["com.example.visible/"], .drawer: ["com.example.drawer/", "com.electron.dockerdesktop/"], .hidden: ["com.example.hidden/"]]
        let liveEntries = [overflowControl, entry(pid: 200, key: "com.example.live/item", section: .visible)]
        let apps: [RunningAppInfo] = [
            RunningAppInfo(pid: 301, bundleIdentifier: "com.modainnovation.modanitor", bundleURL: validApp, activationPolicy: .regular, localizedName: "modaNitor"),
            RunningAppInfo(pid: 302, bundleIdentifier: "com.example.regular", bundleURL: nonUIApp, activationPolicy: .regular),
            RunningAppInfo(pid: 303, bundleIdentifier: "com.example.daemon", bundleURL: bgApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 304, bundleIdentifier: "com.example.util", bundleURL: utilApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 305, bundleIdentifier: "com.example.outside", bundleURL: outsideApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 306, bundleIdentifier: "com.example.noref", bundleURL: noRefApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 307, bundleIdentifier: "com.docker.docker", bundleURL: parentApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 308, bundleIdentifier: "com.electron.dockerdesktop", bundleURL: nestedHelper, activationPolicy: .accessory),
            RunningAppInfo(pid: 309, bundleIdentifier: "com.example.visible", bundleURL: inVisible, activationPolicy: .accessory),
            RunningAppInfo(pid: 310, bundleIdentifier: "com.example.drawer", bundleURL: inDrawer, activationPolicy: .accessory),
            RunningAppInfo(pid: 311, bundleIdentifier: "com.example.hidden", bundleURL: inHidden, activationPolicy: .accessory),
            RunningAppInfo(pid: 312, bundleIdentifier: "com.example.live", bundleURL: liveApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 313, bundleIdentifier: "com.modainnovation.modabar", bundleURL: selfApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 314, bundleIdentifier: "com.apple.spotlight", bundleURL: appleApp, activationPolicy: .accessory),
            RunningAppInfo(pid: 315, bundleIdentifier: "com.example.terminated", bundleURL: validApp, activationPolicy: .accessory, isTerminated: true),
        ]

        let found = OverflowAppDiscovery.unseenOmitted(entries: liveEntries, layout: layout, runningApps: apps,
                                                       applicationRoots: [appsDir.path + "/"], excludedRoots: [utilsDir.path + "/"])
        #expect(found.map(\.key) == ["com.modainnovation.modanitor/"])
        #expect(found.first?.omitted == true && found.first?.ephemeral == true && found.first?.inDrawer == true)
        #expect(found.first?.id == MenuEntry.stableID("com.modainnovation.modanitor/"))

        var hiddenLayout = layout
        hiddenLayout.newItems = .hidden
        #expect(OverflowAppDiscovery.unseenOmitted(entries: liveEntries, layout: hiddenLayout, runningApps: apps,
                                                   applicationRoots: [appsDir.path + "/"], excludedRoots: [utilsDir.path + "/"]).isEmpty)
        #expect(OverflowAppDiscovery.unseenOmitted(entries: [entry(pid: 200, key: "com.example.live/item", section: .visible)],
                                                   layout: layout, runningApps: apps,
                                                   applicationRoots: [appsDir.path + "/"], excludedRoots: [utilsDir.path + "/"]).isEmpty)
    }

    @Test func shouldProbeLaunchedAppMatchesLSUIElementWithRegularPolicy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lsuiApp = try makeAppBundle(at: dir.appendingPathComponent("LSUI.app"), lsUIElement: true)
        let regularApp = try makeAppBundle(at: dir.appendingPathComponent("Regular.app"), lsUIElement: false)
        let bgApp = try makeAppBundle(at: dir.appendingPathComponent("BG.app"), lsUIElement: true, lsBackgroundOnly: true)

        #expect(OverflowAppDiscovery.shouldProbeLaunchedApp(RunningAppInfo(pid: 1, bundleIdentifier: "com.example.lsui", bundleURL: lsuiApp, activationPolicy: .regular), knownBundles: []))
        #expect(OverflowAppDiscovery.shouldProbeLaunchedApp(RunningAppInfo(pid: 2, bundleIdentifier: "com.example.known", bundleURL: regularApp, activationPolicy: .regular), knownBundles: ["com.example.known"]))
        #expect(!OverflowAppDiscovery.shouldProbeLaunchedApp(RunningAppInfo(pid: 3, bundleIdentifier: "com.example.regular", bundleURL: regularApp, activationPolicy: .regular), knownBundles: []))
        #expect(!OverflowAppDiscovery.shouldProbeLaunchedApp(RunningAppInfo(pid: 4, bundleIdentifier: "com.example.bg", bundleURL: bgApp, activationPolicy: .accessory), knownBundles: []))
        #expect(!OverflowAppDiscovery.shouldProbeLaunchedApp(RunningAppInfo(pid: 5, bundleIdentifier: "com.apple.agent", bundleURL: lsuiApp, activationPolicy: .accessory), knownBundles: []))
        #expect(!OverflowAppDiscovery.shouldProbeLaunchedApp(RunningAppInfo(pid: 6, bundleIdentifier: "com.example.app.helper", bundleURL: lsuiApp, activationPolicy: .accessory), knownBundles: []))
    }

    @Test func completedMergesUnseenOmittedOnlyInOverflowAndDeduplicatesLiveEntries() {
        var layout = IconLayout()
        layout.newItems = .drawer
        layout.order = [.drawer: ["com.example.saved/"]]
        let unseen = entry(pid: 500, key: "com.modainnovation.modanitor/", omitted: true)
        let overflow = [overflowControl, entry(pid: 200, key: "com.example.saved/")]

        #expect(layout.completed(overflow, running: [:], unseenOmitted: [unseen]).map(\.key) == ["com.example.saved/", "com.modainnovation.modanitor/"])
        let materialized = overflow + [entry(pid: 500, key: "com.modainnovation.modanitor/status", section: .visible)]
        #expect(layout.completed(materialized, running: [:], unseenOmitted: [unseen]).map(\.key) == ["com.example.saved/", "com.modainnovation.modanitor/status"])
        #expect(layout.completed([entry(pid: 200, key: "com.example.saved/")], running: [:], unseenOmitted: [unseen]).map(\.key) == ["com.example.saved/"])
        var hiddenLayout = layout; hiddenLayout.newItems = .hidden
        #expect(hiddenLayout.completed(overflow, running: [:], unseenOmitted: [unseen]).map(\.key) == ["com.example.saved/"])
    }

    @Test @MainActor func displayItemsSurfacesInjectedUnseenOnlyInOverflowAndNotHidden() async throws {
        let suite = "modabar.overflow.display." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let unseen = entry(pid: 901, key: "com.modainnovation.modanitor/", omitted: true, ephemeral: true)
        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            unseenOmittedProvider: { _, _, apps in apps.contains(where: { $0.pid == 901 }) ? [unseen] : [] }
        )
        let running = [RunningAppInfo(pid: 901, bundleIdentifier: "com.modainnovation.modanitor", bundleURL: nil, activationPolicy: .regular)]
        organizer.repository.update(entries: [overflowControl, entry(pid: 10, key: "com.example.a/")])
        await organizer.refreshUnseenOmitted(runningApps: running)?.value
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/", "com.modainnovation.modanitor/"])

        // Process exit immediately prunes ephemeral item without waiting for a rescan.
        #expect(organizer.handleRunningApplicationsChanged(livePIDs: [10], hasAdded: false))
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/"])

        // Launching triggers async refresh via handleRunningApplicationsChanged.
        await organizer.refreshUnseenOmitted(runningApps: running)?.value
        #expect(organizer.cachedUnseenOmitted.map(\.key) == ["com.modainnovation.modanitor/"])

        organizer.newItems = .hidden
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/"])

        organizer.newItems = .drawer
        organizer.repository.update(entries: [entry(pid: 10, key: "com.example.a/")])
        await organizer.refreshUnseenOmitted(runningApps: running)?.value
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/"])
    }

    @Test @MainActor func persistDiscoveredInOverflowSavesNewRealItemsWithoutDragging() throws {
        let suite = "modabar.overflow.persist." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Unconfigured organizer must not persist fake layouts.
        let unconfigured = MenuOrganizer(preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
                                         defaults: defaults, batchSyncDelay: .seconds(10), unseenOmittedProvider: { _, _, _ in [] })
        let scanned = [overflowControl, entry(pid: 10, key: "com.example.a/", section: .visible),
                       entry(pid: 20, key: "com.example.b/"), entry(pid: 30, key: "com.example.new/", section: .visible)]
        #expect(!unconfigured.persistDiscoveredInOverflow(scanned, applyDefault: true))
        #expect(defaults.data(forKey: "iconLayout.v1") == nil)
        #expect(defaults.data(forKey: "originalLayout.v1") == nil)

        var initial = IconLayout(); initial.newItems = .drawer
        initial.order = [.visible: ["com.example.a/"], .drawer: ["com.example.b/"]]
        defaults.set(try JSONEncoder().encode(initial), forKey: "iconLayout.v1")
        let organizer = MenuOrganizer(preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
                                      defaults: defaults, batchSyncDelay: .seconds(10), unseenOmittedProvider: { _, _, _ in [] })

        // Non-overflow scans must not trigger overflow persistence.
        let nonOverflow = [entry(pid: 10, key: "com.example.a/", section: .visible), entry(pid: 30, key: "com.example.new/", section: .visible)]
        #expect(!organizer.persistDiscoveredInOverflow(nonOverflow, applyDefault: true))

        #expect(organizer.persistDiscoveredInOverflow(scanned, applyDefault: true))
        #expect(organizer.layout.section(of: "com.example.new/") == .drawer)
        #expect(organizer.layout.arranged.contains("com.example.new/"))
        #expect(organizer.layout.section(of: "com.example.a/") == .visible)
        #expect(organizer.syncState == .idle && !organizer.batchQueue.isDirty)
        let saved = try JSONDecoder().decode(IconLayout.self, from: try #require(defaults.data(forKey: "iconLayout.v1")))
        #expect(saved.keys(in: .drawer).contains("com.example.new/"))
        #expect(saved.arranged.contains("com.example.new/"))
        #expect(!organizer.persistDiscoveredInOverflow(scanned, applyDefault: true))
    }

    @Test func resolveOmittedTargetFallsBackToUniquePIDWhenAXIdentifierExists() {
        let ephemeralOmitted = entry(pid: 700, key: "com.modainnovation.modanitor/", omitted: true, ephemeral: true)
        let savedOmitted = entry(pid: 700, key: "com.modainnovation.modanitor/", omitted: true, ephemeral: false)
        let customIDLive = entry(pid: 700, key: "com.modainnovation.modanitor/Item-0", section: .visible)
        let wrongBundleSamePID = entry(pid: 700, key: "com.example.reused/Item-0", section: .visible)
        let expandedOverflow = entry(pid: 99, key: "", isOverflow: true, overflowExpanded: true, canMove: false)

        // Saved (non-ephemeral) omitted entry never falls back to PID.
        #expect(savedOmitted.resolveOmittedTarget(in: [customIDLive]) == nil)
        // Collapsed overflow refuses non-exact PID fallback so overflow expands first.
        #expect(ephemeralOmitted.resolveOmittedTarget(in: [overflowControl, customIDLive]) == nil)
        // Expanded or absent overflow allows unique PID match with matching bundle prefix.
        #expect(ephemeralOmitted.resolveOmittedTarget(in: [expandedOverflow, customIDLive])?.key == "com.modainnovation.modanitor/Item-0")
        #expect(ephemeralOmitted.resolveOmittedTarget(in: [customIDLive])?.key == "com.modainnovation.modanitor/Item-0")
        #expect(ephemeralOmitted.resolveOmittedTarget(in: [wrongBundleSamePID]) == nil)

        let secondSamePID = entry(pid: 700, key: "com.modainnovation.modanitor/Item-1", section: .visible)
        #expect(ephemeralOmitted.resolveOmittedTarget(in: [customIDLive, secondSamePID]) == nil)
        let exact = entry(pid: 700, key: "com.modainnovation.modanitor/")
        #expect(savedOmitted.resolveOmittedTarget(in: [exact, customIDLive])?.key == "com.modainnovation.modanitor/")
    }

    @Test func symlinksAndNegativeMetaCacheWorkSafely() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let appsDir = dir.appendingPathComponent("Applications", isDirectory: true)
        let utilsDir = appsDir.appendingPathComponent("Utilities", isDirectory: true)
        let storageDir = dir.appendingPathComponent("Store", isDirectory: true)
        try FileManager.default.createDirectory(at: utilsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storageDir, withIntermediateDirectories: true)

        let realExec = storageDir.appendingPathComponent("RealExec")
        try makeThinMachO64(sectionName: "__objc_methname", content: "statusItemWithLength:").write(to: realExec)
        let realPlist = storageDir.appendingPathComponent("RealInfo.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleExecutable": "SymApp", "LSUIElement": true],
            format: .xml, options: 0
        ).write(to: realPlist)

        let realApp = storageDir.appendingPathComponent("SymApp.app", isDirectory: true)
        try FileManager.default.createDirectory(at: realApp.appendingPathComponent("Contents/MacOS", isDirectory: true), withIntermediateDirectories: true)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: realApp.appendingPathComponent("Contents/Info.plist"), withDestinationURL: realPlist)
        try fm.createSymbolicLink(at: realApp.appendingPathComponent("Contents/MacOS/SymApp"), withDestinationURL: realExec)
        let linkedApp = appsDir.appendingPathComponent("SymApp.app")
        try fm.createSymbolicLink(at: linkedApp, withDestinationURL: realApp)

        let realUtil = storageDir.appendingPathComponent("RealUtil.app", isDirectory: true)
        _ = try makeAppBundle(at: realUtil, executableName: "RealUtil")
        let linkedUtil = utilsDir.appendingPathComponent("RealUtil.app")
        try fm.createSymbolicLink(at: linkedUtil, withDestinationURL: realUtil)

        // Corrupt plist hits negative cache cleanly.
        let badApp = storageDir.appendingPathComponent("Bad.app", isDirectory: true)
        try fm.createDirectory(at: badApp.appendingPathComponent("Contents", isDirectory: true), withIntermediateDirectories: true)
        try Data("not-a-plist".utf8).write(to: badApp.appendingPathComponent("Contents/Info.plist"))
        #expect(OverflowAppDiscovery.readBundleMeta(bundleURL: badApp) == nil)
        #expect(OverflowAppDiscovery.readBundleMeta(bundleURL: badApp) == nil)

        var layout = IconLayout(); layout.newItems = .drawer
        let found = OverflowAppDiscovery.unseenOmitted(
            entries: [overflowControl],
            layout: layout,
            runningApps: [
                RunningAppInfo(pid: 801, bundleIdentifier: "com.example.sym", bundleURL: linkedApp, activationPolicy: .regular),
                RunningAppInfo(pid: 802, bundleIdentifier: "com.example.util", bundleURL: linkedUtil, activationPolicy: .accessory),
            ],
            applicationRoots: [appsDir.path + "/"],
            excludedRoots: [utilsDir.path + "/"]
        )
        #expect(found.map(\.key) == ["com.example.sym/"])

        // Symlinked enclosing app deduplication via known nested helper.
        let realParent = try makeAppBundle(at: storageDir.appendingPathComponent("Parent.app"), executableName: "Parent")
        let realChild = try makeAppBundle(at: realParent.appendingPathComponent("Contents/MacOS/Child.app"), executableName: "Child")
        let linkedParent = appsDir.appendingPathComponent("Parent.app")
        try fm.createSymbolicLink(at: linkedParent, withDestinationURL: realParent)
        var layoutWithChild = IconLayout(); layoutWithChild.newItems = .drawer
        layoutWithChild.order = [.drawer: ["com.example.child/"]]
        let deduped = OverflowAppDiscovery.unseenOmitted(
            entries: [overflowControl],
            layout: layoutWithChild,
            runningApps: [
                RunningAppInfo(pid: 803, bundleIdentifier: "com.example.parent", bundleURL: linkedParent, activationPolicy: .accessory),
                RunningAppInfo(pid: 804, bundleIdentifier: "com.example.child", bundleURL: realChild, activationPolicy: .accessory),
            ],
            applicationRoots: [appsDir.path + "/"],
            excludedRoots: [utilsDir.path + "/"]
        )
        #expect(deduped.isEmpty)
    }

    @Test func validHiddenAndApplyOverflowStateMatchAgentRules() {
        #expect(MenuSection.validHidden(100, leftOf: 200) == 100)
        #expect(MenuSection.validHidden(200, leftOf: 200) == nil)
        #expect(MenuSection.validHidden(300, leftOf: 200) == nil)
        #expect(MenuSection.validHidden(100, leftOf: nil) == nil)
        #expect(MenuSection.location(x: 150, divider: 200, hidden: MenuSection.validHidden(300, leftOf: 200)) == .drawer)

        let collapsed = entry(pid: 99, key: "", isOverflow: true, overflowExpanded: false, canMove: false,
                              frame: CGRect(x: 100, y: 0, width: 18, height: 24))
        var recovered = [
            entry(pid: 1, key: "com.example.left/", section: .visible, frame: CGRect(x: 40, y: 0, width: 20, height: 24)),
            entry(pid: 2, key: "com.example.right/", section: .visible, frame: CGRect(x: 200, y: 0, width: 20, height: 24)),
        ]
        MenuReader.applyOverflowState(&recovered, overflow: collapsed, dividerX: 300)
        #expect(recovered[0].obscured && recovered[0].inDrawer)
        #expect(!recovered[1].obscured && !recovered[1].inDrawer)

        var noDivider = [entry(pid: 2, key: "com.example.right/", section: .visible, frame: CGRect(x: 200, y: 0, width: 20, height: 24))]
        MenuReader.applyOverflowState(&noDivider, overflow: collapsed, dividerX: nil)
        #expect(!noDivider[0].obscured && noDivider[0].inDrawer)
    }

    @Test func widestSupplementaryAndMergeHelpersPreserveUniqueEntries() {
        let builtin = Display(id: "builtin", name: "Built-in", builtIn: true,
                              frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
                              topInset: 32, rightArea: CGRect(x: 848.5, y: 950, width: 663.5, height: 32), leftArea: CGRect(x: 0, y: 950, width: 663.5, height: 32))
        let ext = Display(id: "ext", name: "External", builtIn: false,
                          frame: CGRect(x: 1512, y: 0, width: 1128, height: 752), visibleFrame: CGRect(x: 1512, y: 0, width: 1128, height: 722),
                          topInset: 0, rightArea: nil, leftArea: nil)
        #expect(Display.widestSupplementary(excluding: builtin, in: [builtin, ext])?.id == "ext")
        #expect(Display.widestSupplementary(excluding: ext, in: [builtin, ext]) == nil)
        let primary = [overflowControl, entry(pid: 1, key: "com.example.a/")]
        let supplementary = [overflowControl, entry(pid: 1, key: "com.example.a/"), entry(pid: 2, key: "com.example.b/")]
        let merged = MenuReader.mergeSupplementaryEntries(primary: primary, supplementary: supplementary)
        #expect(merged.map(\.key) == ["", "com.example.a/", "com.example.b/"])
        #expect(merged.last?.obscured == true)
        let expanded = [entry(pid: 1, key: "com.example.a/"), entry(pid: 3, key: "com.example.c/")]
        #expect(MenuReader.mergeExpandedEntries(expanded: expanded, fallback: primary).map(\.key) == ["com.example.a/", "com.example.c/"])
    }

    @Test @MainActor func inFlightUnseenRefreshDoesNotResurrectExitedProcess() async throws {
        let suite = "modabar.overflow.race." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let enteredFirstScan = DispatchSemaphore(value: 0)
        let releaseFirstScan = DispatchSemaphore(value: 0)
        let staleScanCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let exitedUnseen = entry(pid: 902, key: "com.example.exiting/", omitted: true, ephemeral: true)
        let exitedApp = RunningAppInfo(pid: 902, bundleIdentifier: "com.example.exiting", bundleURL: nil, activationPolicy: .regular)

        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            unseenOmittedProvider: { _, _, apps in
                guard apps.contains(where: { $0.pid == 902 }) else { return [] }
                staleScanCount.withLock { $0 += 1 }
                enteredFirstScan.signal()
                _ = releaseFirstScan.wait(timeout: .now() + 2)
                return [exitedUnseen]
            }
        )
        organizer.repository.update(entries: [overflowControl, entry(pid: 10, key: "com.example.a/")])
        let staleTask = organizer.refreshUnseenOmitted(runningApps: [exitedApp])

        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: enteredFirstScan.wait(timeout: .now() + 2) == .success)
            }
        }
        #expect(entered)

        // While the stale scan is still in flight, pid 902 exits.
        _ = organizer.handleRunningApplicationsChanged(livePIDs: [10], hasAdded: false, runningApps: [])
        let freshTask = organizer.activeUnseenDiscoveryTask
        #expect(freshTask != nil)

        releaseFirstScan.signal()
        await staleTask?.value
        await freshTask?.value

        #expect(staleScanCount.withLock { $0 } == 1)
        #expect(organizer.cachedUnseenOmitted.isEmpty)
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/"])
    }
}
