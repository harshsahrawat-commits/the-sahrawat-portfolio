import Foundation
import TSPCore

/// Runs the model test from the command line, inside the app itself, so macOS asks about the Claude key for this
/// app and nothing else:
///
///     "The Sahrawat Portfolio.app/Contents/MacOS/TSPApp" --model-check [--full] [report.md]
///
/// Only made-up files are read. No database is opened and nothing asks for Touch ID.
enum ModelCheckCommand {
    static func runIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--model-check") else { return }
        let rest = Array(args[(i + 1)...])
        let full = rest.contains("--full")
        let out = rest.first { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) } ?? ModelCheck.reportURL()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let result = try await ModelCheck.runAll(full: full, reader: ClaudeClient(secrets: Keychain())) { n, total in
                    print("read \(n) of \(total)")
                }
                try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                try result.report.write(to: out, atomically: true, encoding: .utf8)
                print(result.report)
                print("Report saved to \(out.path)")
            } catch {
                print("The model test stopped: \(error.localizedDescription)")
                exit(1)
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }
}
