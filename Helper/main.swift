import ClonewellCore
import Foundation
import os

// ClonewellHelper: Clonewell's privileged helper, a launch daemon registered by the app with
// SMAppService. It runs as root so it can read every file, freeze the source with a snapshot and
// run scheduled copies while the app is closed. Between runs it waits on a timer and on disk and
// power events, using no CPU.
//
//   ClonewellHelper                      As the daemon (launchd starts it).
//   ClonewellHelper --scheduler <folder> Runs only the scheduler on the tasks in <folder>, with the
//                                        current user's rights and no XPC. For testing.

let log = Logger(subsystem: ClonewellIdentity.logSubsystem, category: "helper")
let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
let arguments = CommandLine.arguments
setvbuf(stdout, nil, _IOLBF, 0)

if let index = arguments.firstIndex(of: "--scheduler"), index + 1 < arguments.count {
    let folder = URL(fileURLWithPath: arguments[index + 1])
    let service = BackupService(folder: folder, version: version) { event in
        if case .runFinished(let record) = event {
            print("finished \(record.kind.rawValue) \(record.trigger.rawValue) \(record.outcome): \(PlainLanguage.summary(record))")
        }
    }
    Task { await service.startScheduling() }
    print("Clonewell scheduler running on \(folder.path)")
    dispatchMain()
}

let dataFolder = URL(fileURLWithPath: "/Library/Application Support/Clonewell", isDirectory: true)
let listener = HelperListener(machServiceName: ClonewellIdentity.helperMachService, dataFolder: dataFolder, version: version)
listener.resume()
let service = listener.service!
Task { await service.startScheduling() }
log.info("Clonewell helper started")
dispatchMain()
