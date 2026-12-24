import AppKit
import Foundation
import MachO
import os

struct RunningAppInfo: Equatable, Sendable {
    let pid: pid_t
    let bundleIdentifier: String
    let bundleURL: URL?
    let activationPolicy: NSApplication.ActivationPolicy
    let isTerminated: Bool
    let localizedName: String?

    init(pid: pid_t, bundleIdentifier: String, bundleURL: URL?,
         activationPolicy: NSApplication.ActivationPolicy, isTerminated: Bool = false, localizedName: String? = nil) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.bundleURL = bundleURL
        self.activationPolicy = activationPolicy
        self.isTerminated = isTerminated
        self.localizedName = localizedName
    }

    init?(_ app: NSRunningApplication) {
        guard let bundleIdentifier = app.bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        self.init(pid: app.processIdentifier, bundleIdentifier: bundleIdentifier, bundleURL: app.bundleURL,
                  activationPolicy: app.activationPolicy, isTerminated: app.isTerminated, localizedName: app.localizedName)
    }
}

/// Bounded in-process Mach-O scanner that checks whether an app binary references
/// AppKit/SwiftUI status bar APIs, cached by path, mtime, and file size.
final class MachOStatusBarScanner: @unchecked Sendable {
    static let shared = MachOStatusBarScanner()

    private struct CacheKey: Hashable { let path: String; let mtime: TimeInterval; let size: UInt64 }
    private struct ScanRange { let priority: Int; let offset: UInt64; let size: UInt64 }

    private static let maxCacheEntries = 256
    private static let maxFatSlices = 32
    private static let maxLoadCommands = 4096
    private static let maxSectionsPerSegment = 1024
    private static let maxLoadCommandBytes: UInt64 = 4 * 1024 * 1024
    private static let maxSectionBytes: UInt64 = 8 * 1024 * 1024
    private static let maxTotalScanBytes: UInt64 = 16 * 1024 * 1024
    private static let needles = ["statusItemWithLength:", "NSStatusBar", "MenuBarExtra"].map { Data($0.utf8) }

    private let cacheLock = OSAllocatedUnfairLock<[CacheKey: Bool]>(initialState: [:])

    func referencesStatusBar(executableURL: URL) -> Bool {
        let resolved = executableURL.resolvingSymlinksInPath().standardizedFileURL
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
              values.isRegularFile == true, let rawSize = values.fileSize, rawSize >= 28 else { return false }
        let fileSize = UInt64(rawSize)
        let key = CacheKey(path: resolved.path, mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0, size: fileSize)
        if let cached = cacheLock.withLock({ $0[key] }) { return cached }
        let found = scanMachO(url: resolved, fileSize: fileSize)
        cacheLock.withLock { cache in
            if cache.count >= Self.maxCacheEntries { cache.removeAll(keepingCapacity: true) }
            cache[key] = found
        }
        return found
    }

