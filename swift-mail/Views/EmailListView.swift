import AppKit
import SwiftUI

struct EmailListView: View {
    @ObservedObject var store: MailStore
    @Environment(\.openWindow) private var openWindow
    @State private var isSweeping = false
    @FocusState private var isListFocused: Bool
    /// `NavigationSplitView` doesn't remember a dragged column width, so the
    /// last width is saved and fed back as the ideal on the next launch. Read
    /// once: changing `ideal` while the user drags would fight the divider.
    @State private var idealWidth: Double = {
        let saved = UserDefaults.standard.double(forKey: EmailListView.widthKey)
        return saved >= Theme.Column.list.min ? saved : Theme.Column.list.ideal
    }()

    private static let widthKey = "emailListColumnWidth"

    private var searchBinding: Binding<String> {
        Binding(
            get: { store.searchText },
            set: { store.searchQueryChanged($0) }
        )
    }

    var body: some View {
        content
            .navigationTitle(store.selectedMailbox?.displayName ?? "Inbox")
            // Mail's "N messages, N unread" under the title. Left off while a
            // search or tag narrows the list, since the server's counts are
            // for the whole folder and would contradict what is on screen.
            .navigationSubtitle(mailboxSubtitle)
            .navigationSplitViewColumnWidth(min: Theme.Column.list.min, ideal: idealWidth)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width in
                // A collapsed column reports a tiny width; don't save that.
                guard width >= Theme.Column.list.min else { return }
                UserDefaults.standard.set(width, forKey: Self.widthKey)
            }
            // `ideal` alone doesn't restore the width: on macOS the content
            // column comes up narrower than both `ideal` and `min`, so the
            // saved width is applied to the underlying divider directly.
            .background(ListColumnWidthRestorer(width: idealWidth))
            .toolbar { listToolbar }
            .sheet(isPresented: $isSweeping) {
                SweepView(store: store)
            }
            .searchable(text: searchBinding, prompt: "Search — try from: subject: after:")
            .searchSuggestions {
                ForEach(store.searchSuggestions) { suggestion in
                    HStack {
                        Text(suggestion.label)
                            .fontWeight(.medium)

                        if !suggestion.detail.isEmpty {
                            Text(suggestion.detail)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .searchCompletion(suggestion.completion)
                }
            }
            .onChange(of: store.selectedEmailID) { _, emailID in
                guard let emailID else {
                    return
                }

                Task {
                    await store.loadEmailDetail(emailID: emailID)
                }
            }
    }

    /// Whole-mailbox actions, as opposed to the per-message ones in the window
    /// toolbar. Declaring `.toolbar` on the content column does *not* place
    /// items above that column — a NavigationSplitView has one shared toolbar,
    /// and these just landed at its trailing end past the account menu.
    /// `.navigation` is what puts them at the leading edge, over the list.
    @ToolbarContentBuilder
    private var listToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                openCompose(.blank(identity: store.defaultIdentity), store: store, openWindow: openWindow)
            } label: {
                Label("New Message", systemImage: "square.and.pencil")
            }
            .help("New Message (⌘N)")

            Button {
                isSweeping = true
            } label: {
                // SF Symbols has no broom; this is the closest "tidy in bulk"
                // metaphor and stays distinct from the pencil, arrows and
                // filter lines beside it.
                Label("Sweep", systemImage: "wand.and.sparkles")
            }
            .help("Sweep — bulk-move messages matching a search")
            .disabled(store.selectedMailboxID == nil)

