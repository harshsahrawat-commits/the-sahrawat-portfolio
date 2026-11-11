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
        if let i = args.firstIndex(of: "--format-check"), i + 1 < args.count {
            // Development aid: does the API accept this answer format? Prints "accepted" or why not.
            let file = URL(fileURLWithPath: args[i + 1])
            let model = args.count > i + 2 ? [ModelMix.haiku, ModelMix.sonnet, ModelMix.fable].first { $0.id == args[i + 2] } ?? ModelMix.haiku : ModelMix.haiku
            block {
                guard let data = try? Data(contentsOf: file), let schema = JSONValue.parse(String(decoding: data, as: UTF8.self)) else {
                    print("Couldn't read the format file."); exit(2)
                }
                print(await ModelCheck.formatCheck(schema, reader: try ModelCheck.claudeReader(), model: model))
            }
        }
        guard let i = args.firstIndex(of: "--model-check") else { return }
        let rest = Array(args[(i + 1)...])
        let full = rest.contains("--full")
        var schema = ReadingSchema.schema
        if let s = rest.firstIndex(of: "--format"), s + 1 < rest.count,
           let data = try? Data(contentsOf: URL(fileURLWithPath: rest[s + 1])), let custom = JSONValue.parse(String(decoding: data, as: UTF8.self)) {
            schema = custom   // development aid: try a candidate answer format without rebuilding
        }
        let skip = Set(rest.indices.filter { rest[$0] == "--format" }.map { $0 + 1 })
        let out = rest.indices.first { !rest[$0].hasPrefix("--") && !skip.contains($0) }.map { URL(fileURLWithPath: rest[$0]) } ?? ModelCheck.reportURL()
        block {
            let result = try await ModelCheck.runAll(full: full, reader: try ModelCheck.claudeReader(), schema: schema) { n, total in
                print("read \(n) of \(total)")
            }
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try result.report.write(to: out, atomically: true, encoding: .utf8)
            try ModelCheck.answersJSON(result.runs).write(to: out.deletingPathExtension().appendingPathExtension("json"), atomically: true, encoding: .utf8)
            print(result.report)
            print("Report saved to \(out.path)")
        }
    }

    /// Runs async work to the end, then quits the process.
    static func block(_ work: @escaping @Sendable () async throws -> Void) -> Never {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { try await work() } catch {
                print("The model test stopped: \(error.localizedDescription)")
                exit(1)
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }
}
