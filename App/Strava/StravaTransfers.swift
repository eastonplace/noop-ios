import Foundation
import UIKit

/// Task descriptions, filenames and completion signals carry only opaque IDs.
/// A ticket can arrive before the database has opened after iOS relaunches us.
struct RunTransfer: Hashable, Sendable {
    let post: UUID
    let attempt: UUID

    let directory: URL

    init(post: UUID, attempt: UUID, directory: URL = Self.folder) {
        self.directory = directory
        self.post = post
        self.attempt = attempt
    }

    var label: String { post.uuidString + "." + attempt.uuidString }
    init?(_ label: String?, directory: URL = Self.folder) {
        guard let parts = label?.components(separatedBy: "."), parts.count == 2,
              let post = UUID(uuidString: parts[0]), let attempt = UUID(uuidString: parts[1]) else { return nil }
        self.init(post: post, attempt: attempt, directory: directory)
    }

    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "RunTransfers", directoryHint: .isDirectory)
    }
    var body: URL { directory.appending(path: label + ".body") }
    var receipt: URL { directory.appending(path: label + ".receipt") }

    func write(_ data: Data, to url: URL) throws {
        var directory = self.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // URLSession serializes completions, but explicit cancellation and cold-start
    // reconciliation run independently. A late delegate must not recreate a receipt.
    private static let files = NSLock()

    func complete(_ result: RunUpload.Result) {
        Self.files.withLock {
            guard FileManager.default.fileExists(atPath: body.path) else { return }
            try? write(JSONEncoder().encode(result), to: receipt)
            try? FileManager.default.removeItem(at: body)
        }
    }

    func discard() {
        Self.files.withLock {
            try? FileManager.default.removeItem(at: body)
            try? FileManager.default.removeItem(at: receipt)
        }
    }

    /// A source switch cancels transmission, but a receipt already received belongs
    /// to the original source. An explicit disconnect also removes those receipts.
    static func sweep(_ directory: URL, keeping allowed: Set<Self>, preserveReceipts: Bool) {
        Self.files.lock()
        defer { Self.files.unlock() }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        for file in files {
            guard let id = Self(file.deletingPathExtension().lastPathComponent, directory: directory),
                  !allowed.contains(id) else { continue }
            if preserveReceipts, file.pathExtension == "receipt",
               let written = try? file.resourceValues(forKeys: keys).contentModificationDate,
               written.timeIntervalSinceNow > -7 * 86_400 { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    func outcome() -> RunUpload.Result? {
        guard let data = try? Data(contentsOf: receipt) else { return nil }
        return try? JSONDecoder().decode(RunUpload.Result.self, from: data)
    }
}

/// The session calls this object exclusively on its own serial operation queue.
private final class RunReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var bodies: [Int: Data] = [:]

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        let room = 65_536 - (bodies[id]?.count ?? 0)
        if room > 0 { bodies[id, default: Data()].append(data.prefix(room)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = bodies.removeValue(forKey: task.taskIdentifier) ?? Data()
        guard let transfer = RunTransfer(task.taskDescription) else { return }
        let result = RunUpload.result(data, response: task.response as? HTTPURLResponse, now: .now,
                                      code: (error as? URLError)?.code, sent: task.countOfBytesSent)
        // Never retain full responses, athlete data or OAuth tokens with a transfer.
        transfer.complete(result)
        Task { @MainActor in StravaTransfers.shared.onChange?() }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // Disk receipts precede acknowledgement, even if the app is still unlocking.
        DispatchQueue.main.async { StravaTransfers.shared.finishDelivery() }
    }
}

@MainActor
protocol RunDispatcher: AnyObject {
    var directory: URL { get }
    var onChange: (() -> Void)? { get set }
    func submit(_ transfer: RunTransfer, request: URLRequest)
    func reconcile(keeping allowed: Set<RunTransfer>, preserveReceipts: Bool) async -> Set<RunTransfer>
    func cancel(post: UUID?) async
}

@MainActor
final class StravaTransfers: RunDispatcher {
    static let shared = StravaTransfers()
    static let identifier = "com.eastonplace.noop.strava.runs"
    let directory = RunTransfer.folder
    var onChange: (() -> Void)?
    private var deliveries: [() -> Void] = []
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 21_600
        configuration.httpMaximumConnectionsPerHost = 2
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return URLSession(configuration: configuration, delegate: RunReceiver(), delegateQueue: queue)
    }()

    func attach(_ completion: @escaping () -> Void) {
        deliveries.append(completion)
        _ = session
    }

    func finishDelivery() {
        let callbacks = deliveries
        deliveries.removeAll()
        for callback in callbacks { callback() }
        onChange?()
    }

    func submit(_ transfer: RunTransfer, request: URLRequest) {
        let task = session.uploadTask(with: request, fromFile: transfer.body)
        task.taskDescription = transfer.label
        task.resume()
    }

    /// Never lose the watchdog for a suspended task recovered between creation
    /// and resume. We cannot prove what reached Strava, so never issue a new POST.
    static func isActive(_ state: URLSessionTask.State) -> Bool { state == .running }

    func reconcile(keeping allowed: Set<RunTransfer>, preserveReceipts: Bool) async -> Set<RunTransfer> {
        var retained: Set<RunTransfer> = []
        for task in await session.allTasks {
            guard Self.isActive(task.state), let transfer = RunTransfer(task.taskDescription), allowed.contains(transfer) else {
                task.cancel()
                continue
            }
            retained.insert(transfer)
        }
        await Task.detached(priority: .utility) { [directory] in
            RunTransfer.sweep(directory, keeping: allowed, preserveReceipts: preserveReceipts)
        }.value
        return retained
    }

    /// Remove only artifacts in this app's dedicated transfer folder.
    func cancel(post: UUID? = nil) async {
        for task in await session.allTasks {
            if let post, RunTransfer(task.taskDescription)?.post != post { continue }
            task.cancel()
        }
        await Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: RunTransfer.folder,
                                                                       includingPropertiesForKeys: nil)) ?? []
            for file in files {
                guard let transfer = RunTransfer(file.deletingPathExtension().lastPathComponent),
                      post == nil || transfer.post == post else { continue }
                transfer.discard()
            }
        }.value
    }
}

extension NOOPDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == StravaTransfers.identifier else { completionHandler(); return }
        StravaTransfers.shared.attach(completionHandler)
    }
}