            Button {
                Task { await store.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Refresh (⇧⌘N)")
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(store.isLoadingMailboxes || store.isLoadingEmails)

            Menu {
                ForEach(SearchQuery.QuickFilter.allCases) { filter in
                    Toggle(isOn: Binding(
                        get: { store.isActive(filter) },
                        set: { _ in store.toggle(filter) }
                    )) {
                        Label(filter.label, systemImage: filter.icon)
                    }
                }

                // Filters follow the user between folders, so the way out has
                // to be somewhere obvious rather than only the search field's
                // clear control.
                if !store.searchText.isEmpty {
                    Divider()

                    Button("Clear Search & Filters", systemImage: "xmark.circle") {
                        store.searchQueryChanged("")
                    }
                }
            } label: {
                Label(
                    "Filter",
                    systemImage: store.hasQuickFilter
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease.circle"
                )
            }
            .help("Filter Messages")
            .disabled(store.selectedMailboxID == nil)
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.isLoadingEmails && store.emails.isEmpty {
            SkeletonList()
        } else if let error = store.emailsErrorMessage, store.emails.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t Load Messages", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") {
                    guard let mailboxID = store.selectedMailboxID else {
                        return
                    }

                    Task { await store.loadEmails(mailboxID: mailboxID) }
                }
            }
        } else if store.emails.isEmpty {
            emptyState
        } else {
            messageList
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            if let tag = store.activeTag {
                // An empty folder that is only empty because of the tag has to
                // say so and offer the way out, or it reads as lost mail.
                ContentUnavailableView {
                    Label("No \(tag.displayName) Mail", systemImage: "tray")
                } description: {
                    Text("Nothing in this folder was sent to or from \(tag.displayName)'s aliases.")
                } actions: {
                    Button("Show All Mail") { store.activeTagID = nil }
                }
            } else {
                ContentUnavailableView("No Messages", systemImage: "tray")
            }
        } else if store.isFilteredWithoutSearchTerms {
            // Quoting `is:unread` back at the user isn't an empty state.
            ContentUnavailableView(
                "No Matching Messages",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text("No messages in this folder match the active filter.")
            )
        } else {
            ContentUnavailableView.search(text: store.searchText)
        }
    }

    private var mailboxSubtitle: String {
        guard let mailbox = store.selectedMailbox,
              store.searchText.trimmingCharacters(in: .whitespaces).isEmpty,
              store.activeTagID == nil,
              let total = mailbox.totalEmails else {
            return ""
        }

        let messages = "\(total.formatted()) message\(total == 1 ? "" : "s")"

        guard let unread = mailbox.unreadEmails, unread > 0 else {
            return messages
        }

        return "\(messages), \(unread.formatted()) unread"
    }

    /// Every selectable row in display order: each message followed by the
    /// rest of its conversation when that is open.
    private var visibleEmailIDs: [EmailPreview.ID] {
        store.emails.flatMap { email in
            [email.id] + store.expandedMessages(for: email).map(\.id)
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            List(selection: $store.selectedEmailID) {
                ForEach(store.emails) { email in
                    EmailRow(email: email, store: store)
                        .tag(email.id)
                        .contextMenu { menu(for: email) }

                    // The rest of an opened conversation, oldest first, indented
                    // under the row that stands for it. Each is a real message with
                    // its own selection tag, so opening one reads it as usual.
                    ForEach(store.expandedMessages(for: email)) { message in
                        EmailRow(email: message, store: store, isThreadChild: true)
                            .tag(message.id)
                            .contextMenu { menu(for: message) }
                    }
                }

                if store.hasMoreEmails {
                    loadMoreRow
                }
            }
            .focused($isListFocused)
            .onAppear { isListFocused = true }
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard press.modifiers.isEmpty else {
                    return .ignored
                }

                return moveSelection(by: press.key == .upArrow ? -1 : 1, proxy: proxy)
            }
        }
    }

    /// Steps the selection one row, stopping at either end. Handled here rather
    /// than left to the table so it behaves the same whichever view last had
    /// focus, and so held keys keep scrolling the new row into view.
    private func moveSelection(by offset: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        let ids = visibleEmailIDs

        guard !ids.isEmpty else {
            return .ignored
        }

        let target: EmailPreview.ID
        if let current = store.selectedEmailID, let index = ids.firstIndex(of: current) {
            target = ids[min(max(index + offset, 0), ids.count - 1)]
        } else {
            target = offset < 0 ? ids[ids.count - 1] : ids[0]
        }

        store.selectedEmailID = target
        proxy.scrollTo(target)
        return .handled
    }

    @ViewBuilder
    private func menu(for email: EmailPreview) -> some View {
        Button(email.isUnread ? "Mark as Read" : "Mark as Unread") {
            Task { await store.toggleReadState(emailID: email.id) }
        }

        Button(email.isFlagged ? "Unflag" : "Flag") {
            Task { await store.toggleFlag(emailID: email.id) }
        }

        if store.groupsIntoThreads, email.threadId != nil {
            Divider()

            Button(store.isMuted(email) ? "Unmute Conversation" : "Mute Conversation") {
                Task { await store.toggleMute(for: email) }
            }
            .disabled(store.isMuting(email))
        }

        Divider()

        if store.supportsSnooze {
            Menu("Snooze") {
                SnoozeMenuItems(store: store, emailID: email.id)
            }
        }

        Button("Archive") {
            Task { await store.archive(emailID: email.id) }
        }

        Button("Delete", role: .destructive) {
            Task { await store.delete(emailID: email.id) }
        }
    }

    private var loadMoreRow: some View {
        HStack {
            Spacer()
            ProgressView()
                .controlSize(.small)
            Spacer()
        }
        .padding(.vertical, Theme.Spacing.sm)
        .listRowSeparator(.hidden)
        .onAppear {
            Task { await store.loadMoreEmails() }
        }
    }
}

