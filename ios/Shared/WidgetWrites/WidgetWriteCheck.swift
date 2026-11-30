#if DEBUG
    import Foundation

    /// P0.7 two-process check (debug builds only). The UI-test runner plays the widget: it queues
    /// commands into a directory, and the app, launched with these environment keys, drains them.
    /// On the simulator the directory stands in for the App Group container.
    nonisolated enum WidgetWriteCheck {
        enum EnvironmentKey {
            static let directory = "SANOE_P07_DIR"
            static let mode = "SANOE_P07_MODE"
        }

        enum Mode: String, Sendable {
            /// Drain repeatedly until the stop marker appears, then drain once more and report.
            case drainLoop
            /// Drain once and report.
            case drainOnce
            /// Drain once, stopping after the store write, then wait to be killed.
            case stopAfterStoreWrite
            /// Drain once, stopping after the snapshot is published, then wait to be killed.
            case stopAfterSnapshot
        }

        struct Report: Codable, Sendable {
            var processID: Int32
            var processName: String
            var drains: Int
            var applied: Int
            var duplicates: Int
            var quarantined: Int
            var createdBy: [String]
        }

        static func inboxRoot(_ directory: URL) -> URL {
            directory.appending(path: "WidgetWrites", directoryHint: .isDirectory)
        }
        static func storeRoot(_ directory: URL) -> URL {
            directory.appending(path: "Store", directoryHint: .isDirectory)
        }
        static func stopMarker(_ directory: URL) -> URL { directory.appending(path: "stop") }
        static func pausedMarker(_ directory: URL) -> URL { directory.appending(path: "paused") }
        static func pidFile(_ directory: URL) -> URL { directory.appending(path: "app.pid") }
        static func reportFile(_ directory: URL) -> URL { directory.appending(path: "report.json") }
    }
#endif
