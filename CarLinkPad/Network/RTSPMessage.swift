import Foundation

struct RTSPRequest {
    var method: String
    var path: String
    var version: String
    var headers: [String: String]   // lower-cased names
    var body: Data
}

struct RTSPResponse {
    var status: Int
    var contentType: String?
    var body = Data()
    var headers: [(String, String)] = []

    init(_ status: Int, contentType: String? = nil, body: Data = Data()) {
        self.status = status
        self.contentType = contentType
        self.body = body
    }

    private static let reasons = [200: "OK", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed",
                                  453: "Not Enough Bandwidth", 455: "Method Not Valid in This State",
                                  461: "Unsupported Transport", 470: "Connection Authorization Required",
                                  500: "Internal Server Error", 501: "Not Implemented"]

    func encoded(version: String, cseq: String?) -> Data {
        var head = "\(version) \(status) \(RTSPResponse.reasons[status] ?? "Error")\r\n"
        if let cseq = cseq { head += "CSeq: \(cseq)\r\n" }
        head += "Server: CarLinkPad/1.0\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        if let type = contentType { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(body.count)\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// Incremental parser for the RTSP/HTTP-style messages on the control socket.
final class RTSPParser {
    enum ParseError: Error { case malformed, tooLarge }
    private static let maxHeader = 16 << 10, maxBody = 1 << 20
    private var buffer = Data()
    var isEmpty: Bool { return buffer.isEmpty }

    func append(_ data: Data) { buffer.append(data) }

    func next() throws -> RTSPRequest? {
        guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > RTSPParser.maxHeader { throw ParseError.tooLarge }
            return nil
        }
        guard split.lowerBound - buffer.startIndex <= RTSPParser.maxHeader else { throw ParseError.tooLarge }
        guard let head = String(data: buffer[..<split.lowerBound], encoding: .utf8) else { throw ParseError.malformed }
        var lines = head.components(separatedBy: "\r\n")
        let request = lines.removeFirst().components(separatedBy: " ")
        guard request.count == 3, request[2].hasPrefix("RTSP/") || request[2].hasPrefix("HTTP/") else { throw ParseError.malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw ParseError.malformed }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[line[..<colon].lowercased()] = value
        }
        var length = 0
        if let text = headers["content-length"] {
            guard let n = Int(text), n >= 0 else { throw ParseError.malformed }
            guard n <= RTSPParser.maxBody else { throw ParseError.tooLarge }
            length = n
        }
        guard buffer.endIndex - split.upperBound >= length else { return nil }
        let body = Data(buffer[split.upperBound..<(split.upperBound + length)])
        buffer = Data(buffer[(split.upperBound + length)...])
        // "rtsp://host/info" and "/info" both become "/info".
        var path = request[1]
        if let scheme = path.range(of: "://") {
            let rest = path[scheme.upperBound...]
            path = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "/"
        }
        return RTSPRequest(method: request[0].uppercased(), path: path, version: request[2], headers: headers, body: body)
    }
}
