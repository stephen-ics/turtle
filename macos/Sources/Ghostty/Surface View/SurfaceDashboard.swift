import SwiftUI

extension Ghostty {
    /// Turtle: what `turtle-usage --json` reports: how much of their usage
    /// allowance the Claude accounts on this machine have spent.
    struct UsageReport: Decodable, Equatable {
        /// When the report was made, in seconds.
        let updated: Int
        let accounts: [Account]

        /// Each limit over all the accounts together.
        let pooled: [Limit]

        struct Account: Decodable, Equatable, Identifiable {
            let name: String
            let email: String
            let plan: String
            let limits: [Limit]

            /// When the figures were read, which is earlier than the report
            /// for an account that couldn't be asked this time.
            let asOf: Int?

            /// Why the account couldn't be asked, if it couldn't.
            let note: String

            var id: String { name }

            enum CodingKeys: String, CodingKey {
                case name, email, plan, limits, note
                case asOf = "as_of"
            }
        }

        struct Limit: Decodable, Equatable, Identifiable {
            let key: String
            let label: String
            let percent: Double
            let resetsAt: Int?

            var id: String { key }

            enum CodingKeys: String, CodingKey {
                case key, label, percent
                case resetsAt = "resets_at"
            }
        }
    }

    /// Turtle: keeps the usage report up to date while a dashboard is on
    /// screen. The figures come from the `turtle-usage` command, so that
    /// there is one place that knows how to read them.
    @MainActor
    final class UsageStore: ObservableObject {
        static let shared = UsageStore()

        @Published private(set) var report: UsageReport?
        @Published private(set) var loading = false

        /// Why the last attempt gave no report.
        @Published private(set) var problem: String?

        /// How many dashboards are on screen. The report is only fetched
        /// while there is one.
        private var watchers = 0
        private var timer: Timer?

        private static let interval: TimeInterval = 60

        func appeared() {
            watchers += 1
            guard watchers == 1 else { return }
            refresh()
            timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }

        func disappeared() {
            watchers = max(0, watchers - 1)
            guard watchers == 0 else { return }
            timer?.invalidate()
            timer = nil
        }

        func refresh() {
            guard !loading else { return }
            loading = true
            Task.detached(priority: .utility) {
                let result = Self.run()
                await MainActor.run {
                    self.loading = false
                    switch result {
                    case .success(let report):
                        self.report = report
                        self.problem = nil
                    case .failure(let failure):
                        self.problem = failure.message
                    }
                }
            }
        }

        private struct Failure: Swift.Error {
            let message: String
        }

