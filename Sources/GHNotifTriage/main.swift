import AppKit
import Foundation

let args = CommandLine.arguments

if args.contains("--self-test") {
    try await SelfTest.run()
    exit(0)
}

if args.contains("--once") {
    let allSince = args.firstIndex(of: "--all-since").map { args[$0 + 1] }
    let apply = args.contains("--apply") && allSince == nil
    do {
        let r = try await Triage.run(apply: apply, allSince: allSince, echo: true)
        print("\(r.done.count) done, \(r.kept) kept")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if args.contains("--review") {
    let since = args.firstIndex(of: "--since").flatMap { ISO8601DateFormatter().date(from: args[$0 + 1]) } ?? Date().addingTimeInterval(-86400)
    do {
        if args.contains("--save") {
            print(try await Review.runAndSave(since: since).path)
        } else {
            let input = try await Review.gatherInput(since: since)
            print(args.contains("--print-input") ? input : try Review.askClaude(system: Review.prompt(), input: input))
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

// Only one menu bar instance.
let bundleID = Bundle.main.bundleIdentifier ?? ""
if !bundleID.isEmpty,
   NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0 != .current }) {
    exit(0)
}

TriageApp.main()
