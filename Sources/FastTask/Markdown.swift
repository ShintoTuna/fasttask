import Foundation

enum Pane: String, CaseIterable {
    case tasks, dump

    var label: String { self == .tasks ? "Tasks" : "Dump" }
    var draftHint: String { self == .tasks ? "Add a task…" : "Capture a thought…" }
}

struct Entry: Equatable {
    var id = UUID()
    var text: String
    var completed = false
    var completedAt: String?
    var captured: String?
    var conflict = false

    var lines: [String] { text.components(separatedBy: "\n") }
    var title: String { lines[0] }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter
    }()

    static func timestamp(_ date: Date) -> String {
        timestampFormatter.string(from: date)
    }

    var captureDate: Date? { captured.flatMap { Self.timestampFormatter.date(from: $0) } }

    func matches(_ other: Entry) -> Bool {
        text == other.text && completed == other.completed
            && completedAt == other.completedAt && captured == other.captured && conflict == other.conflict
    }
}

struct Markdown {
    private struct Block {
        var entry: Entry
        var original: Entry?
        var raw: [String]

        func lines(in pane: Pane) -> [String] {
            guard original?.matches(entry) != true else { return raw }
            let title = (entry.conflict ? "**Conflict copy** — " : "") + entry.title
            let marker = pane == .dump ? "- " : (entry.completed ? "- [x] " : "- [ ] ")
            let indentation = String(repeating: " ", count: pane == .tasks ? 4 : 2)
            var lines = [marker + title]
            if original?.lines.dropFirst() == entry.lines.dropFirst() {
                var content = Array(raw.dropFirst())
                if original?.captured != nil, let index = content.lastIndex(where: { Markdown.captureTime(in: $0) != nil }) {
                    content.remove(at: index)
                }
                if original?.completedAt != nil, let index = content.lastIndex(where: { Markdown.completionTime(in: $0) != nil }) {
                    content.remove(at: index)
                }
                lines.append(contentsOf: content)
            } else {
                lines.append(contentsOf: entry.lines.dropFirst().map { indentation + $0 })
            }
            if let captured = entry.captured {
                lines.append(indentation + "_Captured " + captured + "_")
            }
            if let completedAt = entry.completedAt {
                lines.append(indentation + "<!-- FastTask completed: " + completedAt + " -->")
            }
            return lines
        }
    }

    private enum Piece {
        case literal(String)
        case block(Block)
    }

    private var pieces: [Piece] = []
    private let pane: Pane
    private let separator: String
    private let terminalNewline: Bool
    private let byteOrderMark: String

