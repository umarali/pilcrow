import Darwin
import Foundation
import PilcrowCore

struct DeliveryFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Retention also runs every hour while Pilcrow stays open, besides launch, Finish and Send.
/// The stores are actors, so the disk work stays off the main thread.
enum Retention {
    static let interval: Duration = .seconds(60 * 60)

    /// The first pass comes one interval after the call; launch runs its own.
    static func repeating(every interval: Duration = Retention.interval,
                          _ pass: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            while true {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled else { return }
                await pass()
            }
        }
    }
}

/// Opening a capture folder that Clear or retention would remove. A symlink, a non-directory,
/// another owner or a folder already gone is a deliberate skip. A folder whose lock is taken is
/// busy: another running Pilcrow has it open in Review, is exporting it or keeps it as its
/// recovery copy. Retention leaves it quietly; Clear leaves it and says so. Any other failure
/// leaves private data on disk, so the caller reports it.
enum FolderLock {
    case locked(Int32)
    case busy
    case skipped
    case failed

    /// `opened` runs between open and lock; tests use it to remove the folder at that moment.
    static func acquire(_ url: URL, opened: (URL) -> Void = { _ in }) -> FolderLock {
        var named = stat()
        if lstat(url.path, &named) != 0 { return errno == ENOENT ? .skipped : .failed }
        guard named.st_mode & S_IFMT == S_IFDIR, named.st_uid == geteuid() else { return .skipped }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return [ENOENT, ELOOP, ENOTDIR].contains(errno) ? .skipped : .failed }
        opened(url)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { close(descriptor); return .failed }
        guard info.st_uid == geteuid() else { close(descriptor); return .skipped }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(descriptor)
            return error == EWOULDBLOCK ? .busy : .failed
        }
        // Another Pilcrow may have removed or replaced the folder between open and lock.
        // A lock on a deleted directory protects nothing.
        guard lstat(url.path, &named) == 0, named.st_dev == info.st_dev, named.st_ino == info.st_ino else {
            close(descriptor)
            return .skipped
        }
        return .locked(descriptor)
    }

    /// Both stores date a new private folder from the same Finish as the manifest.
    static func create(_ folder: URL, finishedAt: Date?) throws -> Int32 {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard case .locked(let descriptor) = acquire(folder) else { throw DeliveryFailure("Couldn’t secure capture folder") }
        do {
            if let finishedAt { try files.setAttributes([.creationDate: finishedAt], ofItemAtPath: folder.path) }
            return descriptor
        } catch {
            // Nothing has been exported to this new folder.
            _ = rmdir(folder.path)
            close(descriptor)
            throw error
        }
    }

    static func created(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1_000_000_000)
    }
}

/// What a removal pass left on disk. Retention ignores busy folders; Clear reports them, and
/// Settings keeps Clear available so it can be tried again once the other Pilcrow lets go.
struct Leftovers: Equatable, Sendable {
    var failed = false
    /// Captures another running Pilcrow is using, by ID: a capture it keeps both as a recovery
    /// copy and in the outbox counts once.
    var busy: Set<UUID> = []

    var isEmpty: Bool { !failed && busy.isEmpty }

    func adding(_ other: Leftovers) -> Leftovers {
        Leftovers(failed: failed || other.failed, busy: busy.union(other.busy))
    }

    /// The ¶ menu line after an explicit Clear.
    var report: String {
        if failed { return "Couldn’t clear some recent captures" }
        if busy.isEmpty { return "Cleared recent captures" }
        return busy.count == 1 ? "Couldn’t clear 1 capture another Pilcrow is using"
            : "Couldn’t clear \(busy.count) captures another Pilcrow is using"
    }
}

/// Whether Review may show a capture. Busy is temporary contention, such as another Pilcrow
/// checking the folder; the capture stays and Review can be tried again. Failed is a folder this
/// Pilcrow can't open, such as one without read permission; the capture stays too.
enum ReviewHold: Equatable, Sendable {
    case held
    case gone
    case busy
    case failed
}

