import AppKit
import Foundation
import ModaAppCore
import ModaDiagnostics
import ModaUpdate
import Testing
@testable import modaBar

struct DiagnosticsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("modaBar-diag-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sampleEnvironment() -> DiagnosticEnvironment {
        DiagnosticEnvironment(
            generatedAt: "2026-12-19T07:00:00Z",
            appName: "modaBar",
            appVersion: "0.6.3",
            appBuild: "11",
            bundleIdentifier: "com.modainnovation.modabar",
            architecture: "arm64",
            inApplications: true,
            osVersion: "Version 15.4",
            languagePreference: "system",
            resolvedLanguage: "zh-Hans",
            displays: [
                DiagnosticDisplayInfo(
                    label: DiagnosticRedactor.displayLabel(builtIn: true, externalIndex: 0),
                    isBuiltIn: true,
                    width: 1512,
                    height: 982,
                    visibleWidth: 1512,
                    visibleHeight: 945,
                    scaleFactor: 2.0,
                    hasNotch: true
                ),
            ]
        )
    }

    private func sampleMenuBarState() -> MenuBarDiagnosticsSnapshot {
        MenuBarDiagnosticsSnapshot(
            generatedAt: "2026-12-19T07:00:00Z",
            menuAccess: "full",
            screenCaptureAccess: false,
            loginItemStatus: "enabled",
            conflictManager: nil,
            hasNotchApp: false,
            organizerConfigured: true,
            organizerBusy: false,
            organizerItemCount: 5,
            organizerSyncState: "idle",
            organizerPendingCount: 0,
            organizerLastFailureReason: nil,
            stripAnchorDisplay: "builtin",
            stripMarkerDisplay: "builtin",
            stripMarkerWidth: 5,
            stripAnchorX: 1220,
            stripMarkerX: 420,
            stripTrappedCount: 25,
            stripSplit: true,
            liveReadingCount: 2,
            displays: [
                DisplaySummary(
                    label: DiagnosticRedactor.displayLabel(builtIn: true, externalIndex: 0),
                    builtIn: true,
                    width: 1512,
                    height: 982,
                    visibleWidth: 1512,
                    visibleHeight: 945,
                    originX: 0,
                    originY: 0,
                    topInset: 37,
                    hasCutout: true,
                    barHeight: 37,
                    statusWidth: 660,
                    revealMode: "automatic",
                    drawerMultiline: false,
                    drawerCount: 5,
                    drawerCompact: false
                ),
            ],
            settings: SettingsSummary(
                foldAtLaunch: true,
                autoFoldDelay: 15,
                hover: false,
                hoverDelay: 250,
                leaveDelay: 400,
                pauseFullScreen: true,
                iconStyle: "application",
                usesOriginals: false,
                showRecent: false,
                previewNew: false,
                shortcutFailedActions: []
            )
        )
    }

    private func sampleScan(durationMs: Int = 28) -> ScanDiagnosticsSnapshot {
        ScanDiagnosticsSnapshot(
            generatedAt: "2026-12-19T07:00:00Z",
            folded: true,
            showingAll: false,
            presentation: "folded",
            cacheCount: 5,
            cacheHasCurrentPositions: true,
            cacheSections: ["visible": 2, "drawer": 3, "hidden": 0, "obscured": 0, "overflow": 0],
            lastScan: MenuScanStats(
                timestamp: "2026-12-19T07:00:00Z",
                channel: .windowList,
                durationMs: durationMs,
                candidateWindows: 12,
                candidateApps: 6,
                candidateItems: 8,
                successCount: 5,
                supportsPressDropped: 1,
                regionDropped: 2,
                axErrors: ["cannotCompleteOrTimeout": 1],
                axTimeoutCount: 1,
                overflowDetected: false,
                obscuredCount: 0,
                recoveredCount: 0,
                accessDenied: false
            ),
            recentScans: []
        )
    }

    @Test func redactionStripsSpacedUserPathsAndStemSuffixKeys() {
        let home = "/Users/Jane Doe"
        #expect(DiagnosticRedactor.sanitizePath("/Users/Jane Doe/Library/Logs/modaBar", home: home) == "~/Library/Logs/modaBar")
        #expect(DiagnosticRedactor.sanitizePath("failed at /Users/John Smith/Desktop/secret.txt", home: home) == "failed at ~/Desktop/secret.txt")
        #expect(
            DiagnosticRedactor.sanitizePath("a=/Users/Jane Doe/a.txt b=/Users/Bob Ross/b.txt c=/Users/charlie", home: home)
                == "a=~/a.txt b=~/b.txt c=~"
        )

        let allowedKeys = [
            "channel", "durationMs", "candidateWindows", "candidateApps", "candidateItems",
            "successCount", "supportsPressDropped", "regionDropped", "axTimeoutCount",
            "axErrors", "overflow", "accessDenied", "errorDomain", "errorCode",
            "source", "mode", "access", "displays", "hasConflict", "inApplications",
            "manager", "from", "to", "wasFolded", "guideOnly", "showingGuide",
            "cacheCount", "usedCache", "folded", "action", "reservedBySystem", "status",
        ]
        for key in allowedKeys {
            #expect(!DiagnosticRedactor.isSensitiveKey(key), "Expected allowed key: \(key)")
        }

        let sensitiveFields: [String: String] = [
            "channel": "menuBarAgent",
            "durationMs": "42",
            "query": "WeChat secret",
            "userQuery": "Slack",
            "search_query": "Mail",
            "axTitle": "Unread message from Boss",
            "axTitleText": "Meeting",
            "axDescription": "VPN: corp-internal",
            "menuItemName": "PrivateApp",
            "menu_item_name": "PrivateApp2",
            "window-title": "Confidential Doc",
            "clipboardText": "password123",
            "targetPath": "/Users/Jane Doe/Documents/a",
            "file_path": "/Users/Jane Doe/Documents/b",
            "deviceUUID": "1234-5678",
            "hardwareSerial": "C02XYZ",
            "clientIP": "10.0.0.1",
            "macAddress": "aa:bb:cc:dd:ee:ff",
            "wifiSSID": "CorpWiFi",
            "authToken": "tok_123",
            "userEmail": "jane@example.com",
            "note": "path /Users/Jane Doe/Documents/test",
        ]

        let fields = DiagnosticRedactor.sanitizeFields(sensitiveFields, home: home)
        #expect(fields["channel"] == "menuBarAgent")
        #expect(fields["durationMs"] == "42")
        #expect(fields["note"] == "path ~/Documents/test")
        #expect(fields.count == 3)
    }

    @Test func errorFieldsOnlyIncludeSanitizedDomainAndCode() {
        let error = NSError(
            domain: "/Users/Jane Doe/custom.domain",
            code: -25204,
            userInfo: [NSLocalizedDescriptionKey: "Sensitive clipboard secret at /Users/Jane Doe/file.txt"]
        )
        let fields = DiagnosticRedactor.errorFields(error, home: "/Users/Jane Doe")
        #expect(fields["errorDomain"] == "~/custom.domain")
        #expect(fields["errorCode"] == "-25204")
        #expect(fields.count == 2)
    }

    @Test func rollingLogRotatesCapsTotalSizeAndTruncatesOnNewline() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = DiagnosticCenter(
            directoryURL: dir,
            appName: "modaBar",
            maxFileBytes: 1024,
            maxBackups: 2,
            homeDirectory: "/Users/Jane Doe",
            subsystem: "com.modainnovation.modabar"
        )

        for i in 0..<40 {
            log.record(
                level: .info,
                category: "scan",
                event: "menu_scan",
                fields: [
                    "seq": String(i),
                    "userQuery": "SHOULD_NOT_APPEAR_\(i)",
                    "axTitle": "PRIVATE_TITLE_\(i)",
                    "detail": String(repeating: "x", count: 80),
                ]
            )
        }
        log.flush()

        let fm = FileManager.default
        let activeURL = dir.appendingPathComponent("modabar.log")
        #expect(fm.fileExists(atPath: activeURL.path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.1").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.2").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.3").path))
        let perms = (try fm.attributesOfItem(atPath: activeURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        #expect(log.totalDiskBytes() <= 1024 * 3 + 512)

        let truncated = log.recentLogs(maxBytes: 450)
        #expect(truncated.utf8.count <= 450)
        #expect(!truncated.contains("SHOULD_NOT_APPEAR"))
        #expect(!truncated.contains("PRIVATE_TITLE"))
        let lines = truncated.split(separator: "\n")
        #expect(!lines.isEmpty)
        var seqs: [Int] = []
        for line in lines {
            let entry = try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data(line.utf8))
            #expect(entry.category == "scan")
            #expect(entry.fields["userQuery"] == nil)
            if let seq = entry.fields["seq"].flatMap(Int.init) { seqs.append(seq) }
        }
        #expect(seqs.last == 39)
    }

    @Test func diagnosticsCenterCapsRecentScanHistoryAndDelegatesContributor() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let center = DiagnosticsCenter(
            center: DiagnosticCenter(directoryURL: dir, appName: "modaBar")
        )
        let contributor = MenuBarDiagnosticContributor(
            state: sampleMenuBarState(),
            scan: sampleScan()
        )
        center.register(contributor: contributor)
        #expect(center.diagnosticSections().count == 4)
        #expect(center.diagnosticAttachments().map(\.fileName) == ["menubar-state.json", "scan-diagnostics.json"])

        for i in 0..<15 {
            let stats = MenuScanStats(
                timestamp: "2026-12-19T07:00:\(String(format: "%02d", i))Z",
                channel: .windowList,
                durationMs: i,
                candidateWindows: i,
                candidateApps: 1,
                candidateItems: 1,
                successCount: 1,
                supportsPressDropped: 0,
                regionDropped: 0,
                axErrors: [:],
                axTimeoutCount: 0,
                overflowDetected: false,
                obscuredCount: 0,
                recoveredCount: 0,
                accessDenied: false
            )
            center.recordScan(stats, source: "test")
        }
        let history = center.recentScanHistory()
        #expect(history.count == 10)
        #expect(history.first?.durationMs == 5)
        #expect(history.last?.durationMs == 14)
    }

    @Test func exportArchiveRedactsLegacyLogsOverwritesSafelyAndIncludesContributorSnapshots() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawLegacyLog = [
            #"{"category":"search","event":"panel_shown","fields":{"cacheCount":"5","futureUserName":"Alice","search_query":"SECRET_QUERY","note":"at /Users/Jane Doe/Desktop/a.txt"},"level":"info","timestamp":"2026-12-19T07:00:00Z"}"#,
            #"{"category":"future","event":"extra","secretToken":"tok_xyz","fields":{"targetPath":"/Users/Jane Doe/b.txt","ok":"1"}}"#,
            "plain legacy line at /Users/Jane Doe/Library/Logs/modaBar/old.log",
        ].joined(separator: "\n")

        let zipURL = dir.appendingPathComponent("export.zip")
        try Data("OLD_EXISTING_ARCHIVE".utf8).write(to: zipURL)

        let state = sampleMenuBarState()
        let scan = sampleScan()
        let contributor = MenuBarDiagnosticContributor(state: state, scan: scan)

        // Overwrite existing file cleanly via ModaDiagnostics.DiagnosticBundleExporter.
        try DiagnosticBundleExporter.exportArchive(
            environment: sampleEnvironment(),
            logText: rawLegacyLog,
            sections: contributor.diagnosticSections(),
            attachments: contributor.diagnosticAttachments(),
            to: zipURL,
            homeDirectory: "/Users/Jane Doe"
        )
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        // No temporary hidden zip files should remain in destination directory.
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(siblings.filter { $0.hasPrefix(".moda-diag-") }.isEmpty)

        let extracted = dir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)

        let envURL = extracted.appendingPathComponent("environment.json")
        let sectionsURL = extracted.appendingPathComponent("sections.json")
        let reportURL = extracted.appendingPathComponent("report.md")
        let stateURL = extracted.appendingPathComponent("menubar-state.json")
        let scanURL = extracted.appendingPathComponent("scan-diagnostics.json")
        let logURL = extracted.appendingPathComponent("runtime.log")
        #expect(FileManager.default.fileExists(atPath: envURL.path))
        #expect(FileManager.default.fileExists(atPath: sectionsURL.path))
        #expect(FileManager.default.fileExists(atPath: reportURL.path))
        #expect(FileManager.default.fileExists(atPath: stateURL.path))
        #expect(FileManager.default.fileExists(atPath: scanURL.path))
        #expect(FileManager.default.fileExists(atPath: logURL.path))

        let decodedEnv = try JSONDecoder().decode(DiagnosticEnvironment.self, from: Data(contentsOf: envURL))
        let decodedState = try JSONDecoder().decode(MenuBarDiagnosticsSnapshot.self, from: Data(contentsOf: stateURL))
        let decodedScan = try JSONDecoder().decode(ScanDiagnosticsSnapshot.self, from: Data(contentsOf: scanURL))
        let exportedLog = try String(contentsOf: logURL, encoding: .utf8)
        let reportMarkdown = try String(contentsOf: reportURL, encoding: .utf8)

        #expect(decodedEnv == sampleEnvironment())
        #expect(decodedState == state)
        #expect(decodedScan == scan)
        #expect(exportedLog.contains("panel_shown"))
        #expect(exportedLog.contains("~/Desktop/a.txt"))
        #expect(exportedLog.contains("~/Library/Logs/modaBar/old.log"))
        #expect(!exportedLog.contains("SECRET_QUERY"))
        #expect(!exportedLog.contains("futureUserName"))
        #expect(!exportedLog.contains("tok_xyz"))
        #expect(!exportedLog.contains("targetPath"))
        #expect(!exportedLog.contains("/Users/Jane Doe"))

        #expect(reportMarkdown.contains("0.6.3"))
        #expect(reportMarkdown.contains("builtin: 1512x982"))
        #expect(reportMarkdown.contains("display.builtin: 1512x982"))
        #expect(reportMarkdown.contains("origin=(0,0)"))
        #expect(reportMarkdown.contains("organizerSyncState: idle"))
        #expect(reportMarkdown.contains("stripMarkerWidth: 5"))
        #expect(reportMarkdown.contains("stripAnchorX: 1220"))
        #expect(reportMarkdown.contains("stripMarkerX: 420"))
        #expect(reportMarkdown.contains("stripTrappedCount: 25"))
        #expect(reportMarkdown.contains("stripSplit: true"))
        #expect(!DiagnosticRedactor.isSensitiveKey("reference"))
        #expect(!DiagnosticRedactor.isSensitiveKey("trappedCount"))
        #expect(reportMarkdown.contains("regionDropped=2"))
        #expect(reportMarkdown.contains("liveReadingCount: 2"))
    }

    @Test func exportArchivePreservesExistingFileOnCompressionFailure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("important.zip")
        let original = Data("KEEP_ORIGINAL_DATA".utf8)
        try original.write(to: zipURL)

        let contributor = MenuBarDiagnosticContributor(state: sampleMenuBarState(), scan: sampleScan())
        #expect(throws: DiagnosticExportError.self) {
            try DiagnosticBundleExporter.exportArchive(
                environment: sampleEnvironment(),
                logText: "",
                sections: contributor.diagnosticSections(),
                attachments: contributor.diagnosticAttachments(),
                to: zipURL,
                compressorPath: "/usr/bin/false"
            )
        }

        let remaining = try Data(contentsOf: zipURL)
        #expect(remaining == original)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(siblings.filter { $0.hasPrefix(".moda-diag-") }.isEmpty)
    }

    @Test func scanCollectorResetsFallbackCountsAndSupportsConcurrentUpdates() {
        let collector = MenuScanCollector()
        collector.setChannel(.menuBarAgent)
        collector.addCandidateWindows(3)
        collector.addCandidateItems(7)
        collector.addRegionDropped(4)
        collector.recordAXError(.cannotComplete)

        // Fallback must not carry over counts from the empty MenuBarAgent pass.
        collector.resetForFallback(channel: .applicationFallback)
        collector.addCandidateApps(4)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            collector.addCandidateItems(1)
            collector.addSupportsPressDropped(1)
            collector.recordAXError(.attributeUnsupported)
        }

        let stats = collector.finish(entries: [])
        #expect(stats.channel == .applicationFallback)
        #expect(stats.candidateWindows == 0)
        #expect(stats.candidateApps == 4)
        #expect(stats.candidateItems == 8)
        #expect(stats.regionDropped == 0)
        #expect(stats.supportsPressDropped == 8)
        #expect(stats.axTimeoutCount == 0)
        #expect(stats.axErrors["cannotCompleteOrTimeout"] == nil)
        #expect(stats.axErrors["attributeUnsupported"] == 8)
        #expect(!stats.accessDenied)
    }

    @Test func menuReaderEmitsDeniedStatsWithoutChangingErrorBehavior() {
        var captured: MenuScanStats?
        #expect(throws: MenuReader.ReadError.accessDenied) {
            _ = try MenuReader.entries(
                in: CGRect(x: 0, y: 0, width: 1440, height: 32),
                dividerX: nil,
                access: .basic
            ) { stats in
                captured = stats
            }
        }
        #expect(captured?.channel == .denied)
        #expect(captured?.accessDenied == true)
        #expect(captured?.successCount == 0)
    }

    @Test func diagnosticAndFeedbackLocalizationsLoadInEnglish() {
        #expect(AppLocale.englishString("诊断与反馈") == "Diagnostics & Feedback")
        #expect(AppLocale.englishString("导出诊断报告…") == "Export Diagnostic Report…")
        #expect(AppLocale.englishString("复制环境摘要") == "Copy Environment Summary")
        #expect(AppLocale.englishString("反馈问题") == "Report an Issue")
        #expect(AppLocale.englishString("反馈问题…") == "Report an Issue…")
        #expect(AppLocale.englishString("导出诊断包…") == "Export Diagnostics…")
        #expect(AppLocale.englishString("提交 GitHub Issue") == "Open GitHub Issue")
        #expect(AppLocale.englishString("发送邮件") == "Send Email")
    }

    @Test func feedbackConfigTargetsModaBarRepositoryAndSupportEmail() {
        let config = DiagnosticsCenter.feedbackConfig
        #expect(config.appName == "modaBar")
        #expect(config.issueURL.absoluteString == "https://github.com/ModaInnovation/modabar/issues/new")
        #expect(config.supportEmail == "support@modainnovation.com")

        let draft = IssueReportDraft(title: "Drawer layout issue", category: .bug, summary: "Icons clipped")
        let markdown = IssueReportBuilder.buildMarkdown(
            draft: draft,
            environment: sampleEnvironment(),
            extraSections: MenuBarDiagnosticContributor(state: sampleMenuBarState(), scan: sampleScan()).diagnosticSections()
        )
        let plan = IssueReportBuilder.buildGitHubIssuePlan(config: config, draft: draft, fullMarkdown: markdown)
        #expect(plan.url.absoluteString.hasPrefix("https://github.com/ModaInnovation/modabar/issues/new?"))
        #expect(markdown.contains("Permissions & Environment"))
        #expect(markdown.contains("Menu Scan & Cache"))

        let mailPlan = IssueReportBuilder.buildMailtoPlan(config: config, draft: draft, fullMarkdown: markdown)
        #expect(mailPlan?.url.absoluteString.hasPrefix("mailto:support@modainnovation.com?") == true)
    }

    @Test func updaterEventsLogRedactedDiagnostics() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let center = DiagnosticCenter(
            directoryURL: dir,
            appName: "modaBar",
            homeDirectory: "/Users/Jane Doe"
        )
        let handler: (UpdateEvent) -> Void = center.updateEventHandler()
        handler(.startFailed("Failed at /Users/Jane Doe/Applications/modaBar.app"))
        handler(.error("Appcast error at /Users/Jane Doe/Library/Caches"))
        handler(.blocked("Busy recording"))
        handler(.upToDate)

        let lines = center.recentLogs().split(separator: "\n")
        #expect(lines.count == 4)
        let entries = try lines.map { try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data($0.utf8)) }
        #expect(entries[0].level == .error)
        #expect(entries[0].category == "updater")
        #expect(entries[0].event == "startFailed")
        #expect(entries[0].fields["detail"] == "Failed at ~/Applications/modaBar.app")

        #expect(entries[1].level == .error)
        #expect(entries[1].category == "updater")
        #expect(entries[1].event == "error")
        #expect(entries[1].fields["detail"] == "Appcast error at ~/Library/Caches")

        #expect(entries[2].level == .warning)
        #expect(entries[2].category == "updater")
        #expect(entries[2].event == "blocked")
        #expect(entries[2].fields["reason"] == "Busy recording")

        #expect(entries[3].level == .info)
        #expect(entries[3].category == "updater")
        #expect(entries[3].event == "upToDate")

        #expect(center.recentErrors().count == 2)
    }

    @Test func mainActorContributorRunsSafelyFromBackgroundThread() async throws {
        final class MainActorStateBox: @unchecked Sendable {
            @MainActor var readsOnMain = 0
            let state: MenuBarDiagnosticsSnapshot
            let scan: ScanDiagnosticsSnapshot

            init(state: MenuBarDiagnosticsSnapshot, scan: ScanDiagnosticsSnapshot) {
                self.state = state
                self.scan = scan
            }

            @MainActor func read() -> MenuBarDiagnosticContributor.SnapshotPair {
                #expect(Thread.isMainThread)
                readsOnMain += 1
                return (state, scan)
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let box = MainActorStateBox(state: sampleMenuBarState(), scan: sampleScan())
        let contributor = await MainActor.run {
            MenuBarDiagnosticContributor.mainActor { box.read() }
        }
        let center = DiagnosticsCenter(
            center: DiagnosticCenter(directoryURL: dir, appName: "modaBar")
        )
        center.register(contributor: contributor)

        let (sections, attachments, ranOffMain) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let offMain = !Thread.isMainThread
                let sections = center.diagnosticSections()
                let attachments = center.diagnosticAttachments()
                continuation.resume(returning: (sections, attachments, offMain))
            }
        }

        #expect(ranOffMain)
        #expect(sections.count == 4)
        #expect(attachments.map(\.fileName) == ["menubar-state.json", "scan-diagnostics.json"])

        let mainSections = await MainActor.run { center.diagnosticSections() }
        #expect(mainSections.count == 4)
        let mainReads = await MainActor.run { box.readsOnMain }
        #expect(mainReads >= 2)
    }

    @Test func mainActorContributorDoesNotBlockWhenMainThreadIsBusy() async throws {
        let box = DiagnosticSnapshotBox()
        box.publish((sampleMenuBarState(), sampleScan()))
        let pair = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: box.read())
            }
        }
        #expect(pair.state?.menuAccess == "full")
        #expect(pair.scan?.cacheCount == sampleScan().cacheCount)
    }

    @Test func organizerDiagnosticsLogScansAndRedactedSnapshotFailures() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let failureKeys = [
            "reason", "source", "anchorScreenIdx", "markerScreenIdx",
            "anchorWidth", "markerWidth", "folded", "showingAll", "displayCount",
        ]
        for key in failureKeys {
            #expect(!DiagnosticRedactor.isSensitiveKey(key), "Unexpectedly sensitive key: \(key)")
        }

        let center = DiagnosticsCenter(
            center: DiagnosticCenter(directoryURL: dir, appName: "modaBar")
        )
        let sources = ["organizer.refresh", "organizer.flush", "organizer.restore", "organizer.collapsed"]
        for (index, source) in sources.enumerated() {
            let stats = MenuScanStats(
                timestamp: "2026-12-24T07:00:0\(index)Z",
                channel: .windowList,
                durationMs: 12 + index,
                candidateWindows: 40,
                candidateApps: 12,
                candidateItems: 18,
                successCount: 16,
                supportsPressDropped: 0,
                regionDropped: 2,
                axErrors: [:],
                axTimeoutCount: 0,
                overflowDetected: false,
                obscuredCount: 0,
                recoveredCount: 0,
                accessDenied: false
            )
            center.recordScan(stats, source: source)
        }
        center.recordOrganizerSnapshotFailed(
            reason: "crossDisplay",
            source: "organizer.flush",
            anchorScreenIdx: 1,
            markerScreenIdx: 0,
            anchorWidth: 16,
            markerWidth: 5,
            folded: false,
            showingAll: true,
            displayCount: 2
        )

        let entries = try center.center.recentLogs().split(separator: "\n").map {
            try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data($0.utf8))
        }
        let scans = entries.filter { $0.category == "scan" && $0.event == "menu_scan" }
        #expect(scans.map { $0.fields["source"] } == sources)

        let failure = try #require(entries.first { $0.category == "organizer" && $0.event == "snapshot_failed" })
        #expect(failure.level == .warning)
        #expect(failure.fields["reason"] == "crossDisplay")
        #expect(failure.fields["source"] == "organizer.flush")
        #expect(failure.fields["anchorScreenIdx"] == "1")
        #expect(failure.fields["markerScreenIdx"] == "0")
        #expect(failure.fields["anchorWidth"] == "16")
        #expect(failure.fields["markerWidth"] == "5")
        #expect(failure.fields["folded"] == "false")
        #expect(failure.fields["showingAll"] == "true")
        #expect(failure.fields["displayCount"] == "2")

        #expect(
            AppLocale.englishString("无法定位当前屏幕的菜单栏分隔线，请稍候或将窗口移至主屏后重试。")
                == "Couldn’t locate the menu bar divider on this display. Wait a moment or move Settings to the main display and retry."
        )
    }

    @Test func applicationEntriesCountsProbedCandidateApps() {
        let collector = MenuScanCollector()
        collector.setChannel(.menuBarAgent)
        let region = CGRect(x: 0, y: 0, width: 1440, height: 32)
        _ = MenuReader.applicationEntries([getpid(), 999_999], region: region, dividerX: nil, hiddenX: nil, collector: collector)
        let stats = collector.finish(entries: [])
        #expect(stats.candidateApps == 1)
    }

    @Test func screenChangeTriggerAndSpaceSwitchLogGating() {
        let primary = Display(
            id: "external-1", name: "外接屏", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 78, width: 1920, height: 972),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let primaryAutoHidden = Display(
            id: "external-1", name: "外接屏", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let resized = Display(
            id: "external-1", name: "外接屏", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let builtin = Display(
            id: "builtin", name: "内建", builtIn: true,
            frame: CGRect(x: -1280, y: 0, width: 1280, height: 832),
            visibleFrame: CGRect(x: -1280, y: 0, width: 1280, height: 803),
            topInset: 28, rightArea: nil, leftArea: nil
        )

        #expect(BarController.ScreenChangeTrigger(notificationName: NSWorkspace.didWakeNotification) == .wake)
        #expect(BarController.ScreenChangeTrigger(notificationName: NSApplication.didChangeScreenParametersNotification) == .screenParameters)
        #expect(BarController.ScreenChangeTrigger(notificationName: NSWorkspace.activeSpaceDidChangeNotification) == .activeSpace)
        #expect(BarController.ScreenChangeTrigger(notificationName: nil) == .unknown)

        // Active space switches with unchanged topology (or visibleFrame-only change) are suppressed.
        #expect(!BarController.shouldLogScreenChanged(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [primary]))
        #expect(!BarController.shouldLogScreenChanged(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [primaryAutoHidden]))

        let primaryWithCutout = Display(
            id: "external-1", name: "外接屏", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 78, width: 1920, height: 972),
            topInset: 28, rightArea: nil, leftArea: nil
        )
        // Active space switches with topology changes (including cutout-only change) still log.
        #expect(BarController.shouldLogScreenChanged(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [primary, builtin]))
        #expect(BarController.shouldLogScreenChanged(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [resized]))
        #expect(BarController.shouldLogScreenChanged(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [builtin]))
        #expect(BarController.shouldLogScreenChanged(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [primaryWithCutout]))

        // Wake, screen parameter, and unknown notifications always log.
        #expect(BarController.shouldLogScreenChanged(trigger: .wake, previousDisplays: [primary], updatedDisplays: [primary]))
        #expect(BarController.shouldLogScreenChanged(trigger: .screenParameters, previousDisplays: [primary], updatedDisplays: [primary]))
        #expect(BarController.shouldLogScreenChanged(trigger: .unknown, previousDisplays: [primary], updatedDisplays: [primary]))

        for key in ["source", "displays", "wasFolded"] {
            #expect(!DiagnosticRedactor.isSensitiveKey(key), "Unexpectedly sensitive key: \(key)")
        }
    }

    @Test func stripAnchorAndMarkerNilFormatAsNone() {
        let state = MenuBarDiagnosticsSnapshot(
            generatedAt: "2026-12-25T09:00:00Z",
            menuAccess: "full",
            screenCaptureAccess: false,
            loginItemStatus: "enabled",
            conflictManager: nil,
            hasNotchApp: false,
            organizerConfigured: true,
            organizerBusy: false,
            organizerItemCount: 0,
            organizerSyncState: "idle",
            organizerPendingCount: 0,
            organizerLastFailureReason: nil,
            stripAnchorDisplay: nil,
            stripMarkerDisplay: nil,
            stripMarkerWidth: nil,
            stripAnchorX: nil,
            stripMarkerX: nil,
            stripTrappedCount: 0,
            stripSplit: false,
            liveReadingCount: 0,
            displays: [],
            settings: sampleMenuBarState().settings
        )
        let contributor = MenuBarDiagnosticContributor(state: state, scan: sampleScan())
        let items = contributor.diagnosticSections().first { $0.id == "modabar-settings" }?.items ?? []
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.key, $0.value) })
        #expect(fields["stripAnchorX"] == "none")
        #expect(fields["stripMarkerX"] == "none")
        #expect(fields["stripTrappedCount"] == "0")
        #expect(fields["stripSplit"] == "false")
    }
}
