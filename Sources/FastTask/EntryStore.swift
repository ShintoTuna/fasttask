import Foundation

struct EntryPosition {
    var pane: Pane
    var entry: Entry
    var before: UUID?
    var after: UUID?
    var nextInGroup: UUID? = nil
}

final class EntryStore {
    let folder: URL
    private var documents: [Pane: Markdown] = [:]
    private var disk: [Pane: String] = [:]

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for pane in Pane.allCases {
            let url = url(for: pane)
            if !FileManager.default.fileExists(atPath: url.path) {
                do {
                    try Data().write(to: url, options: .withoutOverwriting)
                } catch CocoaError.fileWriteFileExists {
                    // Another writer created the file first.
                }
            }
        }
        try refresh()
    }

    private func url(for pane: Pane) -> URL {
        folder.appendingPathComponent(pane.rawValue + ".md")
    }

    private func read(_ url: URL) throws -> String {
        do {
            let data = try Data(contentsOf: url)
            guard let string = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSURLErrorKey: url])
            }
            // Foundation's UTF-8 decoder strips a leading byte-order mark.
            return data.starts(with: [0xEF, 0xBB, 0xBF]) ? "\u{FEFF}" + string : string
        } catch CocoaError.fileReadNoSuchFile {
            return ""
        }
    }

    @discardableResult
    func refresh() throws -> Bool {
        var next = disk
        for pane in Pane.allCases { next[pane] = try read(url(for: pane)) }
        guard next != disk else { return false }
        for pane in Pane.allCases where next[pane] != disk[pane] {
            documents[pane] = Markdown(next[pane]!, pane: pane, previous: documents[pane])
        }
        disk = next
        return true
    }

    func entries(in pane: Pane) -> [Entry] { documents[pane]?.entries ?? [] }
    func entry(_ id: UUID, in pane: Pane) -> Entry? { documents[pane]?.entry(id) }

    private struct ConcurrentWrite: LocalizedError {
        var errorDescription: String? { "A Markdown file changed during the save. Try again." }
    }

    private func change<Result>(_ edit: (inout [Pane: Markdown]) -> Result) throws -> Result {
        do {
            return try coordinatedChange(edit)
        } catch is ConcurrentWrite {
            return try coordinatedChange(edit)
        }
    }

    private func coordinatedChange<Result>(_ edit: (inout [Pane: Markdown]) -> Result) throws -> Result {
        let coordinator = NSFileCoordinator()
        var result: Swift.Result<Result, Error>!
        // The synchronous two-file write accessor gives promotion one coordinated transaction.
        var coordinationError: NSError?
        coordinator.coordinate(
            writingItemAt: url(for: .tasks), options: .forReplacing,
            writingItemAt: url(for: .dump), options: .forReplacing,
            error: &coordinationError
        ) { tasksURL, dumpURL in
            result = Swift.Result {
                let urls = [Pane.tasks: tasksURL, .dump: dumpURL]
                var originals: [Pane: String] = [:]
                var current = documents
                for pane in Pane.allCases {
                    let source = try read(urls[pane]!)
                    originals[pane] = source
                    if source != disk[pane] {
                        current[pane] = Markdown(source, pane: pane, previous: current[pane])
                    }
                }
                var updated = current
                let value = edit(&updated)
                var output = originals
                for pane in Pane.allCases where updated[pane]!.source != current[pane]!.source {
                    output[pane] = updated[pane]!.source
                }
                for pane in Pane.allCases where try read(urls[pane]!) != originals[pane] {
                    throw ConcurrentWrite()
                }

                // Add the destination first so an interrupted transfer retains the entry.
                let order: [Pane] = updated[.dump]!.entries.count > current[.dump]!.entries.count
                    ? [.dump, .tasks] : [.tasks, .dump]
                var written: [Pane] = []
                do {
                    for pane in order where output[pane] != originals[pane] {
                        guard try read(urls[pane]!) == originals[pane] else { throw ConcurrentWrite() }
                        try Data(output[pane]!.utf8).write(to: urls[pane]!, options: .atomic)
                        written.append(pane)
                    }
                } catch {
                    for pane in written {
                        // Retry only after a clean rollback. A third-party edit takes precedence.
                        guard (try? read(urls[pane]!)) == output[pane] else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        try Data(originals[pane]!.utf8).write(to: urls[pane]!, options: .atomic)
                    }
                    throw error
                }
                for pane in Pane.allCases {
                    documents[pane] = output[pane] == originals[pane] ? current[pane]
                        : Markdown(output[pane]!, pane: pane, previous: updated[pane])
                }
                disk = output
                return value
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    @discardableResult
    func add(_ text: String, in pane: Pane, now: Date = Date()) throws -> UUID {
        let entry = Entry(text: text, captured: pane == .dump ? Entry.timestamp(now) : nil)
        try change { $0[pane]!.insert(entry) }
        return entry.id
    }

    func edit(_ base: Entry, text: String, in pane: Pane) throws -> Entry {
        try change { documents in
            var document = documents[pane]!
            defer { documents[pane] = document }
            if let latest = document.entry(base.id) {
                if let merged = Self.merge(base: base.text, local: text, disk: latest.text) {
                    var edited = latest
                    edited.text = merged
                    document.update(edited)
                    return edited
                }
                var copy = latest
                copy.id = UUID()
                copy.text = text
                copy.conflict = true
                document.insert(copy, after: latest.id)
                return copy
            }
            // The source was removed or could not be matched after an external rewrite.
            var copy = base
            copy.id = UUID()
            copy.text = text
            copy.conflict = true
            document.insert(copy)
            return copy
        }
    }

    func move(_ id: UUID, by offset: Int, in pane: Pane) throws {
        try change { $0[pane]!.move(id, by: offset) }
    }

    func move(_ id: UUID, from source: Pane, to destination: Pane, before next: UUID?,
              now: Date = Date()) throws -> EntryPosition? {
        try change { documents in
            guard let original = Self.position(id, pane: source, documents: documents) else { return nil }
            if source == destination {
                return documents[source]!.reorder(id, before: next) ? original : nil
            }
            if let next, documents[destination]!.entry(next)?.completed != false { return nil }
            let last = documents[destination]!.entries.last { !$0.completed }
            var entry = original.entry
            entry.completed = false
            entry.completedAt = nil
            entry.captured = destination == .dump ? Entry.timestamp(now) : nil
            _ = documents[source]!.remove(id)
            documents[destination]!.insert(entry, before: next, after: last?.id)
            return original
        }
    }

    func transition(_ id: UUID, in pane: Pane, delete: Bool = false, now: Date = Date()) throws -> EntryPosition? {
        try change { documents in
            guard let original = Self.position(id, pane: pane, documents: documents) else { return nil }
            _ = documents[pane]!.remove(id)
            if !delete {
                var entry = original.entry
                if pane == .tasks {
                    entry.completed.toggle()
                    entry.completedAt = entry.completed ? now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) : nil
                    documents[.tasks]!.insert(entry)
                } else {
                    entry.captured = nil
                    documents[.tasks]!.insert(entry)
                }
            }
            return original
        }
    }

    @discardableResult
    func restore(_ position: EntryPosition, removing id: UUID?) throws -> EntryPosition? {
        try change { documents in
            var inverse: EntryPosition?
            var entry = position.entry
            if let id {
                for pane in Pane.allCases {
                    guard let prior = Self.position(id, pane: pane, documents: documents) else { continue }
                    inverse = prior
                    if pane == position.pane, prior.entry.completed == entry.completed {
                        _ = documents[pane]!.reorder(id, before: position.nextInGroup)
                        return prior
                    }
                    if let current = documents[pane]!.remove(id) {
                        entry.text = current.text
                        entry.conflict = current.conflict
                    }
                }
            }
            if id != nil && inverse == nil { return nil }
            if documents[position.pane]!.entry(entry.id) == nil {
                documents[position.pane]!.insert(entry, before: position.before, after: position.after)
            }
            return inverse
        }
    }

    private static func position(_ id: UUID, pane: Pane, documents: [Pane: Markdown]) -> EntryPosition? {
        let entries = documents[pane]!.entries
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return EntryPosition(
            pane: pane, entry: entries[index],
            before: entries.dropFirst(index + 1).first?.id,
            after: index > 0 ? entries[index - 1].id : nil,
            nextInGroup: entries.dropFirst(index + 1).first { $0.completed == entries[index].completed }?.id
        )
    }

    private struct LineEdit {
        let range: Range<Int>
        let replacement: [String]

        func overlaps(_ other: LineEdit) -> Bool {
            if range.isEmpty && other.range.isEmpty { return range.lowerBound == other.range.lowerBound }
            if range.isEmpty { return other.range.contains(range.lowerBound) && range.lowerBound != other.range.lowerBound }
            if other.range.isEmpty { return other.overlaps(self) }
            return range.overlaps(other.range)
        }
    }

    private static func edits(from original: [String], to changed: [String]) -> [LineEdit] {
        let diff = changed.difference(from: original)
        let removals = Set(diff.removals.compactMap { change -> Int? in
            guard case let .remove(offset, _, _) = change else { return nil }
            return offset
        })
        let insertions = Set(diff.insertions.compactMap { change -> Int? in
            guard case let .insert(offset, _, _) = change else { return nil }
            return offset
        })
        let anchors = [(-1, -1)] + Array(zip(
            original.indices.filter { !removals.contains($0) },
            changed.indices.filter { !insertions.contains($0) }
        )) + [(original.count, changed.count)]
        return zip(anchors, anchors.dropFirst()).compactMap { left, right in
            let range = (left.0 + 1)..<right.0
            let replacement = Array(changed[(left.1 + 1)..<right.1])
            guard !range.isEmpty || !replacement.isEmpty else { return nil }
            return LineEdit(range: range, replacement: replacement)
        }
    }

    private static func merge(base: String, local: String, disk: String) -> String? {
        if disk == base || disk == local { return local }
        if local == base { return disk }
        let baseLines = base.components(separatedBy: "\n")
        let localLines = local.components(separatedBy: "\n")
        let diskLines = disk.components(separatedBy: "\n")
        let title: String
        if localLines[0] == baseLines[0] || localLines[0] == diskLines[0] {
            title = diskLines[0]
        } else if diskLines[0] == baseLines[0] {
            title = localLines[0]
        } else {
            return nil
        }
        var body = Array(baseLines.dropFirst())
        var changes = edits(from: body, to: Array(diskLines.dropFirst()))
        for edit in edits(from: body, to: Array(localLines.dropFirst())) {
            if changes.contains(where: { $0.range == edit.range && $0.replacement == edit.replacement }) { continue }
            if changes.contains(where: { $0.overlaps(edit) }) { return nil }
            changes.append(edit)
        }
        for edit in changes.sorted(by: {
            ($0.range.lowerBound, $0.range.count) > ($1.range.lowerBound, $1.range.count)
        }) {
            body.replaceSubrange(edit.range, with: edit.replacement)
        }
        return ([title] + body).joined(separator: "\n")
    }
}

struct Drafts {
    let defaults: UserDefaults

    subscript(pane: Pane) -> String {
        get { defaults.string(forKey: "draft." + pane.rawValue) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: "draft." + pane.rawValue) }
    }
}
