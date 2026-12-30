import Foundation

/// A device that asks to share this one's sign-ins.
struct JoinRequest: Identifiable, Equatable {
    let id: String
    /// What Tailscale calls it, so it can't pass for another.
    let machine: String
    var seenAt: Date
}

/// How a device gets the sharing key: with the one-time code a Mac shows, or once the user approves it there.
extension SignInSharing {
    enum JoinAnswer: Equatable {
        case key(SharingKey)
        case denied
        /// Nobody asked shares sign-ins.
        case nobody
    }

    struct JoinBody: Codable, Sendable {
        let token: String
        var code: String?
    }

    struct JoinKey: Codable, Sendable {
        let key: Data
    }

    private static let codeLasts: TimeInterval = 10 * 60

    // MARK: Asking

    /// Asks every host until one gives the key. Waits for as long as one of them has the user to ask.
    func ask(_ hosts: [String], code: String?) async -> JoinAnswer {
        guard let body = try? JSONEncoder().encode(JoinBody(token: Self.random(), code: code)) else { return .nobody }
        var asked = Set(hosts)
        var hasAsked = false
        var isDenied = false
        while !Task.isCancelled {
            let answers = await withTaskGroup(of: (String, MachineDirectory.Answer?).self) { group in
                for host in asked {
                    guard let request = MachineDirectory.request(host: host, path: MachineServer.joinPath, body: body, timeout: 4) else { continue }
                    group.addTask { [fetch] in (host, await fetch(request)) }
                }
                var answers: [(String, MachineDirectory.Answer?)] = []
                for await answer in group { answers.append(answer) }
                return answers
            }
            for (host, answer) in answers {
                switch answer?.status {
                case 200:
                    if let data = answer?.body, let key = (try? JSONDecoder().decode(JoinKey.self, from: data)).flatMap({ SharingKey(data: $0.key) }) {
                        return .key(key)
                    }
                    asked.remove(host)
                case 202: break
                case 409:
                    isDenied = true
                    asked.remove(host)
                // One that has the user to ask can be out of reach for a moment.
                case nil where hasAsked: break
                default: asked.remove(host)
                }
            }
            guard !asked.isEmpty else { return isDenied ? .denied : .nobody }
            hasAsked = true
            setWaiting()
            await pause(3)
        }
        return .nobody
    }

    // MARK: Answering

    /// Answers a device of the user's that asks for the key. Nil while this one shares nothing.
    func answerJoin(_ body: Data, from machine: String) -> (status: String, body: Data)? {
        guard isOn, let key else { return nil }
        guard let asked = try? JSONDecoder().decode(JoinBody.self, from: body), asked.token.count == 64 else { return ("400 Bad Request", Data()) }
        let reply = (status: "200 OK", body: (try? JSONEncoder().encode(JoinKey(key: key.data))) ?? Data())
        if let code, code.until > now(), asked.code == code.text {
            // Good for one device. The next one gets another.
            self.code = nil
            makeCode()
            return reply
        }
        if approved[asked.token] == machine { return reply }
        if denied.contains(asked.token) { return ("409 Conflict", Data()) }
        dropOldRequests()
        if let index = requests.firstIndex(where: { $0.id == asked.token }) {
            requests[index].seenAt = now()
        } else if requests.count < 5 {
            let request = JoinRequest(id: asked.token, machine: machine, seenAt: now())
            requests.append(request)
            didAsk(request)
        }
        return ("202 Accepted", Data())
    }

    func approve(_ request: JoinRequest) {
        approved[request.id] = request.machine
        requests.removeAll { $0.id == request.id }
    }

    func deny(_ request: JoinRequest) {
        denied.insert(request.id)
        requests.removeAll { $0.id == request.id }
    }

    /// Forgets the devices that stopped asking.
    func dropOldRequests() {
        let recent = requests.filter { now().timeIntervalSince($0.seenAt) < 20 }
        if recent != requests { requests = recent }
    }

    /// Puts a fresh code on screen when there is none or it is about to end.
    func makeCode() {
        guard isOn, code.map({ $0.until.timeIntervalSince(now()) < 60 }) ?? true else { return }
        code = (Self.random(), now().addingTimeInterval(Self.codeLasts))
    }

    private static func random() -> String { SharingKey().data.map { String(format: "%02x", $0) }.joined() }
}
