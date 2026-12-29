import CicadaRelayClient
import Darwin
import Foundation

signal(SIGPIPE, SIG_IGN)
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)

let runtime = CicadaDaemonRuntime()

switch runtime.start(enableFileLogging: true) {
case .started:
    let queue = DispatchQueue(label: "com.cicada.agent.signal")
    let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
    intSource.setEventHandler {
        runtime.stop()
        exit(0)
    }
    intSource.resume()

    let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
    termSource.setEventHandler {
        runtime.stop()
        exit(0)
    }
    termSource.resume()

    let retainedSignals = [intSource, termSource]
    withExtendedLifetime(retainedSignals) {
        RunLoop.main.run()
    }
    exit(0)
case .alreadyRunning, .lockHeldByAnotherProcess:
    exit(0)
case .failed:
    exit(1)
}
