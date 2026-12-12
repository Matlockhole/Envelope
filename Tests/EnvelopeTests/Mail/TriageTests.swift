import Foundation
import Testing

@testable import Envelope

extension MailTests {
    @Suite
    struct TriageTests {
        @Test("Search finds display names and To/Cc without counting duplicate matches or exposing Bcc")
        func recipients() throws {
            let fixture = try MailStore()
            try fixture.execute(
                """
                ALTER TABLE addresses ADD COLUMN comment TEXT;
                UPDATE addresses SET comment = 'Zoë Example' WHERE ROWID = 1;
                INSERT INTO addresses VALUES (3,'hidden@example.com',NULL);
                CREATE TABLE recipients(message INTEGER, address INTEGER, type INTEGER, position INTEGER);
                INSERT INTO recipients VALUES (1,1,0,1),(1,2,0,0),(1,2,1,0),(1,3,2,0),(2,2,1,0);
                ALTER TABLE messages ADD COLUMN global_message_id INTEGER;
                CREATE TABLE message_global_data(message_id_header TEXT);
                INSERT INTO message_global_data VALUES ('<real@example.com>');
                UPDATE messages SET global_message_id=1, message_id='12345' WHERE ROWID=1;
                """
            )
            let db = try Database(root: fixture.root)
            var request = Message.FetchRequest(sender: "ZOË", limit: 1)
            request.recipient = "bob@"
            let first = try db.search(request)
            #expect(first.records.map(\.id.rowID) == [2])
            #expect(first.indexedMessageCount == 3)
            request.cursor = try #require(first.nextCursor)
            let second = try db.search(request)
            #expect(second.nextCursor == nil)
            let message = try #require(second.records.first)
            #expect(message.to?.map(\.address) == ["bob@example.com", "alice@example.com"])
            #expect(message.cc?.map(\.address) == ["bob@example.com"])
            #expect(message.messageIDHeader == "real@example.com")
            #expect(message.senderName == "Zoë Example")
            request.cursor = nil
            request.recipient = "hidden@"
            #expect(try db.fetch(request).isEmpty)
            request.recipient = "zoë"
            #expect(try db.fetch(request).map(\.id.rowID) == [1])
        }

        @Test("Flag colors are encoded in flags, only while flagged")
        func flags() throws {
            let fixture = try MailStore()
            try fixture.execute(
                """
                ALTER TABLE messages ADD COLUMN flags INTEGER;
                ALTER TABLE messages ADD COLUMN flag_color INTEGER;
                UPDATE messages SET flags = 6 << 39, flag_color = 1;
                """
            )
            let db = try Database(root: fixture.root)
            for color in 0 ... 6 {
                try fixture.execute("UPDATE messages SET flags = (\(color) << 39) | 16 | 4 | 256 | (1 << 24) WHERE ROWID = 1")
                var request = Message.FetchRequest()
                request.flagIndex = color
                let matches = try db.fetch(request)
                #expect(matches.map(\.id.rowID) == [1])
                request.isFlagged = true
                request.isReplied = true
                request.isJunk = true
                request.isForwarded = true
                #expect(try db.fetch(request).first?.flagIndex == color)
                request.isFlagged = false
                #expect(try db.fetch(request).isEmpty)
            }
            #expect(try db.fetch(.init()).first?.flagIndex == nil)
        }

        @Test("Older indexes keep unknown states and unavailable recipients distinct from false or empty")
        func legacy() throws {
            let fixture = try MailStore()
            let db = try Database(root: fixture.root)
            let message = try #require(db.fetch(.init()).first)
            #expect(message.isFlagged == nil)
            #expect(message.to == nil)
            #expect(message.messageIDHeader == "three@example.com")
            var request = Message.FetchRequest()
            request.isFlagged = false
            #expect(throws: MailError.unsupportedSchema) { try db.fetch(request) }
            request.isFlagged = nil
            request.recipient = "example"
            #expect(throws: MailError.unsupportedSchema) { try db.search(request) }
            request.recipient = nil
            request.isReplied = true
            #expect(throws: MailError.unsupportedSchema) { try db.fetch(request) }
            request.isReplied = nil
            request.flagIndex = 0
            #expect(throws: MailError.unsupportedSchema) { try db.fetch(request) }
        }

        @Test("An index with just the flagged column supports flag state but not color")
        func flaggedWithoutFlags() throws {
            let fixture = try MailStore()
            try fixture.execute("ALTER TABLE messages ADD COLUMN flagged INTEGER; UPDATE messages SET flagged = 1 WHERE ROWID = 1;")
            let db = try Database(root: fixture.root)
            var request = Message.FetchRequest()
            request.isFlagged = true
            #expect(try db.fetch(request).map(\.id.rowID) == [1])
            request.isFlagged = false
            #expect(try db.fetch(request).isEmpty)
            request.flagIndex = 2
            #expect(throws: MailError.unsupportedSchema) { try db.fetch(request) }
        }
    }
}
