/// Optional columns on newer Mail stores. Do not select or join missing columns.
/// Unknown states project as NULL, so even a filter for false excludes unknown values.
struct MetadataColumns {
    private var hasNames = false
    private var hasFlags = false
    private var hasFlagged = false
    private var hasPosition = false
    private(set) var hasRecipients = false
    private(set) var hasHeader = false

    init() {}

    init(database: Database) throws {
        func columns(_ table: String) throws -> Set<String> {
            Set(try database.query("PRAGMA table_info(\(table))") { $0.text(1) ?? "" })
        }
        let messages = try columns("messages")
        let recipients = try columns("recipients")
        hasRecipients = recipients.isSuperset(of: ["message", "address", "type"])
        hasPosition = recipients.contains("position")
        hasNames = try columns("addresses").contains("comment")
        hasFlags = messages.contains("flags")
        hasFlagged = messages.contains("flagged")
        hasHeader =
            try messages.contains("global_message_id")
            && columns("message_global_data").contains("message_id_header")
    }

    /// An unsupported filter must not silently produce a plausible empty mailbox.
    func requireSupport(for request: Message.FetchRequest) throws {
        if request.recipient != nil && !hasRecipients { throw MailError.unsupportedSchema }
        if request.isFlagged != nil && !hasFlagged && !hasFlags { throw MailError.unsupportedSchema }
        if !hasFlags && (request.flagIndex != nil || request.isReplied != nil || request.isForwarded != nil || request.isJunk != nil) {
            throw MailError.unsupportedSchema
        }
    }

    func name(_ alias: String) -> String { hasNames ? "\(alias).comment" : "NULL" }

    private func bit(_ position: Int) -> String {
        hasFlags ? "((m.flags >> \(position)) & 1)" : "NULL"
    }

    var flagged: String { hasFlagged ? "coalesce(m.flagged, \(bit(4)))" : bit(4) }
    var replied: String { bit(2) }
    var forwarded: String { bit(8) }
    var junk: String { bit(24) }

    // Mail can retain color bits on an unflagged message. The flag_color column
    // is not the seven-color scripting index on modern stores.
    var color: String {
        hasFlags ? "(CASE WHEN \(flagged) = 1 THEN ((m.flags >> 39) & 7) END)" : "NULL"
    }

    var projection: String {
        [name("a"), flagged, color, replied, forwarded, junk, hasHeader ? "g.message_id_header" : "NULL"]
            .joined(separator: ", ")
    }

    /// Load the whole returned page in one query after applying the cursor and limit.
    /// Joining recipients into the main query would multiply records and break pagination.
    func fillRecipients(in messages: inout [Message], database: Database) throws {
        let bindings = messages.map { Database.Binding.integer($0.id.rowID) }
        let slots = Array(repeating: "?", count: bindings.count).joined(separator: ",")
        let sql = """
            SELECT r.message, r.type, a.address, \(name("a"))
            FROM recipients r JOIN addresses a ON a.ROWID = r.address
            WHERE r.type IN (0, 1) AND r.message IN (\(slots))
            ORDER BY r.message, r.type, \(hasPosition ? "r.position" : "r.address")
            """
        var to: [Int64: [Message.Recipient]] = [:]
        var cc: [Int64: [Message.Recipient]] = [:]
        try database.query(sql, bindings) { row in
            guard let id = row.integer(0), let address = row.text(2) else { return }
            let recipient = Message.Recipient(address: address, name: row.text(3))
            if row.integer(1) == 0 {
                to[id, default: []].append(recipient)
            } else {
                cc[id, default: []].append(recipient)
            }
        }
        for index in messages.indices {
            let id = messages[index].id.rowID
            messages[index].to = to[id] ?? []
            messages[index].cc = cc[id] ?? []
        }
    }
}
