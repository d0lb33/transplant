// The checklist of what this Mac needs: the first thing to see if something is missing, a sheet when a build needs it, and in the File menu.
import SwiftUI

@MainActor @Observable final class ThisMac {
    static let shared = ThisMac()
    private(set) var needs = [Need]()
    var asking = false          // the sheet
    private var looking = false

    var missing: [Need] { needs.filter { $0.state == .missing } }

    func look() async {
        guard !looking, !Demo.on else { return }
        looking = true; defer { looking = false }
        let now = await Task.detached { MacPlaces().needs() }.value
        if now != needs { needs = now }
    }
    /// Whether a job can start. Else the checklist opens, before anything is written or translated.
    func ready(xcode: Bool = true) async -> Bool {
        if Demo.on { return true }
        while looking { try? await Task.sleep(for: .milliseconds(50)) }
        await look()
        let stops = missing.contains { xcode || $0.kind != .xcode }
        if stops { asking = true }
        return !stops
    }
    func show(_ made: [Need]) { needs = made }         // for pictures
}

struct NeedRow: View {
    var need: Need
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: need.state == .good ? "checkmark.circle.fill" : need.state == .missing ? "exclamationmark.circle.fill" : "info.circle")
                .font(.title2).foregroundStyle(need.state == .good ? AnyShapeStyle(.green) : need.state == .missing ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).frame(width: 26)
                .accessibilityLabel(need.state == .good ? "Ready" : need.state == .missing ? "Missing" : "Optional")
            VStack(alignment: .leading, spacing: 2) {
                Text(need.title)
                Text(need.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch need.action {
            case .page(let words, let url): Button(words) { NSWorkspace.shared.open(url) }.help("Opens \(url.host() ?? "") in your browser")
            case .open(let words, let app): Button(words) { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
            case nil: EmptyView()
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

/// The rows, which look again by themselves while they are on screen.
struct Checklist: View {
    var mac = ThisMac.shared
    var body: some View {
        Form {
            let some = mac.needs.filter { $0.state != .note }, rest = mac.needs.filter { $0.state == .note }
            Section { ForEach(some) { NeedRow(need: $0) } }
            if !rest.isEmpty { Section("Worth Knowing") { ForEach(rest) { NeedRow(need: $0) } } }
        }
        .formStyle(.grouped).scrollBounceBehavior(.basedOnSize)
        .task { while !Task.isCancelled { await mac.look(); try? await Task.sleep(for: .seconds(3)) } }
    }
}

/// In place of the first page while something is missing.
struct SetupPage: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("Set Up This Mac").font(.system(size: 26, weight: .black).width(.expanded))
            Text("Transplant needs these before it can build a game. This page checks again by itself.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Checklist().scrollContentBackground(.hidden).frame(maxWidth: 600)
        }
        .padding(.top, 24).padding(.horizontal, 20)
    }
}

struct SetupSheet: View {
    var mac = ThisMac.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(mac.needs.isEmpty ? "Checking This Mac" : mac.missing.isEmpty ? "This Mac Is Ready" : "Set Up This Mac").font(.title2.bold()).padding([.horizontal, .top], 20)
            Checklist()
        }
        .frame(width: 560, height: 430)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}
