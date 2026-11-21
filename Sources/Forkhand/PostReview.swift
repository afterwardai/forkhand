import SwiftUI
import ForkhandCore

/// Post a review as GitHub reviews are meant to be read: a short summary, and each finding as a comment on the line it is about.
struct ReviewPostSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let run: JobRun

    @State private var drafts: [InlineDraft] = []
    @State private var general: [ReviewFinding] = []
    @State private var body_ = ""
    @State private var lastAuto = ""
    @State private var event: ReviewComposer.Event = .comment
    @State private var ready = false
    @State private var open: Set<String> = []
    @State private var error: String?

    private var record: ReviewRecord? { run.review }
    private var included: [InlineDraft] { drafts.filter(\.include) }
    private var auto: String { record.map { ReviewInline.body($0, inlineCount: included.count, general: general) } ?? "" }

    var body: some View {
        let busy = state.jobPosting.contains(run.id)
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Post the review on \(Theme.prNumber(run.prNumber ?? 0))").font(Theme.Font.title)
            Text("Each finding that points at a changed line becomes a comment on that line. It is written on the pull request from your GitHub account, so read it first.")
                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            if !ready {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the diff to find each line…").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground) }.padding(.vertical, 30).frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Review summary").font(Theme.Font.bodyStrong)
                            TextEditor(text: $body_).font(.scaled(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).padding(8).frame(height: 150)
                                .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                                .onChange(of: body_) { _, v in if v != lastAuto { edited = true } }
                        }
                        commentsList
                        if !general.isEmpty {
                            Label("\(general.count) finding\(general.count == 1 ? " isn't" : "s aren't") on a changed line, so \(general.count == 1 ? "it is" : "they are") in the summary instead.", systemImage: "info.circle")
                                .font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                        }
                    }
                }.frame(minHeight: 280)
                HStack(spacing: 10) {
                    Text("Post as").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground)
                    SegmentedTabs(items: ReviewComposer.Event.allCases.map { ($0, $0.title) }, selection: $event)
                    Spacer()
                }
            }
            if let error { Text(verbatim: error).font(Theme.Font.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PrimerButtonStyle())
                Button {
                    Task {
                        error = await state.postReviewWithComments(run, body: body_, event: event, comments: included)
                        if error == nil { dismiss() }
                    }
                } label: { if busy { ProgressView().controlSize(.small) } else { Text(included.isEmpty ? "Post review" : "Post review with \(included.count) comment\(included.count == 1 ? "" : "s")") } }
                    .buttonStyle(PrimerButtonStyle(variant: .default)).disabled(busy || !ready || body_.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).frame(width: 760, height: 700).background(Theme.popover)
        .task { await load() }
        .onChange(of: included.count) { _, _ in if !edited { body_ = auto; lastAuto = auto } }
    }

    @State private var edited = false

    private var commentsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Comments on lines").font(Theme.Font.bodyStrong)
                Text("\(included.count) of \(drafts.count)").font(Theme.Font.mono.monospacedDigit()).foregroundStyle(Theme.faint)
                Spacer()
                Button(included.count == drafts.count ? "Select none" : "Select all") { let all = included.count != drafts.count; for i in drafts.indices { drafts[i].include = all } }
                    .buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.info).disabled(drafts.isEmpty)
            }.padding(.bottom, 8)
            if drafts.isEmpty {
                Text("None of the findings point at a changed line, so the review is one summary.").font(Theme.Font.caption).foregroundStyle(Theme.mutedForeground).padding(10)
            } else {
                VStack(spacing: 0) {
                    ForEach($drafts) { $d in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                FileCheck(state: d.include ? .all : .none) { d.include.toggle() }
                                Chip(text: d.badge, tone: d.category == .tests ? .accent : d.category == .hygiene ? .neutral : d.severity >= .high ? .bad : d.severity == .medium ? .warn : .accent)
                                Text(verbatim: d.title).font(Theme.Font.body).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(verbatim: "\((d.path as NSString).lastPathComponent):\(d.line)").font(Theme.Font.mono).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                                Button { if open.contains(d.id) { open.remove(d.id) } else { open.insert(d.id) } } label: { Image(systemName: open.contains(d.id) ? "chevron.up" : "chevron.down").font(.scaled(size: 10, weight: .bold)).accessibilityLabel("Read or edit the comment") }
                                    .buttonStyle(.plain).foregroundStyle(Theme.mutedForeground).help("Read or edit the comment")
                            }
                            if open.contains(d.id) {
                                Text(verbatim: d.path + ":" + String(d.line)).font(Theme.Font.mono).foregroundStyle(Theme.faint)
                                TextEditor(text: $d.body).font(.scaled(size: 12.5)).scrollContentBackground(.hidden).padding(6).frame(height: 110)
                                    .background(Theme.inset, in: RoundedRectangle(cornerRadius: Theme.Radius.md)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.input))
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7).opacity(d.include ? 1 : 0.5)
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.lineMuted).frame(height: 1) }
                    }
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.line))
            }
        }
    }

    private func load() async {
        guard let n = run.prNumber, let rec = run.review else { ready = true; return }
        await state.loadPRDetail(n)
        let plan = ReviewInline.plan(rec.findings, diffs: state.prPatches[n] ?? [])
        drafts = plan.inline; general = plan.general
        body_ = ReviewInline.body(rec, inlineCount: drafts.count, general: general); lastAuto = body_
        ready = true
    }
}
