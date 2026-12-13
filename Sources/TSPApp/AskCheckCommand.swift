import Foundation
import TSPCore

/// Runs the live check of the assistant from the command line, inside the app itself, so the keys are read as the app
/// reads them:
///
///     "The Sahrawat Portfolio.app/Contents/MacOS/TSP" --ask-check [--only figures|changes|notes|tricks|news] [report.md]
///
/// It costs real money (about $5), so it runs only when Harsh says yes. Only the made-up sample family is used, in a
/// throwaway folder; the real records are never opened and nothing asks for Touch ID.
enum AskCheckCommand {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--ask-check") else { return }
        // It spends money, so anything mistyped stops it before a request is made.
        var rest = Array(args[(i + 1)...])
        var group: String?
        if let o = rest.firstIndex(of: "--only") {
            group = o + 1 < rest.count ? rest[o + 1] : ""
            rest.removeSubrange(o..<min(o + 2, rest.count))
        }
        guard group.map(AskCheck.groups.contains) ?? true, rest.count <= 1, !rest.contains(where: { $0.hasPrefix("-") }) else {
            print("Usage: --ask-check [--only \(AskCheck.groups.joined(separator: "|"))] [report.md]"); exit(2)
        }
        let out = rest.first.map { URL(fileURLWithPath: $0) } ?? AskCheck.reportURL()
        let only = group
        ModelCheckCommand.block {
            let result = try await AskCheck.run(only: only) { line in
                print("\(line.passed ? "right" : "WRONG")  \(line.name)\(line.passed ? "" : ": " + line.problems.joined(separator: "; "))")
                fflush(stdout)
            }
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AskCheck.report(result).write(to: out, atomically: true, encoding: .utf8)
            print("\(result.passed) of \(result.lines.count) right, cost $\(String(format: "%.2f", result.dollars)). Report saved to \(out.path)")
        }
    }
}
