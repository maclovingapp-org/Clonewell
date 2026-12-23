import ClonewellCore
import Foundation

// clonewell-cli: the copy engine from the command line, for tests and headless acceptance runs on
// disk images. Not shipped.
//
//   clonewell-cli fixture <folder>               Fill <folder> with every awkward kind of file.
//   clonewell-cli plan <source> <destination>    Show what a copy would do.
//   clonewell-cli copy <source> <destination>    Copy, then verify the copied files.
//   clonewell-cli verify <source> <destination>  Compare checksums of every file.
//   clonewell-cli scan <source> <destination>    Time an unchanged re-check (dry run).
//   clonewell-cli image <path> <MB> <name>       Create an APFS sparse bundle.

let args = Array(CommandLine.arguments.dropFirst())
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
guard let command = args.first else { fail("usage: clonewell-cli fixture|plan|copy|verify|scan|image …") }

func request(_ source: String, _ destination: String) -> CopyRequest {
    let isVolume = VolumeFacts.of(source)?.mountPoint == source
    return CopyRequest(taskID: UUID(), trigger: .manual, sourceRoot: source, destinationRoot: destination,
                       sourceIsVolume: isVolume, sourceName: (source as NSString).lastPathComponent, options: TaskOptions())
}

switch command {
case "fixture":
    guard args.count == 2 else { fail("usage: fixture <folder>") }
    try FileManager.default.createDirectory(atPath: args[1], withIntermediateDirectories: true)
    let manifest = try AwkwardFixture.populate(root: args[1])
    print("Fixture written. Unreadable on purpose: \(manifest.unreadable)")
case "plan":
    guard args.count == 3 else { fail("usage: plan <source> <destination>") }
    let plan = try CopyRunner.plan(request(args[1], args[2]))
    print(PlainLanguage.changes(plan.counts, planned: true))
    for path in plan.changes.replaced.prefix(20) { print("  replace  \(path)") }
    for path in plan.changes.removed.prefix(20) { print("  remove   \(path)") }
case "copy":
    guard args.count == 3 else { fail("usage: copy <source> <destination>") }
    var r = request(args[1], args[2])
    let plan = try CopyRunner.plan(r)
    r.expectedBytes = plan.counts.bytesCopied
    r.expectedArchivedBytes = plan.counts.bytesArchived
    let start = Date()
    let result = CopyRunner.run(r)
    let seconds = Date().timeIntervalSince(start)
    print(PlainLanguage.summary(result.record))
    print(String(format: "%.2f s, %.0f MB/s", seconds, Double(result.record.counts.bytesCopied) / 1_000_000 / max(seconds, 0.001)))
    for problem in result.record.problems.prefix(20) { print("  problem  \(problem.path): \(problem.message)") }
    if let files = result.copiedFiles, !files.isEmpty {
        let summary = Verifier.verify(Verifier.Request(sourceRoot: args[1], destinationRoot: args[2],
                                                       sourceIsVolume: r.sourceIsVolume, only: files))
        print(PlainLanguage.verification(summary))
    }
case "verify":
    guard args.count == 3 else { fail("usage: verify <source> <destination>") }
    let isVolume = VolumeFacts.of(args[1])?.mountPoint == args[1]
    let summary = Verifier.verify(Verifier.Request(sourceRoot: args[1], destinationRoot: args[2], sourceIsVolume: isVolume))
    print(PlainLanguage.verification(summary))
    for path in summary.mismatches.prefix(20) { print("  mismatch \(path)") }
case "scan":
    guard args.count == 3 else { fail("usage: scan <source> <destination>") }
    let start = Date()
    let plan = try CopyRunner.plan(request(args[1], args[2]))
    let seconds = Date().timeIntervalSince(start)
    let items = plan.counts.unchanged + plan.counts.changedItems
    print(String(format: "Checked %d items (%@) in %.2f s: %.0f items/s", items,
                 PlainLanguage.bytes(plan.counts.bytesUnchanged), seconds, Double(items) / max(seconds, 0.001)))
    print(PlainLanguage.changes(plan.counts, planned: true))
case "image":
    guard args.count == 4, let megabytes = Int64(args[2]) else { fail("usage: image <path> <MB> <name>") }
    try DiskImage.create(at: args[1], size: megabytes << 20, volumeName: args[3])
    print("Created \(args[1])")
default:
    fail("Unknown command \(command)")
}