private struct EmailRow: View {
    let email: EmailPreview
    @ObservedObject var store: MailStore
    /// A message shown *inside* an opened conversation, rather than the row
    /// standing for the conversation itself.
    var isThreadChild = false
    @State private var isHovering = false
    @AppStorage(SwipePreferences.leadingKey) private var leading = SwipePreferences.leadingDefault.rawValue
    @AppStorage(SwipePreferences.trailingKey) private var trailing = SwipePreferences.trailingDefault.rawValue

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.sm) {
            Circle()
                .fill(email.isUnread ? Color.accentColor : Color.clear)
                .frame(width: Theme.Size.unreadDot, height: Theme.Size.unreadDot)
                .padding(.top, 5)
                .accessibilityLabel(email.isUnread ? "Unread" : "Read")

            if isExpandable {
                disclosure
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack(spacing: Theme.Spacing.sm) {
                    Text(email.senderLine)
                        .fontWeight(email.isUnread ? .semibold : .regular)
                        .lineLimit(1)

                    if isExpandable {
                        Text(store.threadCount(for: email).formatted())
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .accessibilityLabel("\(store.threadCount(for: email)) messages")
                    }

                    if store.isMuted(email) {
                        Image(systemName: "bell.slash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Muted")
                    }

                    if email.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    Spacer(minLength: Theme.Spacing.sm)

                    if let tag {
                        Text(tag.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(tag.color.color)
                            .lineLimit(1)
                            // The sender is the longer, more repetitive half of
                            // this row: it truncates before the label does.
                            .layoutPriority(1)
                    }

                    if isHovering {
                        quickActions
                            .transition(.opacity)
                    } else if let receivedAt = email.receivedAt {
                        Text(Self.listDate(receivedAt))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(receivedAt.formatted(date: .complete, time: .shortened))
                            .transition(.opacity)
                    }
                }

                HStack(spacing: Theme.Spacing.xs) {
                    Text(email.subjectLine)
                        .font(.callout)
                        .fontWeight(email.isUnread ? .semibold : .regular)
                        .lineLimit(1)

                    if email.hasAttachment == true {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Has attachment")
                    }
                }

                if let preview = email.preview, !preview.isEmpty {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, Theme.Spacing.sm - 2)
        // Children sit under the row they belong to. The inset matches the
        // unread dot plus the chevron, so a child's text lines up with its
        // parent's rather than with the column edge.
        .padding(.leading, isThreadChild ? Theme.Spacing.lg : 0)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(Theme.Motion.hover) {
                isHovering = hovering
            }
        }
        // Two-finger trackpad swipe, same as Mail: swiping all the way
        // across fires the action instead of just revealing the button.
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            swipeButton(for: SwipeAction(rawValue: leading) ?? SwipePreferences.leadingDefault)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            swipeButton(for: SwipeAction(rawValue: trailing) ?? SwipePreferences.trailingDefault)
        }
    }

    /// The list's timestamp, as Mail shows it: the time for today, "Yesterday",
    /// and a short date before that. The full date and time is in the
    /// tooltip and in the reader header.
    private static func listDate(_ date: Date) -> String {
        let calendar = Calendar.current

        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }

        if calendar.isDateInYesterday(date) {
            return yesterday.string(from: date)
        }

        return date.formatted(date: .numeric, time: .omitted)
    }

    /// Relative formatting with no time style is what produces the localised
    /// word "Yesterday" without hard-coding it.
    private static let yesterday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter
    }()

    /// Only the row standing for a conversation opens it; a message already
    /// inside one has nothing left to reveal.
    private var isExpandable: Bool {
        !isThreadChild && store.isExpandable(email)
    }

    private var disclosure: some View {
        Button {
            Task { await store.toggleExpansion(of: email) }
        } label: {
            if store.isLoadingThread(email) {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(store.isExpanded(email) ? 90 : 0))
                    .animation(Theme.Motion.hover, value: store.isExpanded(email))
            }
        }
        .buttonStyle(.plain)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(width: 12)
        .padding(.top, 2)
        .accessibilityLabel(store.isExpanded(email) ? "Collapse conversation" : "Expand conversation")
    }

    /// The tag this message belongs to, or nil when there is nothing to say.
    /// Hidden while the window is narrowed to one tag, where every row would
    /// otherwise carry the same label.
    private var tag: MailTag? {
        guard store.activeTagID == nil else {
            return nil
        }

        return store.tags.tag(for: email)
    }

    @ViewBuilder
    private func swipeButton(for action: SwipeAction) -> some View {
        if action != .none {
            Button(role: action == .delete ? .destructive : nil) {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                Task { await action.perform(on: email, in: store) }
            } label: {
                Label(action.label(for: email), systemImage: action.icon(for: email))
            }
            .tint(action.tint)
        }
    }

    /// Row-hover quick actions, revealed in place of the timestamp — the
    /// same affordance Mail uses so the common actions don't require opening
    /// the message first.
    private var quickActions: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Button {
                Task { await store.toggleFlag(emailID: email.id) }
            } label: {
                Image(systemName: email.isFlagged ? "flag.fill" : "flag")
            }
            .foregroundStyle(.orange)
            .help(email.isFlagged ? "Unflag" : "Flag")
            .accessibilityLabel(email.isFlagged ? "Unflag" : "Flag")

            Button {
                Task { await store.archive(emailID: email.id) }
            } label: {
                Image(systemName: "archivebox")
            }
            .help("Archive")
            .accessibilityLabel("Archive")

            Button {
                Task { await store.delete(emailID: email.id) }
            } label: {
                Image(systemName: "trash")
            }
            .foregroundStyle(.red)
            .help("Delete")
            .accessibilityLabel("Delete")
        }
        .buttonStyle(.plain)
        .font(.callout)
    }
}