    private func scanMachO(url: URL, fileSize: UInt64) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        func readBytes(offset: UInt64, count: Int) -> Data? {
            guard count >= 0, offset <= fileSize, UInt64(count) <= fileSize - offset else { return nil }
            do {
                try handle.seek(toOffset: offset)
                guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
                return data
            } catch { return nil }
        }
        func u32(_ data: Data, _ offset: Int, swap: Bool) -> UInt32 {
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return swap ? value.byteSwapped : value
        }
        func u64(_ data: Data, _ offset: Int, swap: Bool) -> UInt64 {
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }
            return swap ? value.byteSwapped : value
        }
        func sectionPriority(_ data: Data, _ offset: Int) -> Int? {
            let endLimit = min(offset + 16, data.count)
            guard offset <= endLimit else { return nil }
            let slice = data[offset..<endLimit]
            let name = String(decoding: slice[slice.startIndex..<(slice.firstIndex(of: 0) ?? slice.endIndex)], as: UTF8.self)
            switch name {
            case "__objc_methname", "__objc_classname": return 0
            case "__cstring": return 1
            default: return nil
            }
        }

        guard let head = readBytes(offset: 0, count: 8) else { return false }
        let rawMagic = head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        var sliceOffset: UInt64 = 0
        var sliceSize = fileSize

        #if arch(arm64)
        let preferredCPU = UInt32(bitPattern: CPU_TYPE_ARM64)
        #else
        let preferredCPU = UInt32(bitPattern: CPU_TYPE_X86_64)
        #endif

        if rawMagic == FAT_MAGIC || rawMagic == FAT_CIGAM || rawMagic == FAT_MAGIC_64 || rawMagic == FAT_CIGAM_64 {
            let is64 = rawMagic == FAT_MAGIC_64 || rawMagic == FAT_CIGAM_64
            let swap = rawMagic == FAT_CIGAM || rawMagic == FAT_CIGAM_64
            let nfat = min(Int(u32(head, 4, swap: swap)), Self.maxFatSlices)
            let archSize = is64 ? 32 : 20
            guard nfat > 0, let table = readBytes(offset: 8, count: nfat * archSize) else { return false }
            var selected: (offset: UInt64, size: UInt64)?
            for index in 0..<nfat {
                let base = index * archSize
                let cpu = u32(table, base, swap: swap)
                let off = is64 ? u64(table, base + 8, swap: swap) : UInt64(u32(table, base + 8, swap: swap))
                let size = is64 ? u64(table, base + 16, swap: swap) : UInt64(u32(table, base + 12, swap: swap))
                guard off <= fileSize, size <= fileSize - off, size >= 28 else { continue }
                if selected == nil || cpu == preferredCPU {
                    selected = (off, size)
                    if cpu == preferredCPU { break }
                }
            }
            guard let selected else { return false }
            sliceOffset = selected.offset
            sliceSize = selected.size
        }

        guard sliceSize >= 28, let mhead = readBytes(offset: sliceOffset, count: Int(min(sliceSize, 32))) else { return false }
        let magic = mhead.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let (is64, swap): (Bool, Bool)
        switch magic {
        case MH_MAGIC_64: (is64, swap) = (true, false)
        case MH_CIGAM_64: (is64, swap) = (true, true)
        case MH_MAGIC: (is64, swap) = (false, false)
        case MH_CIGAM: (is64, swap) = (false, true)
        default: return false
        }

        let headerSize: UInt64 = is64 ? 32 : 28
        guard sliceSize >= headerSize, mhead.count >= Int(headerSize) else { return false }
        let ncmds = min(Int(u32(mhead, 16, swap: swap)), Self.maxLoadCommands)
        let sizeofcmds = UInt64(u32(mhead, 20, swap: swap))
        guard sizeofcmds <= sliceSize - headerSize, sizeofcmds <= Self.maxLoadCommandBytes,
              let cmds = readBytes(offset: sliceOffset + headerSize, count: Int(sizeofcmds)) else { return false }

        var ranges: [ScanRange] = []
        var cursor = 0
        for _ in 0..<ncmds {
            guard cursor <= cmds.count - 8 else { break }
            let cmd = u32(cmds, cursor, swap: swap)
            let rawCmdSize = u32(cmds, cursor + 4, swap: swap)
            guard rawCmdSize >= 8, UInt64(rawCmdSize) <= UInt64(cmds.count - cursor) else { break }
            let cmdEnd = cursor + Int(rawCmdSize)
            let isSeg64 = cmd == UInt32(LC_SEGMENT_64) && Int(rawCmdSize) >= 72
            let isSeg32 = cmd == UInt32(LC_SEGMENT) && Int(rawCmdSize) >= 56
            if isSeg64 || isSeg32 {
                let nsects = min(Int(u32(cmds, cursor + (isSeg64 ? 64 : 48), swap: swap)), Self.maxSectionsPerSegment)
                let stride = isSeg64 ? 80 : 68
                var sectionCursor = cursor + (isSeg64 ? 72 : 56)
                for _ in 0..<nsects {
                    guard sectionCursor <= cmdEnd - stride else { break }
                    if let priority = sectionPriority(cmds, sectionCursor) {
                        let size = isSeg64 ? u64(cmds, sectionCursor + 40, swap: swap) : UInt64(u32(cmds, sectionCursor + 36, swap: swap))
                        let off = UInt64(u32(cmds, sectionCursor + (isSeg64 ? 48 : 40), swap: swap))
                        if size > 0, off <= sliceSize, size <= sliceSize - off {
                            ranges.append(ScanRange(priority: priority, offset: sliceOffset + off, size: size))
                        }
                    }
                    sectionCursor += stride
                }
            } else if cmd == UInt32(LC_SYMTAB), Int(rawCmdSize) >= 24 {
                let stroff = UInt64(u32(cmds, cursor + 16, swap: swap))
                let strsize = UInt64(u32(cmds, cursor + 20, swap: swap))
                if strsize > 0, stroff <= sliceSize, strsize <= sliceSize - stroff {
                    ranges.append(ScanRange(priority: 2, offset: sliceOffset + stroff, size: strsize))
                }
            }
            cursor = cmdEnd
        }

        ranges.sort { $0.priority < $1.priority }
        var remainingBudget = Self.maxTotalScanBytes
        for range in ranges {
            let toRead = min(range.size, min(Self.maxSectionBytes, remainingBudget))
            guard toRead > 0 else { break }
            remainingBudget -= toRead
            guard let chunk = readBytes(offset: range.offset, count: Int(toRead)) else { continue }
            if Self.needles.contains(where: { chunk.range(of: $0) != nil }) { return true }
        }
        return false
    }
}

