import AppKit
import ModaAppCore
import Testing
@testable import modaBar

struct AppLaunchTests {
    @Test func secondLaunchForwardsOnlyManualOpens() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let owner = open(file.path, O_CREAT | O_EXCL | O_RDWR | O_EXLOCK, 0o600)
        try #require(owner >= 0)
        defer {
            close(owner)
            try? FileManager.default.removeItem(at: file)
        }

        var requests = 0
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                           targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        let manual = AppLaunch(event: event)
        #expect(!manual.claimInstance(at: file) { requests += 1 })
        #expect(requests == 1)
        for source in [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem] {
            event.setParam(NSAppleEventDescriptor(enumCode: OSType(source)), forKeyword: AEKeyword(keyAEPropData))
            let automatic = AppLaunch(event: event)
            #expect(!automatic.claimInstance(at: file) { requests += 1 })
            #expect(requests == 1)
        }
    }
}
