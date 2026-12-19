import AppKit
import Foundation
import Testing
@testable import modaBar

struct DiagnosticsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("modaBar-diag-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func redactionStripsUserPathsAndForbiddenKeys() {
        let home = "/Users/alice"
        #expect(DiagnosticRedaction.sanitizePath("/Users/alice/Library/Logs/modaBar", home: home) == "~/Library/Logs/modaBar")
        #expect(DiagnosticRedaction.sanitizePath("failed at /Users/bob/Desktop/secret.txt", home: home) == "failed at ~/Desktop/secret.txt")

        let fields = DiagnosticRedaction.sanitizeFields([
            "channel": "menuBarAgent",
            "durationMs": "42",
            "query": "WeChat secret",
            "axTitle": "Unread message from Boss",
            "axDescription": "VPN: corp-internal",
            "menuItemName": "PrivateApp",
            "windowTitle": "Confidential Doc",
            "clipboard": "password123",
            "uuid": "1234-5678",
            "serialNumber": "C02XYZ",
            "ip": "10.0.0.1",
            "mac": "aa:bb:cc:dd:ee:ff",
            "note": "path /Users/alice/Documents/test",
        ], home: home)

        #expect(fields["channel"] == "menuBarAgent")
        #expect(fields["durationMs"] == "42")
        #expect(fields["note"] == "path ~/Documents/test")
        for forbidden in ["query", "axTitle", "axDescription", "menuItemName", "windowTitle", "clipboard", "uuid", "serialNumber", "ip", "mac"] {
            #expect(fields[forbidden] == nil)
        }
    }

    @Test func rollingLogRotatesAndCapsTotalSize() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = DiagnosticLog(
            directoryURL: dir,
            maxFileBytes: 1024,
            maxBackups: 2,
            homeDirectory: "/Users/alice"
        )

        for i in 0..<40 {
            log.record(
                level: .info,
                category: "scan",
                event: "menu_scan",
                fields: [
                    "seq": String(i),
                    "query": "SHOULD_NOT_APPEAR_\(i)",
                    "axTitle": "PRIVATE_TITLE_\(i)",
                    "detail": String(repeating: "x", count: 80),
                ]
            )
        }

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.1").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.2").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.3").path))
        #expect(log.totalDiskBytes() <= 1024 * 3 + 512)

        let text = log.recentLogs()
        #expect(!text.contains("SHOULD_NOT_APPEAR"))
        #expect(!text.contains("PRIVATE_TITLE"))
        let lines = text.split(separator: "\n")
        #expect(!lines.isEmpty)
        for line in lines {
            let entry = try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data(line.utf8))
            #expect(entry.category == "scan")
            #expect(entry.event == "menu_scan")
            #expect(entry.fields["query"] == nil)
            #expect(entry.fields["axTitle"] == nil)
        }
    }

    @Test func exportArchiveCreatesReviewableZipWithExpectedFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = DiagnosticLog(directoryURL: dir.appendingPathComponent("logs", isDirectory: true), homeDirectory: "/Users/alice")
        log.record(
            level: .info,
            category: "search",
            event: "panel_shown",
            fields: [
                "cacheCount": "5",
                "query": "SECRET_QUERY",
                "windowTitle": "SECRET_WINDOW",
            ]
        )

        let summary = EnvironmentSummary(
            generatedAt: "2026-12-19T07:00:00Z",
            appVersion: "0.6.3",
            appBuild: "11",
            architecture: "arm64",
            inApplications: true,
            osVersion: "Version 15.4",
            appLanguagePreference: "system",
            resolvedLanguage: "zh-Hans",
            menuAccess: "full",
            screenCaptureAccess: false,
            loginItemStatus: "enabled",
            conflictManager: nil,
            hasNotchApp: false,
            displays: [
                DisplaySummary(
                    label: DiagnosticRedaction.displayLabel(builtIn: true, externalIndex: 0),
                    builtIn: true,
                    width: 1512,
                    height: 982,
                    visibleWidth: 1512,
                    visibleHeight: 945,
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

        let scan = ScanDiagnosticsSnapshot(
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
                durationMs: 28,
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

        let zipURL = dir.appendingPathComponent("export.zip")
        try DiagnosticsExporter.exportArchive(
            summary: summary,
            scan: scan,
            logText: log.recentLogs(),
            to: zipURL
        )
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        let extracted = dir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)

        let summaryURL = extracted.appendingPathComponent("summary.json")
        let scanURL = extracted.appendingPathComponent("scan-diagnostics.json")
        let logURL = extracted.appendingPathComponent("runtime.log")
        #expect(FileManager.default.fileExists(atPath: summaryURL.path))
        #expect(FileManager.default.fileExists(atPath: scanURL.path))
        #expect(FileManager.default.fileExists(atPath: logURL.path))

        let decodedSummary = try JSONDecoder().decode(EnvironmentSummary.self, from: Data(contentsOf: summaryURL))
        let decodedScan = try JSONDecoder().decode(ScanDiagnosticsSnapshot.self, from: Data(contentsOf: scanURL))
        let exportedLog = try String(contentsOf: logURL, encoding: .utf8)

        #expect(decodedSummary == summary)
        #expect(decodedScan == scan)
        #expect(exportedLog.contains("panel_shown"))
        #expect(!exportedLog.contains("SECRET_QUERY"))
        #expect(!exportedLog.contains("SECRET_WINDOW"))

        let markdown = decodedSummary.markdownSummary(scan: decodedScan)
        #expect(markdown.contains("0.6.3"))
        #expect(markdown.contains("builtin: 1512x982"))
        #expect(markdown.contains("regionDropped=2"))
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

    @Test func newDiagnosticLocalizationsLoadInEnglish() {
        #expect(AppLocale.englishString("诊断与反馈") == "Diagnostics & Feedback")
        #expect(AppLocale.englishString("导出诊断报告…") == "Export Diagnostic Report…")
        #expect(AppLocale.englishString("复制环境摘要") == "Copy Environment Summary")
        #expect(AppLocale.englishString("反馈问题") == "Report an Issue")
    }
}