enum OverflowAppDiscovery {
    struct BundleMeta: Equatable, Sendable {
        let isLSUIElement: Bool
        let isLSBackgroundOnly: Bool
        let executableName: String?
    }

    private enum CachedMeta: Sendable {
        case missing
        case loaded(BundleMeta)
    }

    private struct MetaCacheKey: Hashable { let path: String; let mtime: TimeInterval; let size: UInt64 }
    private static let maxMetaCacheEntries = 256
    private static let metaCache = OSAllocatedUnfairLock<[MetaCacheKey: CachedMeta]>(initialState: [:])
    private static let selfBundleID = "com.modainnovation.modabar"

    static var defaultApplicationRoots: [String] { ["/Applications/", NSHomeDirectory() + "/Applications/"] }
    static let defaultExcludedRoots: [String] = ["/Applications/Utilities/"]

    static func readBundleMeta(bundleURL: URL) -> BundleMeta? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist").resolvingSymlinksInPath().standardizedFileURL
        guard let values = try? plistURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
              values.isRegularFile == true, let rawSize = values.fileSize, rawSize >= 0 else { return nil }
        let key = MetaCacheKey(path: plistURL.path, mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0, size: UInt64(rawSize))
        if let cached = metaCache.withLock({ $0[key] }) {
            switch cached {
            case .missing: return nil
            case .loaded(let meta): return meta
            }
        }
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            metaCache.withLock { cache in
                if cache.count >= maxMetaCacheEntries { cache.removeAll(keepingCapacity: true) }
                cache[key] = .missing
            }
            return nil
        }
        let meta = BundleMeta(isLSUIElement: plistBool(plist["LSUIElement"]),
                              isLSBackgroundOnly: plistBool(plist["LSBackgroundOnly"]),
                              executableName: plist["CFBundleExecutable"] as? String)
        metaCache.withLock { cache in
            if cache.count >= maxMetaCacheEntries { cache.removeAll(keepingCapacity: true) }
            cache[key] = .loaded(meta)
        }
        return meta
    }

    private static func plistBool(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            return ["1", "true", "yes"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return false
    }

    static func isLSUIElement(bundleURL: URL?) -> Bool {
        bundleURL.flatMap(readBundleMeta(bundleURL:))?.isLSUIElement == true
    }

    static func isLSBackgroundOnly(bundleURL: URL?) -> Bool {
        bundleURL.flatMap(readBundleMeta(bundleURL:))?.isLSBackgroundOnly == true
    }

    static func executableURL(for bundleURL: URL, meta: BundleMeta?) -> URL? {
        if let name = meta?.executableName, !name.isEmpty {
            return bundleURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(name)
        }
        return Bundle(url: bundleURL)?.executableURL
    }

    static func shouldProbeLaunchedApp(_ app: RunningAppInfo, knownBundles: Set<String>) -> Bool {
        guard !app.isTerminated, app.bundleIdentifier != selfBundleID else { return false }
        if knownBundles.contains(app.bundleIdentifier) { return true }
        guard !app.bundleIdentifier.hasPrefix("com.apple."), !app.bundleIdentifier.hasSuffix(".helper"),
              let url = app.bundleURL, url.pathExtension.lowercased() == "app",
              !isLSBackgroundOnly(bundleURL: url) else { return false }
        return app.activationPolicy == .accessory || isLSUIElement(bundleURL: url)
    }

    static func unseenOmitted(
        entries: [MenuEntry],
        layout: IconLayout,
        runningApps: [RunningAppInfo],
        applicationRoots: [String] = defaultApplicationRoots,
        excludedRoots: [String] = defaultExcludedRoots,
        binaryScanner: (URL) -> Bool = { MachOStatusBarScanner.shared.referencesStatusBar(executableURL: $0) }
    ) -> [MenuEntry] {
        guard entries.contains(where: { $0.isOverflow || $0.obscured }), layout.newItems != .hidden else { return [] }
        let normalizedRoots = applicationRoots.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let normalizedExcluded = excludedRoots.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let resolvedExcluded = excludedRoots.map {
            let path = URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
            return path.hasSuffix("/") ? path : path + "/"
        }
        let liveBundles = Set(entries.compactMap { $0.key.split(separator: "/").first.map(String.init) })
        let livePIDs = Set(entries.map(\.pid))
        let layoutBundles = Set(layout.order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
        let knownBundles = liveBundles.union(layoutBundles)
        var knownEnclosingAppPaths = Set<String>()
        for app in runningApps where knownBundles.contains(app.bundleIdentifier) || livePIDs.contains(app.pid) {
            guard let url = app.bundleURL else { continue }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            knownEnclosingAppPaths.insert((AppOwner.enclosingApp(of: resolved) ?? resolved).path)
        }
        let selfPID = getpid()
        var seenBundles = Set<String>()
        var result: [MenuEntry] = []
        for app in runningApps {
            guard !app.isTerminated, app.pid != selfPID, !app.bundleIdentifier.hasPrefix("com.apple."),
                  app.bundleIdentifier != selfBundleID, !knownBundles.contains(app.bundleIdentifier), !livePIDs.contains(app.pid),
                  let url = app.bundleURL else { continue }
            let standardizedURL = url.standardizedFileURL
            let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
            guard standardizedURL.pathExtension.lowercased() == "app" || resolvedURL.pathExtension.lowercased() == "app",
                  AppOwner.enclosingApp(of: standardizedURL) == nil, AppOwner.enclosingApp(of: resolvedURL) == nil,
                  !knownEnclosingAppPaths.contains(resolvedURL.path),
                  normalizedRoots.contains(where: { standardizedURL.path.hasPrefix($0) }),
                  !normalizedExcluded.contains(where: { standardizedURL.path.hasPrefix($0) }),
                  !resolvedExcluded.contains(where: { resolvedURL.path.hasPrefix($0) }),
                  let meta = readBundleMeta(bundleURL: resolvedURL), meta.isLSUIElement, !meta.isLSBackgroundOnly,
                  let execURL = executableURL(for: resolvedURL, meta: meta), binaryScanner(execURL),
                  seenBundles.insert(app.bundleIdentifier).inserted else { continue }
            let key = app.bundleIdentifier + "/"
            result.append(MenuEntry(
                id: MenuEntry.stableID(key), pid: app.pid, name: app.localizedName ?? AppOwner.name(of: resolvedURL),
                systemSymbol: nil, frame: .zero, element: AXUIElementCreateApplication(app.pid),
                isOverflow: false, inDrawer: true, key: key, canMove: true, omitted: true, ephemeral: true
            ))
        }
        return result.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
    }
}
