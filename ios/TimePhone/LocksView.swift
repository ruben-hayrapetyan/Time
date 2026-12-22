import FamilyControls
import ManagedSettings
import SwiftUI

/// Locks are running. One lock gets the full locked screen; two or more get a list of cards,
/// each opening that lock's screen.
struct LocksView: View {
    @Environment(AppModel.self) private var model
    @State private var open: UUID?
    @State private var newLock = false

    var body: some View {
        Group {
            if model.locks.count == 1, let only = model.locks.first {
                LockedView(id: only.id, onNewLock: { newLock = true })
            } else if let open, model.lock(open) != nil {
                LockedView(id: open, onBack: { self.open = nil }, onNewLock: { newLock = true })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                list.transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: open)
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: model.locks.map(\.id))
        .sheet(isPresented: $newLock) { NewLockSheet() }
    }

    private var list: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = ctx.date
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Locked").font(Theme.display(34, .bold))
                            if let next = model.locks.first {
                                Text("\(model.locks.count) locks · next unlock \(Fmt.when(next.endsAt))")
                                    .font(.system(size: 15)).foregroundStyle(Theme.soft)
                            }
                        }
                        Spacer()
                        Image(systemName: "lock.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 42, height: 42)
                            .background(Theme.brassFill, in: Circle())
                            .shadow(color: Theme.brass.opacity(0.5), radius: 10)
                    }
                    .padding(.bottom, 6)

                    ForEach(model.locks) { l in
                        Button { open = l.id } label: { LockCard(lock: l, now: now) }
                            .buttonStyle(.plain)
                    }

                    Button { newLock = true } label: {
                        Label("New lock", systemImage: "plus")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.brassLight)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Theme.brass.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.locks.count >= Config.maxLocks)

                    Text("Each lock can only get longer. An app in two locks stays locked until the later one ends.")
                        .font(.footnote)
                        .foregroundStyle(Theme.faint)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .onChange(of: now) { _, _ in model.tick() }
        }
    }
}

/// One lock in the list: a small dial, its countdown, when it ends, and what it holds.
private struct LockCard: View {
    var lock: Lock
    var now: Date

    var body: some View {
        let total = lock.endsAt.timeIntervalSince(lock.startedAt)
        let left = lock.endsAt.timeIntervalSince(now)
        Card {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.09), lineWidth: 4)
                    Circle()
                        .trim(from: 0, to: max(0.002, total > 0 ? left / total : 0))
                        .stroke(Theme.brassFill, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: Theme.brass.opacity(0.6), radius: 6)
                    Image(systemName: lock.emergency?.unlockAt != nil ? "hourglass" : "lock.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(lock.emergency?.unlockAt != nil ? Theme.alarm : Theme.brass)
                }
                .frame(width: 58, height: 58)

                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.countdown(left))
                        .font(Theme.display(24, .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                    Text("ends \(Fmt.when(lock.endsAt))")
                        .font(.system(size: 13)).foregroundStyle(Theme.soft)
                    LockName(lock: lock)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .padding(.top, 4)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
            HStack(spacing: 6) {
                ForEach(icons, id: \.self) { i in i.view.labelStyle(.iconOnly).frame(width: 26, height: 26) }
                Spacer()
                Text(lock.selection.summary).font(.system(size: 12)).foregroundStyle(Theme.faint)
            }
        }
        .contentShape(Rectangle())
    }

    private var icons: [Item] { Array(Item.all(in: lock).prefix(8)) }
}

/// A lock named after what's in it: "Instagram, TikTok +1".
struct LockName: View {
    var lock: Lock

    var body: some View {
        let items = Item.all(in: lock)
        HStack(spacing: 0) {
            ForEach(Array(items.prefix(2).enumerated()), id: \.offset) { i, item in
                if i > 0 { Text(", ") }
                item.view.labelStyle(.titleOnly)
            }
            if items.count > 2 { Text(" +\(items.count - 2)") }
        }
        .lineLimit(1)
    }
}

/// An app, category, or site in a lock, drawn by iOS (Time only ever sees opaque tokens).
private enum Item: Hashable {
    case app(ApplicationToken), category(ActivityCategoryToken), web(WebDomainToken)

    static func all(in l: Lock) -> [Item] {
        l.apps.map(Item.app) + l.categories.map(Item.category) + l.webDomains.map(Item.web)
    }

    @ViewBuilder var view: some View {
        switch self {
        case .app(let t): Label(t)
        case .category(let t): Label(t)
        case .web(let t): Label(t)
        }
    }
}
