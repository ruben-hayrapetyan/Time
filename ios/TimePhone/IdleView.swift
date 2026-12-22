import FamilyControls
import SwiftUI

private let lengths: [TimeInterval] = [15, 30, 60, 120, 240, 480, 1440, 4320, 10080].map { $0 * 60 }

/// No lock running: pick apps and a length, then hold to lock.
struct IdleView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Time").font(Theme.display(34, .bold))
                        Text("Ready when you are.").font(.system(size: 15)).foregroundStyle(Theme.soft)
                    }
                    Spacer()
                    Image(systemName: "lock.open.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.soft)
                        .frame(width: 42, height: 42)
                        .background(Color.white.opacity(0.07), in: Circle())
                }

                LockComposer(selection: model.state.selection, onPick: model.pickNext) { length in
                    model.startLock(model.state.selection, for: length)
                }

                Text("Until the timer ends, locked apps won't open and the clock stays automatic.")
                    .font(.footnote)
                    .foregroundStyle(Theme.faint)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(20)
        }
        .scrollIndicators(.hidden)
    }
}

/// Starts another lock with its own timer while others run.
struct NewLockSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection = FamilyActivitySelection()

    var body: some View {
        NavigationStack {
            ZStack {
                Backdrop(locked: false)
                ScrollView {
                    VStack(spacing: 22) {
                        LockComposer(selection: selection, onPick: { selection = $0 }) { length in
                            if model.startLock(selection, for: length) { dismiss() }
                        } note: {
                            Label("Apps already in another lock stay locked until that lock ends too.", systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(Theme.soft)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(20)
                }
                .scrollIndicators(.hidden)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .navigationTitle("New lock")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationBackground(Theme.enamelDeep)
    }
}

/// The dial, length chips, picks, and hold-to-lock button, shared by the idle screen and the
/// new-lock sheet.
struct LockComposer<Note: View>: View {
    var selection: FamilyActivitySelection
    var onPick: (FamilyActivitySelection) -> Void
    var onLock: (TimeInterval) -> Void
    @ViewBuilder var note: Note
    @AppStorage("length") private var length: Double = 3600
    @State private var picking = false
    @State private var picked = FamilyActivitySelection()

    var body: some View {
        VStack(spacing: 22) {
            Dial(progress: length / Config.maxLock, glowing: false) {
                VStack(spacing: 4) {
                    Text(Fmt.length(length))
                        .font(Theme.display(54, .bold))
                        .contentTransition(.numericText())
                    Text("ends \(Fmt.when(Date().addingTimeInterval(length)))")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.soft)
                }
                .animation(.snappy, value: length)
            }
            .frame(maxWidth: 290)
            .padding(.vertical, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(lengths, id: \.self) { l in
                        Chip(title: Fmt.length(l), selected: length == l) { length = l }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)

            Card {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "To lock")
                        Text(selection.summary)
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                    Button(selection.itemCount == 0 ? "Choose" : "Edit") { openPicker() }
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Theme.brass.opacity(0.15), in: Capsule())
                }
                if selection.itemCount > 0 {
                    TokenIcons(selection: selection)
                } else {
                    Button(action: openPicker) {
                        HStack {
                            Image(systemName: "plus.app")
                            Text("Pick apps, categories, or websites")
                        }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.soft)
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 5])).foregroundStyle(Theme.line))
                    }
                    .buttonStyle(.plain)
                }
            }

            note

            HoldButton(title: "Hold to lock for \(Fmt.length(length))", enabled: selection.itemCount > 0) {
                onLock(length)
            }
        }
        .familyActivityPicker(isPresented: $picking, selection: $picked)
        .onChange(of: picking) { _, open in if !open { onPick(picked) } }
    }

    private func openPicker() {
        picked = selection
        picking = true
    }
}

extension LockComposer where Note == EmptyView {
    init(selection: FamilyActivitySelection, onPick: @escaping (FamilyActivitySelection) -> Void,
         onLock: @escaping (TimeInterval) -> Void) {
        self.init(selection: selection, onPick: onPick, onLock: onLock) { EmptyView() }
    }
}