/// Only the App calls this store. An injectable root also allows disposable
/// filesystem probes without touching Application Support.
actor OutboxStore {
    let root: URL
    private let files = FileManager.default
    private var exporting: [UUID: Int32] = [:]
    private var discarded: [UUID: Int32] = [:]
    /// Captures Review shows. The item lock keeps this store's retention and any other
    /// running Pilcrow's away from the folder until Review closes.
    private var held: [UUID: (count: Int, descriptor: Int32?)] = [:]
    /// Runs while a Review hold has opened the folder but not yet locked it. Tests only.
    private let holdOpened: @Sendable (URL) -> Void

    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Pilcrow/Outbox", isDirectory: true),
         holdOpened: @escaping @Sendable (URL) -> Void = { _ in }) {
        self.root = root
        self.holdOpened = holdOpened
    }

    nonisolated func folder(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Hold an item lock across background export; retention cannot remove it.
    func prepare(_ id: UUID, finishedAt: Date? = nil) throws -> URL {
        try prepareRoot()
        guard let rootDescriptor = lockDirectory(root) else { throw DeliveryFailure("Couldn’t save capture") }
        defer { close(rootDescriptor) }
        let item = folder(for: id)
        exporting[id] = try FolderLock.create(item, finishedAt: finishedAt)
        return item
    }

    func releaseExport(_ id: UUID) {
        guard let descriptor = exporting.removeValue(forKey: id) else { return }
        keepForReviewOrClose(descriptor, id: id)
    }

    /// A recovery Review can start before its outbox folder exists or becomes readable.
    private func keepForReviewOrClose(_ descriptor: Int32, id: UUID) {
        if let hold = held[id], hold.descriptor == nil { held[id] = (hold.count, descriptor) }
        else { close(descriptor) }
    }

    /// Protect a capture before Review shows it, until `release`. Gone when its folder is
    /// already removed or, for a first hold, past 24 hours; a hold taken earlier keeps it past
    /// that. Without `requireItem`, a capture with no reachable outbox folder, such as a recovery
    /// copy while the outbox is missing or not a folder, is held too, and a send that publishes
    /// it later takes the new folder's lock. So is one whose unpublished outbox folder can't be
    /// opened: the recovery copy has the files, and only a send that publishes reports the outbox.
    /// The age check reads the clock after locking, since the lock can wait past expiry.
    func hold(_ id: UUID, requireItem: Bool = true, now: @Sendable () -> Date = { Date() }) -> ReviewHold {
        if let hold = held[id] {
            held[id] = (hold.count + 1, hold.descriptor)
            return .held
        }
        let item = folder(for: id)
        var info = stat()
        if lstat(item.path, &info) != 0 {
            let error = errno
            guard requireItem else {
                held[id] = (1, nil)
                return .held
            }
            return [ENOENT, ENOTDIR].contains(error) ? .gone : .failed
        }
        switch FolderLock.acquire(item, opened: holdOpened) {
        case .locked(let descriptor):
            var locked = stat()
            guard fstat(descriptor, &locked) == 0,
                  now().timeIntervalSince(FolderLock.created(locked)) <= DeliveryText.retention else {
                close(descriptor)
                return .gone
            }
            held[id] = (1, descriptor)
            return .held
        case .busy: return .busy
        case .failed:
            guard !requireItem else { return .failed }
            held[id] = (1, nil)
            return .held
        case .skipped:
            guard !requireItem else { return .gone }
            held[id] = (1, nil)
            return .held
        }
    }

    func release(_ id: UUID) {
        guard let hold = held[id] else { return }
        if hold.count > 1 { held[id] = (hold.count - 1, hold.descriptor); return }
        held.removeValue(forKey: id)
        if let descriptor = hold.descriptor { close(descriptor) }
    }

    /// The item lock for a store operation: a duplicate of Review's lock, which stays held
    /// when the caller closes it, or a fresh one.
    private func lockItem(_ id: UUID) -> Int32? {
        if let descriptor = held[id]?.descriptor {
            let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
            return duplicate >= 0 ? duplicate : nil
        }
        return lockDirectory(folder(for: id))
    }

    func create(_ approval: ApprovalExport, imageData: [Data], destination: Destination, project: URL?,
                shellPath: String = LoginShell.path) throws -> URL {
        defer { releaseExport(approval.id) }
        guard imageData.count == approval.attachments.count else {
            throw DeliveryFailure("Couldn’t save every image. The capture was kept.")
        }
        let item = folder(for: approval.id)
        let needsFolder = approval.folder != item && !files.fileExists(atPath: item.path)
        if needsFolder {
            // Retry a partial publication using the retained recovery bytes. The item's age,
            // which retention reads, counts from Finish, not from this retry.
            _ = try prepare(approval.id, finishedAt: approval.finishedAt)
        } else if exporting[approval.id] == nil,
                  !files.fileExists(atPath: item.appendingPathComponent("manifest.json").path),
                  let descriptor = lockItem(approval.id) {
            // An unpublished item (no manifest yet) is re-locked whatever its folder, so a
            // failed first publication never blocks later sends.
            exporting[approval.id] = descriptor
        }
        try validateParents()
        guard let rootDescriptor = lockDirectory(root) else { throw DeliveryFailure("Couldn’t save capture") }
        defer { close(rootDescriptor) }
        guard exporting[approval.id] != nil else { throw DeliveryFailure("Couldn’t save capture") }
        // Normal Finish exported here already. Write bytes again only for recovery
        // from an earlier failure to prepare the outbox.
        if approval.folder != item {
            // A readable partial item may predate this retry. Match the manifest's original date.
            if !needsFolder { try files.setAttributes([.creationDate: approval.finishedAt], ofItemAtPath: item.path) }
            for (attachment, data) in zip(approval.attachments, imageData) {
                try data.write(to: item.appendingPathComponent(attachment.name), options: .atomic)
            }
        }
        if approval.folder != item { Export.copyCalibrationData(from: approval.folder, to: item) }
        let paths = approval.imageURLs(in: item).map(\.path)
        let messageURL = item.appendingPathComponent("message-for-agent.md")
        try Data(DeliveryText.fileMessage(approvedText: approval.text, imagePaths: paths).utf8)
            .write(to: messageURL, options: .atomic)
        try writeCommand(destination: destination, project: project, paths: paths,
                         messageURL: messageURL, item: item, shellPath: shellPath)
        // Attachments retain optional frame provenance and mark OCR on recovery and routing.
        // MCP serves a capture for 24 hours from Finish, however late it is published.
        let manifest = OutboxManifest(id: approval.id, createdAt: approval.finishedAt, destination: destination,
                                      text: approval.text, attachments: approval.attachments)
        try OutboxManifest.encoder().encode(manifest).write(to: item.appendingPathComponent("manifest.json"), options: .atomic)
        return item
    }

    /// Publish a capture for an explicit send unless its outbox item is already published.
    /// Another Pilcrow's Clear can remove a recovery copy's published item once Review lets go;
    /// the next send publishes it again from the recovery copy, still dated from Finish. An item
    /// Review holds is locked, so it is still there.
    func publish(_ approval: ApprovalExport, shellPath: String) throws {
        // A readable folder may contain a partial export. Only a manifest means it was published.
        if let descriptor = lockItem(approval.id) {
            defer { keepForReviewOrClose(descriptor, id: approval.id) }
            var info = stat()
            if fstatat(descriptor, "manifest.json", &info, AT_SYMLINK_NOFOLLOW) == 0 { return }
            guard errno == ENOENT else { throw DeliveryFailure("Couldn’t inspect capture") }
        }
        _ = try create(approval, imageData: approval.imageData, destination: .clipboard, project: nil, shellPath: shellPath)
    }

    /// Update the destination and return this handoff's script, if the destination uses a terminal.
    func route(_ approval: ApprovalExport, destination: Destination, project: URL?, shellPath: String) throws -> URL? {
        try validateParents()
        guard let rootDescriptor = lockDirectory(root) else { throw DeliveryFailure("The outbox is busy.") }
        defer { close(rootDescriptor) }
        let item = folder(for: approval.id)
        guard let descriptor = lockItem(approval.id) else { throw DeliveryFailure("This capture is no longer available. Finish a new annotation.") }
        defer { close(descriptor) }
        let manifestURL = item.appendingPathComponent("manifest.json")
        var manifest = try OutboxManifest.decoder().decode(OutboxManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.id == approval.id else { throw DeliveryFailure("This capture is no longer available.") }
        let script = try writeCommand(destination: destination, project: project, paths: approval.imageURLs(in: item).map(\.path),
                         messageURL: item.appendingPathComponent("message-for-agent.md"), item: item, shellPath: shellPath)
        // Preserve the legacy MCP destination when routing an older manifest.
        if manifest.destination != .mcp { manifest.destination = destination }
        do {
            try OutboxManifest.encoder().encode(manifest).write(to: manifestURL, options: .atomic)
        } catch {
            if let script { try? files.removeItem(at: script) }
            throw error
        }
        return script
    }

    @discardableResult
    private func writeCommand(destination: Destination, project: URL?, paths: [String], messageURL: URL,
                              item: URL, shellPath: String) throws -> URL? {
        guard destination.command != nil else { return nil }
        guard let project, let script = DeliveryText.script(destination: destination, projectPath: project.path,
            imagePaths: paths, messagePath: messageURL.path, shellPath: shellPath) else {
            throw DeliveryFailure("Choose a project folder before sending.")
        }
        // Re-check on the store executor immediately before writing the command.
        var directory: ObjCBool = false
        guard files.fileExists(atPath: project.path, isDirectory: &directory), directory.boolValue else {
            throw DeliveryFailure("The project folder no longer exists. Choose another folder in Review.")
        }
        // A terminal may ask for confirmation before reading the file. Never reuse an accepted URL.
        let scriptURL = item.appendingPathComponent("send-" + UUID().uuidString + ".command")
        try Data(script.utf8).write(to: scriptURL, options: .withoutOverwriting)
        do {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            try? files.removeItem(at: scriptURL)
            throw error
        }
        return scriptURL
    }

    /// Unpublish while holding the item lock until filesystem deletion completes. No item to
    /// unpublish when it is missing or the outbox is not a folder, as for a recovery copy while
    /// Outbox is a file. Any other lookup failure may hide a published copy, so it throws.
    @discardableResult
    func beginDiscard(_ id: UUID) throws -> Bool {
        var info = stat()
        if lstat(folder(for: id).path, &info) != 0, [ENOENT, ENOTDIR].contains(errno) { return false }
        try validateParents()
        guard let rootDescriptor = lockDirectory(root) else { throw DeliveryFailure("Couldn’t discard capture") }
        defer { close(rootDescriptor) }
        guard let descriptor = lockItem(id) else { throw DeliveryFailure("Couldn’t discard capture") }
        do {
            try files.moveItem(at: folder(for: id), to: discardedFolder(id))
            discarded[id] = descriptor
            return true
        } catch { close(descriptor); throw error }
    }

    func finishDiscard(_ id: UUID) throws {
        let folder = discardedFolder(id)
        let descriptor: Int32
        if let staged = discarded.removeValue(forKey: id) { descriptor = staged }
        else {
            // Clear may already have finished a failed discard.
            var info = stat()
            if lstat(folder.path, &info) != 0, errno == ENOENT { return }
            guard case .locked(let locked) = FolderLock.acquire(folder) else { throw DeliveryFailure("Couldn’t remove capture") }
            descriptor = locked
        }
        // Allow Clear and retention to retry the hidden folder even if deletion throws.
        defer { close(descriptor) }
        try remove(folder, descriptor: descriptor)
    }

    private func discardedFolder(_ id: UUID) -> URL {
        root.appendingPathComponent(".discarded-" + id.uuidString, isDirectory: true)
    }

    private func remove(_ item: URL, descriptor: Int32) throws {
        var locked = stat()
        var named = stat()
        guard fstat(descriptor, &locked) == 0, lstat(item.path, &named) == 0,
              locked.st_ino == named.st_ino, locked.st_dev == named.st_dev else {
            throw DeliveryFailure("The capture changed before it could be removed.")
        }
        try files.removeItem(at: item)
    }

    /// Retention is best effort on launch, Finish, Send and the hourly pass. Explicit Clear
    /// still reports prune errors. A capture Review holds stays, even past 24 hours.
    func pruneBeforeSend(now: Date = Date()) -> Bool { !prune(now: now).failed }

    /// Metadata only, so the app can forget a last capture that retention removed.
    func holds(_ id: UUID) -> Bool {
        var info = stat()
        return lstat(folder(for: id).path, &info) == 0
    }

    /// The Settings footer reads metadata only, with the same ownership/name policy as Clear.
    func hasClearableCaptures() -> Bool {
        guard (try? validateParents()) != nil, let rootDescriptor = lockDirectory(root) else { return false }
        defer { close(rootDescriptor) }
        guard let candidates = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return false }
        return candidates.contains { item in
            let name = item.lastPathComponent
            let id = name.hasPrefix(".discarded-") ? String(name.dropFirst(".discarded-".count)) : name
            guard let uuid = UUID(uuidString: id) else { return false }
            if held[uuid] != nil { return true } // Clear closes Review first.
            if exporting[uuid] != nil || discarded[uuid] != nil { return false } // Finishing here.
            switch FolderLock.acquire(item) {
            case .locked(let descriptor): close(descriptor); return true
            // Clear stays available to retry what it could not remove or another Pilcrow is using.
            case .busy, .failed: return true
            case .skipped: return false
            }
        }
    }

    /// Held captures are locked, so retention skips them. Clear runs after Review closes and
    /// lets go of any hold first. Clear also counts the captures another running Pilcrow is
    /// using, which it cannot remove.
    @discardableResult
    func prune(now: Date = Date(), clearAll: Bool = false) -> Leftovers {
        // An absent outbox is normal on first launch. Do not create it until Finish.
        var rootInfo = stat()
        if lstat(root.path, &rootInfo) != 0 { return Leftovers(failed: ![ENOENT, ENOTDIR].contains(errno)) }
        // A regular file at Outbox cannot contain captures. Recovery copies are cleared separately.
        if rootInfo.st_mode & S_IFMT == S_IFREG { return Leftovers() }
        guard (try? validateParents()) != nil, let rootDescriptor = lockDirectory(root) else { return Leftovers(failed: true) }
        defer { close(rootDescriptor) }
        if clearAll {
            for hold in held.values { if let descriptor = hold.descriptor { close(descriptor) } }
            held.removeAll()
        }
        guard let candidates = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return Leftovers(failed: true)
        }
        var left = Leftovers()
        for item in candidates {
            var info = stat()
            guard lstat(item.path, &info) == 0 else {
                if errno != ENOENT { left.failed = true }
                continue
            }
            let candidate = DeliveryText.RetentionCandidate(
                name: item.lastPathComponent, isDirectory: info.st_mode & S_IFMT == S_IFDIR,
                isSymlink: info.st_mode & S_IFMT == S_IFLNK, isOwnedByUser: info.st_uid == geteuid(),
                createdAt: FolderLock.created(info))
            let discardedID = item.lastPathComponent.hasPrefix(".discarded-")
                ? UUID(uuidString: String(item.lastPathComponent.dropFirst(".discarded-".count))) : nil
            guard DeliveryText.shouldRemove(candidate, now: now, clearAll: clearAll) ||
                    (discardedID != nil && candidate.isDirectory && !candidate.isSymlink && candidate.isOwnedByUser)
            else { continue }
            // Only UUID names and discarded folders get here.
            guard let id = discardedID ?? UUID(uuidString: item.lastPathComponent) else { continue }
            // This app's own export or discard in progress finishes on its own.
            if exporting[id] != nil || discarded[id] != nil { continue }
            let descriptor: Int32
            switch FolderLock.acquire(item) {
            case .locked(let locked): descriptor = locked
            case .busy: left.busy.insert(id); continue
            case .skipped: continue
            case .failed: left.failed = true; continue
            }
            defer { close(descriptor) }
            var locked = stat()
            var named = stat()
            // Same lock + identity check as temporary export cleanup. Reject
            // symlinks and replacements.
            guard fstat(descriptor, &locked) == 0, lstat(item.path, &named) == 0,
                  locked.st_ino == named.st_ino, locked.st_dev == named.st_dev,
                  named.st_mode & S_IFMT == S_IFDIR, named.st_uid == geteuid() else { continue }
            do { try files.removeItem(at: item) } catch { left.failed = true }
        }
        return left
    }

    private func prepareRoot() throws {
        // Application Support may already be shared with other apps. Only the
        // Pilcrow and Outbox parents are made private; never chmod Library itself.
        let parent = root.deletingLastPathComponent()
        let support = parent.deletingLastPathComponent()
        try ensureDirectory(support, makePrivate: false)
        try ensureDirectory(parent, makePrivate: true)
        try ensureDirectory(root, makePrivate: true)
    }

    private func validateParents() throws {
        for url in [root.deletingLastPathComponent().deletingLastPathComponent(), root.deletingLastPathComponent()] {
            guard let descriptor = ownedDirectory(url) else { throw DeliveryFailure("The outbox parent is not a user-owned directory.") }
            close(descriptor)
        }
    }

    private func ensureDirectory(_ url: URL, makePrivate: Bool) throws {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw DeliveryFailure("Couldn’t inspect an outbox folder.") }
            try files.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        guard let descriptor = ownedDirectory(url) else { throw DeliveryFailure("The outbox folder is not a user-owned directory.") }
        defer { close(descriptor) }
        if makePrivate && fchmod(descriptor, 0o700) != 0 { throw DeliveryFailure("Couldn’t make the outbox private.") }
    }

    private func ownedDirectory(_ url: URL) -> Int32? {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid() else { close(descriptor); return nil }
        return descriptor
    }

    private func lockDirectory(_ url: URL) -> Int32? {
        guard let descriptor = ownedDirectory(url) else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return nil }
        return descriptor
    }
}
