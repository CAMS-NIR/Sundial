// Sundial for the wrist — the watch app.
//
// A watch-only app (no iPhone half): it reads the digest the Mac leaves in iCloud's key-value
// store and shows the two allowance dials and the running sessions. It fetches nothing itself;
// see ../src/Snapshot.swift for why.

import SwiftUI
import WidgetKit

@main
struct SundialWatchApp: App {
    @StateObject private var store = WristStore()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
        .onChange(of: phase) { _, now in
            // Coming to the front is the one moment the person is definitely looking, so ask the
            // store to pull rather than wait for the change notification.
            if now == .active { store.refresh() }
        }
    }
}

/// The store, as something SwiftUI can watch. Reads once at launch, again whenever iCloud says a
/// new value has landed, and on demand.
@MainActor
final class WristStore: ObservableObject {
    @Published private(set) var snapshot: WristSnapshot?
    /// When the store was last asked, so the interface can say "checked just now" separately
    /// from how old the Mac's figures are.
    @Published private(set) var checkedAt = Date()

    private let kv = NSUbiquitousKeyValueStore.default
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: kv, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.load()
                    // The complications read the store themselves; tell them there is news.
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        refresh()
    }

    func refresh() {
        load()
    }

    private func load() {
        snapshot = WristReader.read(store: kv)
        checkedAt = Date()
    }
}
