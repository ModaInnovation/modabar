import AppKit
import Foundation
import MachO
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
                       obscured: Bool = false, omitted: Bool = false, canMove: Bool = true) -> MenuEntry {
        MenuEntry(pid: pid, name: key, systemSymbol: nil, frame: CGRect(x: 100, y: 0, width: 24, height: 24),
                  element: AXUIElementCreateApplication(pid), isOverflow: isOverflow, inDrawer: section != .visible,
                  key: key, alwaysHidden: section == .hidden, canMove: canMove, obscured: obscured, omitted: omitted)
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

        let fat32URL = dir.appendingPathComponent("fat32")
        try makeFatMachO(slices: [
            (CPU_TYPE_X86_64, makeThinMachO64(cputype: CPU_TYPE_X86_64, sectionName: "__cstring", content: "noMatch")),
            (CPU_TYPE_ARM64, makeThinMachO64(cputype: CPU_TYPE_ARM64, sectionName: "__objc_classname", content: "NSStatusBar")),
        ], is64BitFat: false).write(to: fat32URL)
        #expect(scanner.referencesStatusBar(executableURL: fat32URL))

        let fat64URL = dir.appendingPathComponent("fat64")
        try makeFatMachO(slices: [
            (CPU_TYPE_X86_64, makeThinMachO64(cputype: CPU_TYPE_X86_64, sectionName: "__cstring", content: "noMatch")),
            (CPU_TYPE_ARM64, makeThinMachO64(cputype: CPU_TYPE_ARM64, sectionName: "__cstring", content: "MenuBarExtra")),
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
        #expect(found.first?.omitted == true && found.first?.inDrawer == true)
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

    @Test @MainActor func displayItemsSurfacesInjectedUnseenOnlyInOverflowAndNotHidden() throws {
        let suite = "modabar.overflow.display." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let unseen = entry(pid: 901, key: "com.modainnovation.modanitor/", omitted: true)
        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            unseenOmittedProvider: { _, _, _ in [unseen] }
        )
        organizer.repository.update(entries: [overflowControl, entry(pid: 10, key: "com.example.a/")])
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/", "com.modainnovation.modanitor/"])

        organizer.newItems = .hidden
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/"])

        organizer.newItems = .drawer
        organizer.repository.update(entries: [entry(pid: 10, key: "com.example.a/")])
        #expect(organizer.displayItems.map(\.key) == ["com.example.a/"])
    }

    @Test @MainActor func persistDiscoveredInOverflowSavesNewRealItemsWithoutDragging() throws {
        let suite = "modabar.overflow.persist." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var initial = IconLayout(); initial.newItems = .drawer
        initial.order = [.visible: ["com.example.a/"], .drawer: ["com.example.b/"]]
        defaults.set(try JSONEncoder().encode(initial), forKey: "iconLayout.v1")
        let organizer = MenuOrganizer(preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
                                      defaults: defaults, batchSyncDelay: .seconds(10), unseenOmittedProvider: { _, _, _ in [] })
        let scanned = [overflowControl, entry(pid: 10, key: "com.example.a/", section: .visible),
                       entry(pid: 20, key: "com.example.b/"), entry(pid: 30, key: "com.example.new/", section: .visible)]
        #expect(organizer.persistDiscoveredInOverflow(scanned, applyDefault: true))
        #expect(organizer.layout.section(of: "com.example.new/") == .drawer)
        #expect(organizer.layout.section(of: "com.example.a/") == .visible)
        #expect(organizer.syncState == .idle && !organizer.batchQueue.isDirty)
        let saved = try JSONDecoder().decode(IconLayout.self, from: try #require(defaults.data(forKey: "iconLayout.v1")))
        #expect(saved.keys(in: .drawer).contains("com.example.new/"))
        #expect(!organizer.persistDiscoveredInOverflow(scanned, applyDefault: true))
    }

    @Test func resolveOmittedTargetFallsBackToUniquePIDWhenAXIdentifierExists() {
        let omitted = entry(pid: 700, key: "com.modainnovation.modanitor/", omitted: true)
        let customIDLive = entry(pid: 700, key: "com.modainnovation.modanitor/Item-0", section: .visible)
        #expect(omitted.resolveOmittedTarget(in: [overflowControl, customIDLive])?.key == "com.modainnovation.modanitor/Item-0")
        let secondSamePID = entry(pid: 700, key: "com.modainnovation.modanitor/Item-1", section: .visible)
        #expect(omitted.resolveOmittedTarget(in: [customIDLive, secondSamePID]) == nil)
        let exact = entry(pid: 700, key: "com.modainnovation.modanitor/")
        #expect(omitted.resolveOmittedTarget(in: [exact, customIDLive])?.key == "com.modainnovation.modanitor/")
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
}
