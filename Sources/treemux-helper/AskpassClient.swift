//
//  AskpassClient.swift
//  treemux-helper
//
//  Implements `treemux-helper __internal askpass <prompt...>`, invoked by
//  OpenSSH via `SSH_ASKPASS` + `SSH_ASKPASS_REQUIRE=force`. Connects to the
//  running GUI's `SSHAskpassBroker` over a 0600 Unix socket, authenticates
//  with the per-session token, and prints the user's response on stdout.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

enum AskpassClient {
    static func run(prompt: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        guard let sockPath = environment["TREEMUX_ASKPASS_SOCK"], !sockPath.isEmpty,
              let token = environment["TREEMUX_ASKPASS_TOKEN"], !token.isEmpty else {
            return 1
        }
        let hostHint = environment["TREEMUX_ASKPASS_HOST"]

        let (fd, _) = Platform.connectUnixSocket(path: sockPath)
        guard fd >= 0 else { return 1 }
        defer { Sys.close(fd) }

        let request = SSHAskpassRequest(token: token, prompt: prompt, hostHint: hostHint)
        guard var encoded = try? DaemonMessageCoding.encode(request) else { return 1 }
        encoded.append(0x0A) // newline-delimited JSON
        guard Platform.sendAll(fd, encoded) else { return 1 }

        // Wait up to 3 minutes for the user to respond to the GUI auth prompt.
        var responseData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remainingMs = Int32(max(100, min(5000, deadline.timeIntervalSinceNow * 1000)))
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return 1
            }
            if ready == 0 { continue }
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            responseData.append(contentsOf: buf[0..<n])
            if responseData.contains(0x0A) { break }
        }

        guard let lineEnd = responseData.firstIndex(of: 0x0A) ?? responseData.indices.last.map({ $0 + 1 }) else {
            return 1
        }
        let lineData = responseData.subdata(in: 0..<lineEnd)
        guard let response = try? DaemonMessageCoding.decode(SSHAskpassResponse.self, from: lineData),
              response.accepted,
              let value = response.value else {
            return 1
        }

        let output = Data((value + "\n").utf8)
        _ = output.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return 0 }
            return Sys.write(STDOUT_FILENO, base, raw.count)
        }
        return 0
    }
}
