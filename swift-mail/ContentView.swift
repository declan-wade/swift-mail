//
//  ContentView.swift
//  swift-mail
//
//  Created by Declan Wade on 3/6/2026.
//

import SwiftUI

struct ContentView: View {
    @ObservedObject var store: MailStore

    var body: some View {
        Group {
            if store.hasConfiguredAccount {
                MailHomeView(store: store)
            } else {
                AccountSetupView(store: store)
            }
        }
        .task {
            // Not "are there mailboxes": a restored snapshot fills those before
            // the first request, and the app would then never connect.
            if store.hasConfiguredAccount && store.needsInitialRefresh {
                await store.refresh()
            }
        }
    }
}

private struct MailHomeView: View {
    @ObservedObject var store: MailStore
    @Environment(\.openWindow) private var openWindow
    /// The message a forward is being started for, while the format is chosen.
    @State private var forwarding: EmailDetail?
    /// Removing the account drops its credentials and cached mail, so it
    /// asks first rather than happening on a single menu click.
    @State private var confirmsRemoveAccount = false
    @AppStorage(SnoozePreferences.presetsKey) private var snoozePresetData: Data?

    var body: some View {
        NavigationSplitView {
            MailboxSidebarView(store: store)
        } content: {
            EmailListView(store: store)
        } detail: {
            EmailDetailView(store: store)
        }
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let pending = store.pendingSend {
                    UndoSendBanner(pending: pending) {
                        Task { await store.undoSend() }
                    } onDismiss: {
                        store.clearUndoWindow()
                    }
                }

                if let message = store.backgroundErrorMessage {
                    BackgroundErrorBanner(message: message) {
                        store.backgroundErrorMessage = nil
                    }
                }
            }
            // The banners declare a slide-and-fade transition, but the store
            // changes outside `withAnimation`, so without these they popped in
            // and out instead.
            .animation(.snappy, value: store.pendingSend == nil)
            .animation(.snappy, value: store.backgroundErrorMessage == nil)
        }
        .confirmationDialog(
            "Remove \(store.account?.displayName ?? "this account")?",
            isPresented: $confirmsRemoveAccount
        ) {
            Button("Remove Account", role: .destructive) {
                store.removeAccount()
            }

            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its sign-in and the mail stored on this Mac are removed. Nothing is deleted from the server.")
        }
        .confirmationDialog(
            "Forward as Markdown or keep the original formatting?",
            isPresented: Binding(
                get: { forwarding != nil },
                set: { if !$0 { forwarding = nil } }
            ),
            presenting: forwarding
        ) { email in
            Button("Keep Original Formatting") {
                compose(.forward(email, identity: store.defaultIdentity, preservingHTML: true))
                forwarding = nil
            }

            Button("Convert to Markdown") {
                compose(.forward(email, identity: store.defaultIdentity))
                forwarding = nil
            }

            Button("Cancel", role: .cancel) { forwarding = nil }
        } message: { _ in
            Text("Markdown is easier to edit but flattens the original message: its layout, styling and inline images are lost. Keeping the original formatting sends its HTML untouched, with your own note above it. Either way, attachments come along.")
        }
        .sheet(isPresented: Binding(
            get: { store.customSnoozeEmailID != nil },
            set: { if !$0 { store.customSnoozeEmailID = nil } }
        )) {
            CustomSnoozeSheet { date in
                if let emailID = store.customSnoozeEmailID {
                    Task { await store.snooze(emailID: emailID, until: date) }
                }
            }
        }
        .alert("Mail Error", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK") {
                store.errorMessage = nil
            }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    // macOS 26 toolbar items are glass by default, and adjacent items merge
    // into one shared capsule — that merging is what gives Mail's toolbar its
    // segmented look. The previous toolbar forced `.buttonStyle(.glass)` on
    // every button, which opts each one *out* of merging and is exactly what
    // produced a row of disconnected pills instead. `ToolbarSpacer` is the
    // supported way to separate groups, so no button here carries an
    // explicit style. Items also no longer disappear when nothing is
    // selected — they disable instead — so the toolbar doesn't reflow every
    // time selection changes.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                if let email = store.selectedEmail {
                    Task { await store.toggleReadState(emailID: email.id) }
                }
            } label: {
                Label(
                    store.selectedEmail?.isUnread == false ? "Mark as Unread" : "Mark as Read",
                    systemImage: store.selectedEmail?.isUnread == false ? "envelope.badge" : "envelope.open"
                )
            }
            .help(store.selectedEmail?.isUnread == false ? "Mark as Unread (⇧⌘U)" : "Mark as Read (⇧⌘U)")
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(store.selectedEmail == nil || store.updatingReadStateEmailIDs.contains(store.selectedEmail?.id ?? ""))

            Button {
                if let email = store.selectedEmail {
                    Task { await store.toggleFlag(emailID: email.id) }
                }
            } label: {
                Label("Flag", systemImage: store.selectedEmail?.isFlagged == true ? "flag.fill" : "flag")
                    .symbolEffect(.bounce, value: store.selectedEmail?.isFlagged)
            }
            .help(store.selectedEmail?.isFlagged == true ? "Unflag (⇧⌘L)" : "Flag (⇧⌘L)")
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .tint(.orange)
            .disabled(store.selectedEmail == nil || store.updatingFlagEmailIDs.contains(store.selectedEmail?.id ?? ""))

            // A split button, like Spam: the label half snoozes to the first
            // preset still ahead in one click, the chevron half holds the rest
            // and a time of your own. Last in its group for the same reason
            // Spam is — a split button gets a capsule of its own.
            Menu {
                if let email = store.selectedEmail {
                    SnoozeMenuItems(store: store, emailID: email.id)
                }
            } label: {
                Label("Snooze", systemImage: "moon.zzz")
                    .symbolEffect(.bounce, value: store.snoozedEmails.count)
            } primaryAction: {
                guard let email = store.selectedEmail else {
                    return
                }

                // With every preset gone or already past, the one click still
                // does something useful rather than nothing.
                if let date = firstSnoozePreset?.date(from: .now) {
                    Task { await store.snooze(emailID: email.id, until: date) }
                } else {
                    store.customSnoozeEmailID = email.id
                }
            }
            .help(snoozeHelp)
            .disabled(
                store.selectedEmail == nil
                    || !store.supportsSnooze
                    || store.movingEmailIDs.contains(store.selectedEmail?.id ?? "")
            )
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup {
            Button {
                if let email = store.selectedEmail {
                    Task { await store.archive(emailID: email.id) }
                }
            } label: {
                Label("Archive", systemImage: "archivebox")
                    .symbolEffect(.bounce, value: store.movingEmailIDs.count)
            }
            .help("Archive (⌃⌘A)")
            .keyboardShortcut("a", modifiers: [.command, .control])
            .disabled(store.selectedEmail == nil || store.movingEmailIDs.contains(store.selectedEmail?.id ?? ""))

            Button(role: .destructive) {
                if let email = store.selectedEmail {
                    Task { await store.delete(emailID: email.id) }
                }
            } label: {
                Label("Delete", systemImage: "trash")
                    .symbolEffect(.bounce, value: store.movingEmailIDs.count)
            }
            .help("Delete (⌘⌫)")
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(store.selectedEmail == nil || store.movingEmailIDs.contains(store.selectedEmail?.id ?? ""))

            // A `Menu` with a `primaryAction` is the split button: the label
            // half files as junk in one click — the overwhelmingly common
            // case — and the chevron half holds the stronger, separate claim,
            // rather than making every junk report a two-step.
            //
            // It sits at the end of the group because a split button gets a
            // capsule of its own either way; between Archive and Delete that
            // break would fall mid-group and read as the wrong grouping.
            Menu {
                Button("Move to Spam") {
                    reportSpam(isPhishing: false)
                }

                Button("Report Phishing", role: .destructive) {
                    reportSpam(isPhishing: true)
                }
            } label: {
                Label("Spam", systemImage: "exclamationmark.octagon")
                    .symbolEffect(.bounce, value: store.movingEmailIDs.count)
            } primaryAction: {
                reportSpam(isPhishing: false)
            }
            .help("Move to Spam (⇧⌘J)")
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(store.selectedEmail == nil || store.movingEmailIDs.contains(store.selectedEmail?.id ?? ""))
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup {
            Button {
                if let email = store.selectedEmail {
                    compose(.reply(to: email, identity: store.defaultIdentity, replyAll: false))
                }
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            .help("Reply (⌘R)")
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.selectedEmail == nil)

            Button {
                if let email = store.selectedEmail {
                    compose(.reply(to: email, identity: store.defaultIdentity, replyAll: true))
                }
            } label: {
                Label("Reply All", systemImage: "arrowshape.turn.up.left.2")
            }
            .help("Reply All (⇧⌘R)")
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(store.selectedEmail == nil)

            Button {
                if let email = store.selectedEmail {
                    forwarding = email
                }
            } label: {
                Label("Forward", systemImage: "arrowshape.turn.up.right")
            }
            .help("Forward (⇧⌘F)")
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(store.selectedEmail == nil)

            // `ShareLink` is the whole feature: it raises the system share
            // sheet with every service the user has enabled, so there is no
            // `NSSharingServicePicker` to host and no service list to maintain.
            // The readable body is what travels — the text a person would
            // paste — with the subject filling in the title that Mail, Notes
            // and Messages each ask for.
            ShareLink(
                item: store.selectedEmail?.readableBody ?? "",
                subject: Text(store.selectedEmail?.subjectLine ?? "")
            ) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .help("Share")
            .disabled(store.selectedEmail == nil)
        }

        ToolbarSpacer(.flexible)

        // The flexible spacer above collapses to zero in a narrow window, and
        // the groups either side of it then merge into one capsule — which is
        // how this button ended up looking like part of the reply group. A
        // fixed spacer keeps the gap at every window width.
        ToolbarSpacer(.fixed)

        ToolbarItemGroup {
            Menu {
                Button {
                    openWindow(id: MaskedEmailWindow.id)
                } label: {
                    Label("Masked Email\u{2026}", systemImage: "envelope.badge.shield.half.filled")
                }

                Divider()

                Button("Remove Account\u{2026}", role: .destructive) {
                    confirmsRemoveAccount = true
                }
            } label: {
                Label("Account", systemImage: "person.crop.circle")
            }
            .help("Account")
        }
    }

    private var firstSnoozePreset: SnoozePreset? {
        SnoozePreferences.presets(from: snoozePresetData).first { $0.date(from: .now) != nil }
    }

    private var snoozeHelp: String {
        guard store.supportsSnooze else {
            return "Snooze isn't available for this account"
        }

        return firstSnoozePreset.map { "Snooze — \($0.label())" } ?? "Snooze"
    }

    private func reportSpam(isPhishing: Bool) {
        guard let email = store.selectedEmail else {
            return
        }

        Task { await store.reportSpam(emailID: email.id, isPhishing: isPhishing) }
    }

    private func compose(_ draft: ComposeDraft) {
        openCompose(draft, store: store, openWindow: openWindow)
    }
}

/// The undo offer for a message the server is still holding.
///
/// The countdown is the whole point — it says how long the offer has left — so
/// it ticks off a `TimelineView` rather than a timer the view has to own.
/// Dismissing only drops the banner: the message still goes.
private struct UndoSendBanner: View {
    let pending: PendingSend
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: "paperplane")
                .foregroundStyle(.secondary)

            Text(pending.subject)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("Sending \(pending.releaseDescription(at: context.date))")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: Theme.Spacing.sm)

            Button("Undo Send", action: onUndo)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Dismiss. The message still sends.")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A non-modal banner for auto-fetch failures — a stale-data problem the user
/// didn't ask for shouldn't seize a modal alert the way a failed send does.
private struct BackgroundErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(.orange)

            Text(message)
                .font(.callout)
                .lineLimit(2)

            Spacer(minLength: Theme.Spacing.sm)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(store: MailStore())
    }
}
