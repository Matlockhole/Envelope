extension Content {
    /// Selects the body text and its media type.
    static func select(_ part: Part) -> (body: String, mediaType: String, flowedDeleteSpace: Bool?)? {
        guard !part.isAttachment, part.failure == nil else { return nil }
        if let text = part.text, ["text/plain", "text/html"].contains(part.mediaType) {
            let flowed = part.mediaType == "text/plain" && part.parameters["format"]?.lowercased() == "flowed"
            return (text, part.mediaType, flowed ? part.parameters["delsp"]?.lowercased() == "yes" : nil)
        }
        if part.mediaType == "multipart/related" {
            let root: Part?
            if let start = part.parameters["start"] {
                root = part.children.first { $0.header("content-id") == start }
            } else {
                root = part.children.first
            }
            return root.flatMap(select)
        }
        if part.mediaType == "multipart/alternative" {
            let candidates = part.children.compactMap(select)
            return candidates.last { $0.mediaType == "text/plain" } ?? candidates.last { $0.mediaType == "text/html" }
        }
        if part.mediaType == "multipart/signed" {
            return part.children.first.flatMap(select)
        }
        for child in part.children {
            if let body = select(child) { return body }
        }
        return nil
    }

    /// Returns the attachments of a part and the parts that it contains.
    static func attachmentParts(_ root: Part) -> [(attachment: Attachment, part: Part)] {
        var result: [(Attachment, Part)] = []
        func visit(_ part: Part, path: String) {
            if part.isAttachment || part.filename != nil || part.isStoredSeparately || part.mediaType == "text/calendar" {
                let attachment = Attachment(
                    partID: path.isEmpty ? "1" : path,
                    mediaType: part.mediaType,
                    filename: part.filename,
                    isStoredSeparately: part.isStoredSeparately
                )
                result.append((attachment, part))
            }
            // An attached message is one attachment, not a container of exposed files.
            guard !part.isAttachment else { return }
            for (index, child) in part.children.enumerated() {
                visit(child, path: path.isEmpty ? "\(index + 1)" : "\(path).\(index + 1)")
            }
        }
        visit(root, path: "")
        return result
    }

    /// Returns the failure that best explains a missing body.
    ///
    /// Encrypted and partial content take precedence over other failures.
    /// Failures inside attachments do not explain a missing body.
    static func failure(in part: Part) -> Failure? {
        var failures: [Failure] = []
        func collect(_ part: Part) {
            guard !part.isAttachment else { return }
            if let failure = part.failure { failures.append(failure) }
            part.children.forEach(collect)
        }
        collect(part)
        return failures.first { $0 == .encrypted } ?? failures.first { $0 == .partial } ?? failures.first
    }
}