/// Placeholder rows shown while the first page of a mailbox loads, so the
/// column has structure instead of a lone spinner.
/// Moves the divider on the trailing edge of the list column to the given
/// width, once, when the list first appears in a window.
/// `NavigationSplitView` on macOS is backed by an `NSSplitView`; SwiftUI only
/// uses `navigationSplitViewColumnWidth`'s `ideal` when it first builds that
/// split view, and in practice the content column ignored it, so the saved
/// width never showed up on launch.
private struct ListColumnWidthRestorer: NSViewRepresentable {
    let width: Double

    func makeNSView(context: Context) -> RestorerView {
        RestorerView(width: width)
    }

    func updateNSView(_ nsView: RestorerView, context: Context) {}

    final class RestorerView: NSView {
        private let width: Double
        private var hasRestored = false

        init(width: Double) {
            self.width = width
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !hasRestored else { return }
            // Wait for the current layout pass so the split view has its real
            // size before the divider is moved.
            DispatchQueue.main.async { [weak self] in
                self?.restore()
            }
        }

        private func restore() {
            guard !hasRestored,
                  let splitView = enclosingSplitView(),
                  splitView.bounds.width > 0,
                  let index = splitView.arrangedSubviews.firstIndex(where: { isDescendant(of: $0) }),
                  index < splitView.arrangedSubviews.count - 1
            else { return }

            hasRestored = true
            let column = splitView.arrangedSubviews[index]
            splitView.setPosition(column.frame.minX + width, ofDividerAt: index)
        }

        private func enclosingSplitView() -> NSSplitView? {
            var view = superview
            while let current = view {
                if let splitView = current as? NSSplitView {
                    return splitView
                }
                view = current.superview
            }
            return nil
        }
    }
}

private struct SkeletonList: View {
    var body: some View {
        List {
            ForEach(0..<8, id: \.self) { _ in
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Sender Name Placeholder")
                        .fontWeight(.semibold)
                    Text("A representative subject line for layout")
                        .font(.callout)
                    Text("Two lines of preview text that stand in for the message body while it loads over the network.")
                        .font(.caption)
                        .lineLimit(2)
                }
                .padding(.vertical, Theme.Spacing.sm - 2)
                .redacted(reason: .placeholder)
            }
        }
        .disabled(true)
        .allowsHitTesting(false)
    }
}