    private static let list = try! NSRegularExpression(pattern: #"^([-+*])(?:[ \t](.*)|$)"#)
    private static let checkbox = try! NSRegularExpression(pattern: #"^\[([ xX])\](?:[ \t](.*)|$)"#)
    private static let capture = try! NSRegularExpression(
        pattern: #"^_Captured (\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} [+-]\d{4})_$"#
    )
    private static let completion = try! NSRegularExpression(
        pattern: #"^<!-- FastTask completed: (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z) -->$"#
    )
    private static let fence = try! NSRegularExpression(pattern: #"^ {0,3}(`{3,}|~{3,})(.*)$"#)
    private static let conflictPrefix = "**Conflict copy** — "

    init(_ source: String = "", pane: Pane, previous: Markdown? = nil) {
        self.pane = pane
        byteOrderMark = source.hasPrefix("\u{FEFF}") ? "\u{FEFF}" : ""
        separator = source.contains("\r\n") ? "\r\n" : "\n"
        let normalized = source.dropFirst(byteOrderMark.count).replacingOccurrences(of: "\r\n", with: "\n")
        terminalNewline = normalized.isEmpty || normalized.hasSuffix("\n")
        var lines = normalized.isEmpty ? [] : normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") { lines.removeLast() }
        var index = 0
        var openFence: String?
        var inComment = false
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if openFence == nil && (inComment || trimmed.hasPrefix("<!--")) {
                inComment = !line.contains("-->")
                pieces.append(.literal(line))
                index += 1
                continue
            }
            if let parts = Self.groups(Self.fence, line) {
                if let current = openFence {
                    if parts[0].first == current.first, parts[0].count >= current.count,
                       parts[1].trimmingCharacters(in: .whitespaces).isEmpty {
                        openFence = nil
                    }
                } else {
                    openFence = parts[0]
                }
                pieces.append(.literal(line))
                index += 1
                continue
            }
            guard openFence == nil, let listParts = Self.groups(Self.list, line) else {
                pieces.append(.literal(line))
                index += 1
                continue
            }
            var title = listParts[1]
            var completed = false
            if pane == .tasks, let check = Self.groups(Self.checkbox, String(title.drop(while: { $0 == " " || $0 == "\t" }))) {
                title = check[1]
                completed = check[0] != " "
            }
            let conflict = title.hasPrefix(Self.conflictPrefix)
            if conflict { title.removeFirst(Self.conflictPrefix.count) }
            let start = index
            index += 1
            let indent = pane == .tasks ? 4 : 2
            while index < lines.count {
                let continuation = lines[index]
                if continuation.isEmpty {
                    let next = lines[index...].firstIndex { !$0.isEmpty }
                    guard let next, Self.isIndented(lines[next]) else { break }
                } else if !Self.isIndented(continuation) {
                    break
                }
                index += 1
            }
            var body = Array(lines[(start + 1)..<index])
            var captured: String?
            var completedAt: String?
            if pane == .dump, let offset = body.lastIndex(where: { Self.captureTime(in: $0) != nil }) {
                captured = Self.captureTime(in: body.remove(at: offset))
            }
            if completed, let offset = body.lastIndex(where: { Self.completionTime(in: $0) != nil }) {
                completedAt = Self.completionTime(in: body.remove(at: offset))
            }
            let description = body.map { continuation in
                let spaces = continuation.prefix { $0 == " " }.count
                let removed = continuation.hasPrefix("\t") ? 1 : (spaces >= indent ? indent : min(2, spaces))
                return String(continuation.dropFirst(removed))
            }
            let entry = Entry(
                text: ([title] + description).joined(separator: "\n"),
                completed: completed, completedAt: completedAt, captured: captured, conflict: conflict
            )
            pieces.append(.block(Block(entry: entry, original: entry, raw: Array(lines[start..<index]))))
        }
        if let previous { inheritIDs(from: previous.entries) }
    }

    private static func groups(_ pattern: NSRegularExpression, _ string: String) -> [String]? {
        let value = string as NSString
        guard let match = pattern.firstMatch(in: string, range: NSRange(location: 0, length: value.length)) else {
            return nil
        }
        return (1..<match.numberOfRanges).map {
            let range = match.range(at: $0)
            return range.location == NSNotFound ? "" : value.substring(with: range)
        }
    }

    private static func isIndented(_ value: String) -> Bool {
        value.hasPrefix("  ") || value.hasPrefix("\t")
    }

    private static func captureTime(in line: String) -> String? {
        groups(capture, line.trimmingCharacters(in: .whitespaces))?.first
    }

    private static func completionTime(in line: String) -> String? {
        groups(completion, line.trimmingCharacters(in: .whitespaces))?.first
    }

    private var indexedBlocks: [(Int, Block)] {
        pieces.enumerated().compactMap { index, piece in
            guard case let .block(block) = piece else { return nil }
            return (index, block)
        }
    }

    var entries: [Entry] { indexedBlocks.map { $0.1.entry } }

    var source: String {
        let lines = pieces.flatMap { piece in
            switch piece {
            case .literal(let line): return [line]
            case .block(let block): return block.lines(in: pane)
            }
        }
        return byteOrderMark + lines.joined(separator: separator)
            + (terminalNewline && !lines.isEmpty ? separator : "")
    }

    private mutating func inheritIDs(from previous: [Entry]) {
        let current = indexedBlocks
        var matches: [Int: Int] = [:]
        var used = Set<Int>()
        func match(_ old: Int, _ new: Int) {
            used.insert(old)
            matches[new] = old
        }

        // Match unchanged rows first. Match edited rows using unique content anchors.
        for (new, item) in current.enumerated() {
            if let old = previous.indices.first(where: { !used.contains($0) && previous[$0].matches(item.1.entry) }) {
                match(old, new)
            }
        }
        for predicate: (Entry, Entry) -> Bool in [
            { $0.captured != nil && $0.captured == $1.captured },
            { !$0.title.isEmpty && $0.title == $1.title && $0.conflict == $1.conflict },
            { $0.lines.count > 1 && $0.lines.dropFirst() == $1.lines.dropFirst() }
        ] {
            for new in current.indices where matches[new] == nil {
                let candidates = previous.indices.filter { !used.contains($0) && predicate(previous[$0], current[new].1.entry) }
                guard let old = candidates.first, candidates.count == 1 else { continue }
                let reverse = current.indices.filter { matches[$0] == nil && predicate(previous[old], current[$0].1.entry) }
                if reverse.count == 1 { match(old, new) }
            }
        }

        // A sole replacement between the same neighbors can be a hand-written title edit.
        let anchors = [(-1, -1)] + matches.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            + [(current.count, previous.count)]
        for (left, right) in zip(anchors, anchors.dropFirst())
        where right.0 - left.0 == 2 && right.1 - left.1 == 2 && !used.contains(left.1 + 1) {
            match(left.1 + 1, left.0 + 1)
        }
        for (new, old) in matches {
            let (index, original) = current[new]
            var block = original
            block.entry.id = previous[old].id
            pieces[index] = .block(block)
        }
    }

    func entry(_ id: UUID) -> Entry? { entries.first { $0.id == id } }

    mutating func update(_ entry: Entry) {
        guard let (index, existing) = indexedBlocks.first(where: { $0.1.entry.id == entry.id }) else { return }
        var block = existing
        block.entry = entry
        pieces[index] = .block(block)
    }

    mutating func remove(_ id: UUID) -> Entry? {
        guard let (index, block) = indexedBlocks.first(where: { $0.1.entry.id == id }) else { return nil }
        pieces.remove(at: index)
        return block.entry
    }

    mutating func insert(_ entry: Entry, before: UUID? = nil, after: UUID? = nil) {
        let blocks = indexedBlocks
        let index: Int
        if let before, let match = blocks.first(where: { $0.1.entry.id == before }) {
            index = match.0
        } else if let after, let match = blocks.first(where: { $0.1.entry.id == after }) {
            index = match.0 + 1
        } else if let first = blocks.first(where: { $0.1.entry.completed == entry.completed }) {
            index = first.0
        } else if !entry.completed, let first = blocks.first {
            index = first.0
        } else if let last = blocks.last {
            index = last.0 + 1
        } else {
            index = pieces.count
        }
        pieces.insert(.block(Block(entry: entry, original: nil, raw: [])), at: index)
    }

    // Rotate only the group's block slots, retaining raw Markdown and unrelated pieces.
    mutating func reorder(_ id: UUID, before next: UUID?) -> Bool {
        guard let entry = entry(id) else { return false }
        let group = indexedBlocks.filter { $0.1.entry.completed == entry.completed }
        guard let start = group.firstIndex(where: { $0.1.entry.id == id }) else { return false }
        var order = group
        let moving = order.remove(at: start)
        let end: Int
        if let next {
            guard let index = order.firstIndex(where: { $0.1.entry.id == next }) else { return false }
            end = index
        } else {
            end = order.count
        }
        guard start != end else { return false }
        order.insert(moving, at: end)
        for (slot, block) in zip(group, order) { pieces[slot.0] = .block(block.1) }
        return true
    }

    mutating func move(_ id: UUID, by offset: Int) {
        let blocks = indexedBlocks
        guard let position = blocks.firstIndex(where: { $0.1.entry.id == id }) else { return }
        let group = blocks.filter { $0.1.entry.completed == blocks[position].1.entry.completed }
        guard let start = group.firstIndex(where: { $0.1.entry.id == id }),
              group.indices.contains(start + offset) else { return }
        pieces.swapAt(group[start].0, group[start + offset].0)
    }
}
