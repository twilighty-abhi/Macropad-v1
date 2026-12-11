// Auto-sync state shown everywhere it matters (menu bar, editor, Setup, Settings › Device).
// AppModel.syncStatus computes it; SyncStatusView draws it with the one button that fixes it.
import AppKit
import SwiftUI

enum SyncStatus: Equatable {
    case synced
    case syncing
    /// Edits waiting; the pad can't be written yet. padOnline = serial link is up.
    case waitingForPad(padOnline: Bool)
    case noPad(padOnline: Bool)
    /// N validation errors stop sync.
    case blocked(Int)
    /// The pad holds different profiles (changed elsewhere): the user picks Import or Send.
    case conflict
    /// Auto-sync is off and the pad's copy is out of date.
    case notSynced
    case failed(String)

    enum Level { case ok, busy, waiting, warning, error }

    var level: Level {
        switch self {
        case .synced: return .ok
        case .syncing: return .busy
        case .waitingForPad, .noPad: return .waiting
        case .conflict, .notSynced, .blocked: return .warning
        case .failed: return .error
        }
    }

    /// Plain-language sentence.
    var title: String {
        switch self {
        case .synced: return "Synced to pad"
        case .syncing: return "Syncing…"
        case .waitingForPad(let online):
            return online ? "Pad connected, its profiles can't be reached yet; will sync when they can"
                          : "Pad not connected; will sync when it's plugged in"
        case .noPad(let online): return online ? "Pad connected, its profiles can't be reached yet" : "Pad not connected"
        case .blocked(let n): return "Fix \(n) problem\(n == 1 ? "" : "s") to sync"
        case .conflict: return "The pad has different profiles"
        case .notSynced: return "Changes not on the pad yet"
        case .failed(let e): return "Sync failed: \(e)"
        }
    }

    /// For tight spots (toolbar badge).
    var shortTitle: String {
        switch self {
        case .synced: return "Synced"
        case .syncing: return "Syncing…"
        case .waitingForPad: return "Waiting for pad"
        case .noPad: return "No pad"
        case .blocked(let n): return "Fix \(n) problem\(n == 1 ? "" : "s")"
        case .conflict: return "Pad differs"
        case .notSynced: return "Not synced"
        case .failed: return "Sync failed"
        }
    }

    var symbol: String {
        switch self {
        case .synced: return "checkmark.circle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .waitingForPad: return "clock.arrow.circlepath"
        case .noPad: return "cable.connector.slash"
        case .blocked: return "exclamationmark.triangle.fill"
        case .conflict: return "arrow.left.arrow.right.circle.fill"
        case .notSynced: return "arrow.down.circle"
        case .failed: return "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch level {
        case .ok: return .green
        case .busy: return .accentColor
        case .waiting: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }
}

extension AppModel {
    /// Opens the editor on the first profile with an error (or the device pane if the error
    /// is in the settings).
    func showFirstProblem() {
        if let uid = store.errors.first(where: { $0.profileUID != nil })?.profileUID,
           let p = store.doc.profiles.first(where: { $0.uid == uid }) {
            EditorNav.shared.request = .init(profileID: p.id, slot: store.errors.first { $0.profileUID == uid }?.slot)
        }
        WindowTracker.shared.showMainWindow(self)
    }
}

/// Icon + sentence + the button that fixes it. `compact` = icon + short title only (toolbar).
struct SyncStatusView: View {
    @EnvironmentObject var model: AppModel
    var compact = false
    var showsAction = true

    var body: some View {
        let s = model.syncStatus
        HStack(spacing: 6) {
            Image(systemName: s.symbol).foregroundStyle(s.color)
                .symbolEffect(.pulse, isActive: s == .syncing)
            Text(compact ? s.shortTitle : s.title)
                .foregroundStyle(compact ? .secondary : .primary)
                .lineLimit(compact ? 1 : 2)
                .help(s.title)
            if showsAction { action(s) }
        }
    }

    @ViewBuilder private func action(_ s: SyncStatus) -> some View {
        switch s {
        case .blocked:
            Button(compact ? "Show" : "Show Problems") { model.showFirstProblem() }
        case .conflict:
            Button("Import from Pad") { model.importDeviceProfiles() }
            Button("Send to Pad") { model.sendProfilesToDevice() }
        case .notSynced, .failed:
            Button("Sync Now") { model.syncNow() }.disabled(!model.canSync)
        default:
            EmptyView()
        }
    }
}
