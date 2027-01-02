import CTokenWatchroo
import Foundation

/// The only place that calls the library. Every `tw_*` call happens on the main thread, the callback copies its
/// bytes and hops to the main queue, and envelopes are applied in `seq` order. A dropped envelope is logged with its
/// reason through `Log.core`. `setConfig` sends a config changed in the settings window through `tw_set_config`.
@MainActor
final class Core {

    static let shared = Core()

    var snapshotHandler: ((Snapshot) -> Void)?
    var alertHandler: ((AlertPayload) -> Void)?

    private(set) var latestSnapshot: Snapshot?
    private(set) var latestSnapshotAt: Date?

    private var started = false
    private var language: AppLanguage = .en
    private var numberFormat = NumberFormatPayload(locale: Locale(identifier: "en_US_POSIX"))
    private var lastSeq: Int64 = -1
    private let simulatedEnvelopesFile = SimulatedEnvelopes.file(environment: ProcessInfo.processInfo.environment)

    private init() {}

    /// Returns the library's code: 0 ok, 1 bad config, 2 internal error, 3 wrong thread, or -1 when encoding failed.
    /// The language and the number format (#10) are kept and sent with every later config.
    func start(config: Config, language: AppLanguage, numberFormat: NumberFormatPayload) -> Int32 {
        precondition(Thread.isMainThread, "tw_start must be called from the main thread")
        guard !started else { return 0 }
        self.language = language
        self.numberFormat = numberFormat
        guard let json = Core.payload(config: config, language: language, numberFormat: numberFormat) else {
            return -1
        }
        let initCode = ScalaNativeInit()
        guard initCode == 0 else { return initCode }
        // scripts/check-launch.sh checks the limit in this line (#118).
        let process = ProcessInfo.processInfo
        Log.core.notice(
            Core.heapLimitMessage(
                limit: scalanative_GC_get_heap_limit(),
                variable: process.environment["GC_MAXIMUM_HEAP_SIZE"],
                pid: process.processIdentifier
            )
        )
        let context = Unmanaged.passUnretained(self).toOpaque()
        let code = json.withCString { tw_start($0, coreCallback, context) }
        started = code == 0
        return code
    }

    /// Sends a changed config (#8). The library runs one fetch at once and keeps its providers, alert state and schedule.
    func setConfig(_ config: Config) {
        precondition(Thread.isMainThread, "tw_set_config must be called from the main thread")
        guard started else { return }
        guard let json = Core.payload(config: config, language: language, numberFormat: numberFormat) else {
            Log.core.error("tw_set_config: the config could not be encoded")
            return
        }
        let code = json.withCString { tw_set_config($0) }
        if code != 0 {
            Log.core.error("tw_set_config returned \(code)")
        }
    }

    /// The config JSON for the library: the config plus `locale` and `numberFormat`, which `config.json` never has.
    static func payload(config: Config, language: AppLanguage, numberFormat: NumberFormatPayload) -> String? {
        let ffi = FfiConfig(config: config, locale: language, numberFormat: numberFormat)
        guard let data = try? JSONEncoder().encode(ffi) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// `limit` is the value the GC uses. `GC_MAXIMUM_HEAP_SIZE` overrides the cap of the build, and the GC ignores a
    /// value that is not a size, so the variable alone does not tell the limit.
    static func heapLimitMessage(limit: Int, variable: String?, pid: Int32) -> String {
        "GC heap limit: \(limit) bytes, GC_MAXIMUM_HEAP_SIZE=\(variable ?? "unset") pid=\(pid)"
    }

    func refresh() {
        precondition(Thread.isMainThread, "tw_refresh must be called from the main thread")
        guard started else { return }
        let code = tw_refresh()
        if code != 0 {
            Log.core.error("tw_refresh returned \(code)")
        }
        if let simulatedEnvelopesFile {
            SimulatedEnvelopes.lines(in: simulatedEnvelopesFile).forEach(handle)
        }
    }

    func shutdown() {
        precondition(Thread.isMainThread, "tw_shutdown must be called from the main thread")
        guard started else { return }
        started = false
        let code = tw_shutdown()
        if code != 0 {
            Log.core.error("tw_shutdown returned \(code)")
        }
    }

    /// Applies an envelope in `seq` order, or logs why it was dropped. Only an applied envelope advances `lastSeq`.
    func handle(_ data: Data) {
        switch EnvelopeDecoder.decode(data, after: lastSeq) {
        case .failure(let reason):
            Log.core.error(reason.logMessage)
        case .success(let envelope):
            lastSeq = envelope.seq
            switch envelope {
            case .snapshot(_, let snapshot):
                latestSnapshot = snapshot
                latestSnapshotAt = Date()
                snapshotHandler?(snapshot)
            case .alert(_, let alert):
                alertHandler?(alert)
            case .error(let seq, let message):
                Log.core.error("library error: seq=\(seq) message=\(message)")
            }
        }
    }
}

/// Runs on a library worker thread: copy the bytes, then leave immediately. Never calls back into the library.
/// `Core` is a main-actor singleton, so the context pointer is not needed to find it.
private let coreCallback: tw_callback = { cString, _ in
    guard let cString else { return }
    let data = Data(bytes: cString, count: strlen(cString))
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            Core.shared.handle(data)
        }
    }
}
