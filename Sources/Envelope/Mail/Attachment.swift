import Darwin
import Foundation

public enum AttachmentError: LocalizedError, Equatable {
    case notFound, notDownloaded, unreadable, tooLarge

    public var errorDescription: String? {
        switch self {
        case .notFound: return "No such attachment in this message. List its parts again."
        case .notDownloaded: return "Attachment not downloaded or unavailable locally. Open it in Mail first."
        case .unreadable: return "Cannot safely read or decode this attachment."
        case .tooLarge: return "Attachment exceeds the allowed size."
        }
    }
}

extension Content.Attachment {
    /// Mail stores detached parts under a sibling of the Messages directory.
    /// The MIME filename is untrusted. Never search another message, part or mailbox.
    func readFile(beside message: URL, id: Message.Identifier, maximumBytes: Int) throws -> Data {
        guard let filename, !filename.isEmpty, filename != ".", filename != "..",
            !filename.contains("/"), !filename.contains("\0"),
            message.deletingLastPathComponent().lastPathComponent == "Messages"
        else { throw AttachmentError.unreadable }
        let root = message.deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Attachments").appendingPathComponent(String(id.rowID))
            .appendingPathComponent(partID).appendingPathComponent(filename)
        // Reject links in every component during the open, including a replacement after validation.
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else {
            throw errno == ENOENT ? AttachmentError.notDownloaded : AttachmentError.unreadable
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw AttachmentError.unreadable }
        guard info.st_size <= maximumBytes else { throw AttachmentError.tooLarge }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, maximumBytes + 1 - data.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            guard data.count <= maximumBytes else { throw AttachmentError.tooLarge }
        }
        guard data.count == info.st_size else { throw AttachmentError.unreadable }
        return data
    }
}
