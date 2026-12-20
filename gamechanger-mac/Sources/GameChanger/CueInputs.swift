// Inputs for the cue list: MIDI (CoreMIDI: USB, network and Bluetooth MIDI
// devices, plus a virtual "Game Changer Cues" destination) and OSC over UDP.

import CoreMIDI
import Foundation
import Network
import GCCore

/// Listens to every MIDI source and to its own virtual destination, and
/// hands each complete MIDI 1.0 message (with the source's name) to `onMessage`
/// on the main thread.
final class MIDIInput {
    var onMessage: (([UInt8], String) -> Void)?
    var onSourcesChanged: (([String]) -> Void)?

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var virtualDest = MIDIEndpointRef()
    private var connected: [MIDIEndpointRef] = []
    private var decoders: [Int: UMPDecoder] = [:]   // per source, for SysEx reassembly
    private let lock = NSLock()
    static let virtualName = "Game Changer Cues"

    private(set) var running = false
    private(set) var error: String?

    func start() {
        guard !running else { return }
        var status = MIDIClientCreateWithBlock("Game Changer Editor" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async { self?.connectAll() }
            }
        }
        guard status == noErr else { error = "Couldn’t start MIDI (error \(status))."; return }

        status = MIDIInputPortCreateWithProtocol(client, "Cue input" as CFString, ._1_0, &port) { [weak self] list, srcRef in
            self?.receive(list, tag: Int(bitPattern: srcRef))
        }
        guard status == noErr else { error = "Couldn’t open a MIDI input (error \(status))."; return }

        // A virtual destination so a DAW or another app on this Mac can send
        // straight to us. Tag 0 marks it.
        status = MIDIDestinationCreateWithProtocol(client, Self.virtualName as CFString, ._1_0, &virtualDest) { [weak self] list, _ in
            self?.receive(list, tag: 0)
        }
        if status != noErr { error = "Couldn’t create the “\(Self.virtualName)” MIDI destination (error \(status))." }

        running = true
        connectAll()
    }

    func stop() {
        guard running else { return }
        for src in connected { MIDIPortDisconnectSource(port, src) }
        connected = []
        if virtualDest != 0 { MIDIEndpointDispose(virtualDest); virtualDest = 0 }
        MIDIPortDispose(port); port = 0
        MIDIClientDispose(client); client = 0
        running = false
        onSourcesChanged?([])
    }

    private func connectAll() {
        guard running else { return }
        for src in connected { MIDIPortDisconnectSource(port, src) }
        connected = []
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            // Don't listen to our own virtual endpoints.
            if Self.isOurs(src) { continue }
            let ref = UnsafeMutableRawPointer(bitPattern: connected.count + 1)
            if MIDIPortConnectSource(port, src, ref) == noErr {
                connected.append(src)
                names.append(Self.name(of: src))
            }
        }
        lock.lock(); decoders = [:]; lock.unlock()
        onSourcesChanged?(names)
    }

    private func sourceName(tag: Int) -> String {
        if tag == 0 { return Self.virtualName }
        let i = tag - 1
        return i >= 0 && i < connected.count ? Self.name(of: connected[i]) : "MIDI"
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>, tag: Int) {
        var messages: [[UInt8]] = []
        lock.lock()
        var decoder = decoders[tag] ?? UMPDecoder()
        for packet in list.unsafeSequence() {
            let n = Int(packet.pointee.wordCount)
            let words: [UInt32] = withUnsafeBytes(of: packet.pointee.words) { raw in
                Array(raw.bindMemory(to: UInt32.self).prefix(n))
            }
            messages += decoder.decode(words)
        }
        decoders[tag] = decoder
        lock.unlock()
        guard !messages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let name = self.sourceName(tag: tag)
            for m in messages { self.onMessage?(m, name) }
        }
    }

    static func name(of e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s) == noErr, let s {
            return s.takeRetainedValue() as String
        }
        return "MIDI source"
    }

    static func isOurs(_ e: MIDIEndpointRef) -> Bool {
        name(of: e).contains(virtualName)
    }
}

/// A UDP OSC server. Every datagram is parsed as an OSC packet.
final class OSCListener {
    var onMessage: ((OSCMessage, String) -> Void)?
    var onState: ((String?, Bool) -> Void)?    // (error, listening)

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private let queue = DispatchQueue(label: "osc")

    func start(port: UInt16) {
        stop()
        guard let p = NWEndpoint.Port(rawValue: port) else { onState?("Port \(port) isn’t valid.", false); return }
        do {
            let l = try NWListener(using: .udp, on: p)
            l.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    switch state {
                    case .ready: self?.onState?(nil, true)
                    case .failed(let e):
                        self?.onState?("Couldn’t listen on UDP port \(port): \(e.localizedDescription). Another app may be using it.", false)
                    case .cancelled: self?.onState?(nil, false)
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: queue)
            listener = l
        } catch {
            onState?("Couldn’t listen on UDP port \(port): \(error.localizedDescription)", false)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            self?.connections.forEach { $0.cancel() }
            self?.connections = []
        }
    }

    private func accept(_ c: NWConnection) {
        connections.append(c)
        let from: String
        if case .hostPort(let host, _) = c.endpoint { from = "\(host)" } else { from = "network" }
        c.stateUpdateHandler = { [weak self, weak c] state in
            if case .failed = state, let c { self?.drop(c) }
            if case .cancelled = state, let c { self?.drop(c) }
        }
        c.start(queue: queue)
        receive(on: c, from: from)
    }

    private func drop(_ c: NWConnection) {
        connections.removeAll { $0 === c }
    }

    private func receive(on c: NWConnection, from: String) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, !data.isEmpty {
                let msgs = OSC.parse(Array(data))
                DispatchQueue.main.async { msgs.forEach { self?.onMessage?($0, from) } }
            }
            if error == nil { self?.receive(on: c, from: from) }
        }
    }
}
