import Foundation
import UIKit
import SwiftSignalKit
import MyakoGramWebSocketProxy

public struct MyakoGramLocalProxyStatus: Equatable {
    public var phase: String
    public var handshakeMilliseconds: Int?
    public var lastFailure: String?
    public var sentBytes: Int64
    public var receivedBytes: Int64
    public var server: ProxyServerSettings?
    public var routes: [String] = []
}

private final class MyakoGramLocalProxyRuntime {
    static let shared = MyakoGramLocalProxyRuntime()
    let status = ValuePromise(MyakoGramLocalProxyStatus(phase: "stopped", handshakeMilliseconds: nil, lastFailure: nil, sentBytes: 0, receivedBytes: 0, server: nil), ignoreRepeated: true)
    private var enabled = false
    private var foreground = true
    private var observers: [NSObjectProtocol] = []
    private var retry: SwiftSignalKit.Timer?
    private init() {
        LocalWebSocketProxy.shared.observe { [weak self] value, endpoint in
            Queue.mainQueue().async {
                guard let self else { return }
                let server = endpoint.map { ProxyServerSettings(host: "127.0.0.1", port: $0.port, connection: .mtp(secret: $0.secret)) }
                self.status.set(MyakoGramLocalProxyStatus(phase: value.phase.rawValue, handshakeMilliseconds: value.handshakeMilliseconds, lastFailure: value.lastFailure?.rawValue, sentBytes: value.sentBytes, receivedBytes: value.receivedBytes, server: server, routes: value.routes))
                if value.phase == .failed, self.enabled, self.foreground, self.retry == nil {
                    self.retry = SwiftSignalKit.Timer(timeout: 15, repeat: false, completion: { [weak self] in
                        guard let self else { return }
                        self.retry = nil
                        if self.enabled && self.foreground { LocalWebSocketProxy.shared.start() }
                    }, queue: Queue.mainQueue())
                    self.retry?.start()
                }
            }
        }
        self.observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.foreground = false
            self.retry?.invalidate(); self.retry = nil
            if self.enabled { LocalWebSocketProxy.shared.stop(suspended: true) }
        })
        self.observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.foreground = true
            if self.enabled { LocalWebSocketProxy.shared.start() }
        })
    }
    func restart() {
        Queue.mainQueue().async {
            guard self.enabled && self.foreground else { return }
            self.retry?.invalidate(); self.retry = nil
            LocalWebSocketProxy.shared.stop()
            LocalWebSocketProxy.shared.start()
        }
    }
    func setEnabled(_ enabled: Bool) {
        Queue.mainQueue().async {
            guard self.enabled != enabled else { return }
            self.enabled = enabled
            if enabled && self.foreground {
                LocalWebSocketProxy.shared.start()
            } else {
                self.retry?.invalidate(); self.retry = nil
                LocalWebSocketProxy.shared.stop(suspended: enabled)
            }
        }
    }
}

public func myakoGramLocalProxyStatus() -> Signal<MyakoGramLocalProxyStatus, NoError> {
    return MyakoGramLocalProxyRuntime.shared.status.get()
}

public var myakoGramLocalProxyLicense: String { return localWebSocketProxyLicense }

func myakoGramLocalProxySetEnabled(_ enabled: Bool) {
    MyakoGramLocalProxyRuntime.shared.setEnabled(enabled)
}

public func myakoGramLocalProxyRestart() {
    MyakoGramLocalProxyRuntime.shared.restart()
}

private let localProxyLaunchPolicyApplied = Atomic<Bool>(value: false)
func myakoGramConsumeLocalProxyLaunchPolicy() -> Bool {
    return !localProxyLaunchPolicyApplied.swap(true)
}
