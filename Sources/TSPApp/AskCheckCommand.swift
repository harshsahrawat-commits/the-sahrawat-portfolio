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
        var rest = Array(args[(i + 1)...])
        var only: String?
        if rest.first == "--only", rest.count > 1 { only = rest[1]; rest.removeFirst(2) }
        let out = rest.first.map { URL(fileURLWithPath: $0) } ?? AskCheck.reportURL()
        let group = only
        ModelCheckCommand.block {
            let result = try await AskCheck.run(only: group) { line in
                print("\(line.passed ? "right" : "WRONG")  \(line.name)\(line.passed ? "" : ": " + line.problems.joined(separator: "; "))")
                fflush(stdout)
            }
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AskCheck.report(result).write(to: out, atomically: true, encoding: .utf8)
            print("\(result.passed) of \(result.lines.count) right, cost $\(String(format: "%.2f", result.dollars)). Report saved to \(out.path)")
        }
    }
}
