// Standalone executable to exercise protocol framing without opening a socket.
// swiftc -DREVIEW_QA Sources/WeixunReview/PhoneLAN.swift Tests/PhoneLANChecks.swift -o /tmp/PhoneLANChecks
import Foundation

@main struct PhoneLANChecks {
    static func main() throws {
        let t = ContinuousClock.now
        var ticket = PhoneTicket(token: "sample", pin: "012345", now: t)
        for _ in 0..<6 {
            precondition(ticket.consume(token: "other", pin: "012345", now:t) == 401)
        }
        precondition(ticket.consume(token: "sample", pin: "012345", now:t.advanced(by:.seconds(179))) == 200)
        precondition(ticket.consume(token: "sample", pin: "012345", now:t) == 401)
        var expired = PhoneTicket(token:"t",pin:"123456",now:t)
        precondition(expired.consume(token:"t",pin:"123456",now:t.advanced(by:.seconds(180))) == 410)
        var locked = PhoneTicket(token:"t",pin:"123456",now:t)
        for i in 1...5 {
            precondition(locked.consume(token:"t",pin:"000000",now:t) == (i == 5 ? 429:401))
        }
        precondition(locked.consume(token:"t",pin:"123456",now:t) == 429)
        print("PASS one-use QR, exact three-minute deadline, attempt limit and unknown token isolation")
        let ranges: [(String?, Range<Int64>?)] = [
            (nil, 0..<20), ("bytes=0-1", 0..<2), ("bytes=0-0", 0..<1), ("bytes=10-", 10..<20),
            ("bytes=19-19", 19..<20), ("bytes=-1", 19..<20), ("bytes=-99", 0..<20),
            ("bytes=5-9223372036854775807", 5..<20), ("bytes=2-1", nil), ("bytes=20-", nil),
            ("bytes=-", nil), ("bytes=-0", nil), ("bytes=0-1,2-3", nil), ("bytes=1-2-3", nil),
            ("bytes=+1-7", nil), ("bytes=1-999999999999999999999", nil), ("frames=0-2", nil)
        ]
        for (header, expected) in ranges {
            precondition(PhoneRequest.interval(header, size: 20) == expected, "range \(String(describing: header))")
        }
        precondition(PhoneRequest.interval(nil, size: 0) == nil)

        let host = "127.0.0.1:65432", json = Data(#"{"text":"试验帧"}"#.utf8)
        let head = "POST /action HTTP/1.1\r\nHost: \(host)\r\nOrigin: https://\(host)\r\nContent-Type: application/json; charset=UTF-8\r\nContent-Length: \(json.count)\r\n"
        let complete = Data((head + "\r\n").utf8) + json
        for index in 0..<complete.count {
            let partial = try PhoneRequest.parse(complete.prefix(index), authority: host)
            precondition(partial == nil)
        }
        let request = try PhoneRequest.parse(complete, authority: host)
        precondition(request?.path == "/action" && request?.body == json)
        let probe = try PhoneRequest.parse(Data("HEAD /movie HTTP/1.1\r\nHost: \(host)\r\nRange: bytes=0-1\r\n\r\n".utf8), authority: host)
        precondition(probe?.method == "HEAD" && probe?.headers["range"] == "bytes=0-1")

        let invalid = [
            head.replacingOccurrences(of: "Host: \(host)", with: "Host: elsewhere.local"),
            head.replacingOccurrences(of: "https:", with: "http:"),
            head.replacingOccurrences(of: "Origin: https://\(host)\r\n", with: ""),
            head.replacingOccurrences(of: "application/json", with: "text/plain"),
            head.replacingOccurrences(of: "Content-Length: \(json.count)", with: "Content-Length: -1"),
            head.replacingOccurrences(of: "Content-Length: \(json.count)", with: "Content-Length: \(PhoneRequest.maxBody + 1)"),
            head + "Host: \(host)\r\n", head + "Transfer-Encoding: chunked\r\n",
            head + "Content-Length: \(json.count)\r\n", head + "Long: " + String(repeating: "a", count: PhoneRequest.maxHeader)
        ]
        for bad in invalid {
            do {
                _ = try PhoneRequest.parse(Data((bad + "\r\n").utf8) + json, authority: host)
                preconditionFailure("Accepted invalid header")
            } catch is PhoneRequest.Failure {}
        }
        do {
            _ = try PhoneRequest.parse(complete + complete, authority: host)
            preconditionFailure("Accepted pipelined request")
        } catch is PhoneRequest.Failure {}
        print("PASS mobile media ranges, split request bodies, host and origin checks, JSON framing and size limits")
    }
}
