import Foundation
import Testing
@testable import ClonewellCore

/// Ceilings are generous; the PERF lines carry the numbers.
@Suite("Scale", .serialized)
struct ScaleTests {
    @Test func anUnchangedTreeIsCheckedQuickly() throws {
        let work = NSTemporaryDirectory() + "clonewell-scale-" + UUID().uuidString.prefix(6)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let source = work + "/source", destination = work + "/destination"
        for d in 0..<200 {
            let folder = source + "/Users/me/Projects/group\(d % 10)/folder\(d)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for i in 0..<100 { #expect(FileManager.default.createFile(atPath: folder + "/document \(i).txt", contents: Data("x\(i)".utf8))) }
        }
        try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
        let request = CopyRequest(taskID: UUID(), trigger: .manual, sourceRoot: source, destinationRoot: destination,
                                  sourceIsVolume: true, sourceName: "S", options: TaskOptions(), startedAt: Date().addingTimeInterval(5))
        var start = ContinuousClock.now
        #expect(CopyRunner.run(request).record.counts.copied == 20_000)
        print("PERF copy-20k-small-files = \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        start = .now
        let plan = try CopyRunner.plan(request)
        let elapsed = ContinuousClock.now - start
        print("PERF recheck-20k-unchanged = \(elapsed / .milliseconds(1)) ms")
        #expect(plan.counts.unchanged == 20_000 && plan.counts.changedItems == 0)
        #expect(elapsed < .seconds(15))
    }

    @Test func exclusionsAreExactAndQuick() {
        let rules = ExclusionRules.forTask(sourceIsVolume: true, extra: ["*.tmp", "Users/me/Movies/"], exact: ["Users/me/a*b [1]"])
        for path in ["Volumes", ".Trashes", "Users/you/Library/Caches", "private/var/vm", "deep/down/x.tmp", "Users/me/Movies", ".Clonewell",
                     "Users/me/a*b [1]", "Users/me/Library/Containers/com.x/Data/Library/Caches"] {
            #expect(rules.excludes(path), "\(path)")
        }
        for path in ["Users", "Users/me/dev", "Users/me/dev/net/cores", "Users/me/Network", "Users/me/Volumes", "Users/me/.Trashes", "x.tmpl", "Users/me/Movies 2", "Users/me/aXb 1", "Users/me/aXb [1]",
                     "Library", "private/var", "Users/me/Library/Caches/inside", "a//b", ""] {
            #expect(!rules.excludes(path), "\(path)")
        }
        let paths = (0..<1000).map { "Users/me/Projects/app/Sources/Module\($0 % 30)/File \($0).swift" }
        let start = ContinuousClock.now
        var hits = 0
        for _ in 0..<100 { for path in paths where rules.excludes(path) { hits += 1 } }
        print("PERF exclusions-100k-paths = \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        #expect(hits == 0)
    }
}