        /// Run `turtle-usage --json` and read its answer. The app's own
        /// PATH is the bare system one, so the places the command is
        /// usually linked into are put before it.
        private nonisolated static func run() -> Result<UsageReport, Failure> {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                "-c",
                "PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; " +
                    "command -v turtle-usage >/dev/null || exit 127; exec turtle-usage --json",
            ]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return .failure(Failure(message: "Couldn't start turtle-usage."))
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus == 127 {
                return .failure(Failure(
                    message: "The turtle-usage command wasn't found. Link it into ~/.local/bin."))
            }
            guard process.terminationStatus == 0,
                  let report = try? JSONDecoder().decode(UsageReport.self, from: data) else {
                return .failure(Failure(message: "turtle-usage gave no figures."))
            }
            return .success(report)
        }
    }

    /// Turtle: the dashboard, which goes in the pane on the right of every
    /// window. For now it is the usage of the Claude accounts.
    struct DashboardView: View {
        let onHide: () -> Void

        @ObservedObject private var usage = UsageStore.shared

        var body: some View {
            VStack(spacing: 0) {
                header
                Divider()
                // Times such as "resets in 2h" move on by themselves.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    ScrollView {
                        content(now: Int(context.date.timeIntervalSince1970))
                            .padding(12)
                            .frame(maxWidth: 520, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .onAppear { usage.appeared() }
            .onDisappear { usage.disappeared() }
        }

        private var header: some View {
            HStack(spacing: 6) {
                Text("Usage")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                if usage.loading {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                }
                button("arrow.clockwise", help: "Refresh") { usage.refresh() }
                button("sidebar.right", help: "Hide the dashboard", action: onHide)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
        }

        @ViewBuilder
        private func content(now: Int) -> some View {
            if let report = usage.report {
                let withFigures = report.accounts.filter { !$0.limits.isEmpty }
                VStack(alignment: .leading, spacing: 14) {
                    if let problem = usage.problem {
                        note(problem)
                    }
                    if report.accounts.isEmpty {
                        note("No Claude account is signed in.")
                    }
                    if withFigures.count > 1 {
                        section(title: "All \(withFigures.count) accounts", detail: "", note: nil) {
                            ForEach(report.pooled) { limit in
                                LimitRow(limit: limit, now: now, pooled: true)
                            }
                        }
                    }
                    ForEach(report.accounts) { account in
                        section(
                            title: account.name,
                            detail: [account.plan, account.email].filter { !$0.isEmpty }.joined(separator: " · "),
                            note: staleness(of: account, now: now)
                        ) {
                            ForEach(account.limits) { limit in
                                LimitRow(limit: limit, now: now, pooled: false)
                            }
                        }
                    }
                    Text("Updated \(Self.ago(report.updated, now: now))")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            } else if let problem = usage.problem {
                note(problem)
            } else {
                Text("Reading usage…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }

        private func section(
            title: String,
            detail: String,
            note: String?,
            @ViewBuilder rows: () -> some View
        ) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if let note {
                    self.note(note)
                }
                rows()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.05))
            )
        }

        private func note(_ text: String) -> some View {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }

        /// What to say about an account that couldn't be asked this time.
        private func staleness(of account: UsageReport.Account, now: Int) -> String? {
            guard !account.note.isEmpty else { return nil }
            var text = account.note.prefix(1).uppercased() + account.note.dropFirst() + "."
            if let asOf = account.asOf, !account.limits.isEmpty {
                text += " Figures from \(Self.ago(asOf, now: now))."
            }
            return text
        }

        private func button(
            _ symbol: String,
            help: String,
            action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(help)
            .accessibilityLabel(help)
        }

        static func ago(_ time: Int, now: Int) -> String {
            let passed = max(0, now - time)
            if passed < 90 { return "just now" }
            if passed < 3600 { return "\(passed / 60)m ago" }
            if passed < 86400 { return "\(passed / 3600)h ago" }
            return "\(passed / 86400)d ago"
        }
    }

    /// One limit: its name, how much is spent as a bar and a figure, and
    /// when it starts over.
    private struct LimitRow: View {
        let limit: UsageReport.Limit
        let now: Int

        /// A pooled limit has no one reset: its accounts each have their
        /// own. Its time is when the first of them comes back.
        let pooled: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(limit.label)
                        .font(.system(size: 11))
                    Spacer(minLength: 6)
                    Text("\(Int(limit.percent.rounded()))%")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule()
                            .fill(color)
                            .frame(width: geo.size.width * min(max(limit.percent, 0), 100) / 100)
                    }
                }
                .frame(height: 5)

                if let reset {
                    Text(reset)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(limit.label), \(Int(limit.percent.rounded())) percent used")
        }

        private var color: Color {
            if limit.percent >= 90 { return .red }
            if limit.percent >= 70 { return .orange }
            return .accentColor
        }

        private var reset: String? {
            guard let resetsAt = limit.resetsAt, resetsAt > now else { return nil }
            let left = resetsAt - now
            let prefix = pooled ? "First reset " : "Resets "
            if left < 3600 {
                return prefix + "in \(max(1, left / 60))m"
            }
            if left < 86400 {
                return prefix + "in \(left / 3600)h \(left % 3600 / 60)m"
            }
            let formatter = DateFormatter()
            formatter.dateFormat = "EEE h:mm a"
            return prefix + formatter.string(from: Date(timeIntervalSince1970: TimeInterval(resetsAt)))
        }
    }
}
