import Dispatch
import Foundation
#if os(Windows)
import WinSDK
#else
import Darwin
#endif
import IonHighlighterCore

func terminate(_ code: Int32) -> Never {
    #if os(Windows)
    ExitProcess(UInt32(code))
    fatalError("ExitProcess returned")
    #else
    _exit(code)
    #endif
}

func fail() -> Never {
    try? FileHandle.standardError.write(contentsOf: Data("Invalid highlighter invocation or request.\n".utf8))
    terminate(2)
}
// Only one thread can commit a complete response. The watchdog terminates this one-shot
// helper, including an in-flight upstream tokenizer; it never terminates an Ion process.
final class ResponseWriter: @unchecked Sendable {
    private let lock = NSLock()
    func finish(_ data: Data) -> Never {
        lock.lock()
        do { try FileHandle.standardOutput.write(contentsOf: data) } catch { terminate(2) }
        terminate(0)
    }
}
#if !os(Windows)
signal(SIGPIPE, SIG_IGN)
#endif
guard CommandLine.arguments.count == 2 else { fail() }
let writer = ResponseWriter()
do {
    switch CommandLine.arguments[1] {
    case "--ion-highlighter-info":
        writer.finish(try wire(Engine.info, limit: 256 * 1024))
    case "--ion-highlighter-request":
        var data = Data()
        while let part = try FileHandle.standardInput.read(upToCount: min(8192, Limits.request + 1 - data.count)), !part.isEmpty {
            data.append(part)
            if data.count > Limits.request { fail() }
        }
        let request = try HighlightRequest.decode(data)
        let fallback = try wire(HighlightResponse(id: request.id, status: "budget_exceeded"))
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(request.budget_ms)) {
            writer.finish(fallback)
        }
        writer.finish(try wire(Engine.highlight(request)))
    default:
        fail()
    }
} catch { fail() }
