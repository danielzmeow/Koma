//
//  KomaNotice.swift
//  Koma
//
//  Unified cross-platform floating notice & undo toast foundation for iOS and macOS.
//

import Combine
import SwiftUI

nonisolated enum KomaTiming {
    static let copyFeedbackDuration: Duration = .seconds(1.5)
}

enum KomaNoticeTone: Equatable, Sendable {
    case info
    case success
    case warning
    case error
    case busy
}

struct KomaNoticeAction: Equatable {
    let id: UUID
    let title: String
    let handler: @MainActor () -> Void

    init(
        id: UUID = UUID(),
        title: String,
        handler: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.handler = handler
    }

    static func == (lhs: KomaNoticeAction, rhs: KomaNoticeAction) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title
    }
}

struct KomaNotice: Identifiable, Equatable {
    let id: UUID
    let tone: KomaNoticeTone
    let title: String
    let detail: String?
    let action: KomaNoticeAction?
    let duration: Duration?
    let dismissible: Bool

    init(
        id: UUID = UUID(),
        tone: KomaNoticeTone,
        title: String,
        detail: String? = nil,
        action: KomaNoticeAction? = nil,
        duration: Duration? = nil,
        dismissible: Bool = true
    ) {
        self.id = id
        self.tone = tone
        self.title = title
        self.detail = detail
        self.action = action
        self.duration = duration
        self.dismissible = dismissible
    }
}

@MainActor
final class KomaNoticeCenter: ObservableObject {
    static let shared = KomaNoticeCenter()

    // Keep the active camera instruction or cancellable task visible while
    // short-lived feedback (including Undo) comes and goes beneath it.
    @Published private var persistent: KomaNotice?
    @Published private var transient: KomaNotice?
    var current: KomaNotice? { transient ?? persistent }
    var visibleNotices: [KomaNotice] { [persistent, transient].compactMap { $0 } }

    private var dismissTask: Task<Void, Never>?

    init() {}

    func post(_ notice: KomaNotice) {
        let isPersistent = notice.duration == nil
        let existing = isPersistent ? persistent : transient
        let sameID = existing?.id == notice.id
        let sameMetadata = sameID
            && existing?.tone == notice.tone
            && existing?.title == notice.title
            && existing?.detail == notice.detail
            && existing?.dismissible == notice.dismissible
            && existing?.duration == notice.duration
            && existing?.action?.title == notice.action?.title

        if isPersistent {
            if transient?.id == notice.id { dismiss(id: notice.id) }
            persistent = notice
        } else if let duration = notice.duration {
            if persistent?.id == notice.id { persistent = nil }
            transient = notice
            if !sameID || existing?.duration != duration {
                dismissTask?.cancel()
                let noticeID = notice.id
                dismissTask = Task { [weak self] in
                    do { try await Task.sleep(for: duration) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.dismiss(id: noticeID)
                }
            }
        }
        guard !sameMetadata else { return }

        var announcement = notice.title
        if let detail = notice.detail, !detail.isEmpty {
            announcement += ". \(detail)"
        }
        let actionChanged = !sameID || existing?.action?.title != notice.action?.title
        if actionChanged, let action = notice.action {
            announcement += ". " + String(localized: "\(action.title) available")
        }
        AccessibilityNotification.Announcement(announcement).post()
    }

    func performAction(for id: UUID) {
        guard let action = visibleNotices.first(where: { $0.id == id })?.action else { return }
        dismiss(id: id)
        action.handler()
    }

    func dismiss(id: UUID? = nil) {
        if id == nil || persistent?.id == id { persistent = nil }
        if id == nil || transient?.id == id {
            dismissTask?.cancel()
            dismissTask = nil
            transient = nil
        }
    }

    func showSuccess(_ title: String, detail: String? = nil, duration: Duration = .seconds(2.8)) {
        post(KomaNotice(tone: .success, title: title, detail: detail, duration: duration))
    }

    func showInfo(_ title: String, detail: String? = nil, duration: Duration = .seconds(2.8)) {
        post(KomaNotice(tone: .info, title: title, detail: detail, duration: duration))
    }

    func showWarning(
        _ title: String,
        detail: String? = nil,
        action: KomaNoticeAction? = nil,
        duration: Duration = .seconds(5.0)
    ) {
        post(KomaNotice(tone: .warning, title: title, detail: detail, action: action, duration: duration))
    }

    func showError(
        _ title: String,
        detail: String? = nil,
        action: KomaNoticeAction? = nil,
        duration: Duration = .seconds(6.0)
    ) {
        post(KomaNotice(tone: .error, title: title, detail: detail, action: action, duration: duration))
    }

    func showUndo(
        _ title: String,
        detail: String? = nil,
        undoTitle: String = String(localized: "Undo"),
        duration: Duration = .seconds(5.0),
        onUndo: @escaping @MainActor () -> Void
    ) {
        post(
            KomaNotice(
                tone: .info,
                title: title,
                detail: detail,
                action: KomaNoticeAction(title: undoTitle, handler: onUndo),
                duration: duration
            )
        )
    }
}

struct KomaInvertedSpinner: View {
    var size: CGFloat = 14
    var lineWidth: CGFloat = 2
    var color: Color = .komaPrimaryButtonFg

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let degrees = reduceMotion
                ? -90.0
                : (context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.85) / 0.85) * 360.0

            ZStack {
                Circle()
                    .stroke(color.opacity(0.24), lineWidth: lineWidth)

                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(
                        color,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(degrees))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct KomaToastPill: View {
    let notice: KomaNotice
    let onAction: () -> Void
    let onDismiss: () -> Void

    private var borderColor: Color {
        switch notice.tone {
        case .warning: return Color.komaWaitingOnPrimary.opacity(0.45)
        case .error: return Color.komaAlertOnPrimary.opacity(0.50)
        case .info, .success, .busy: return Color.komaHairline
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        HStack(spacing: 10) {
            leadingIndicator

            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .lineLimit(notice.dismissible ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail = notice.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.komaPrimaryButtonFg.opacity(0.76))
                        .lineLimit(2)
                }
            }

            if let action = notice.action {
                Button(action: onAction) {
                    Text(action.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.komaPrimaryButtonBg)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.komaPrimaryButtonFg, in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, notice.action == nil ? 16 : 7)
        .padding(.vertical, notice.action == nil ? 10 : 7)
        .background(Color.komaPrimaryButtonBg, in: shape)
        .overlay(shape.strokeBorder(borderColor, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.20), radius: 14, y: 6)
        .geometryGroup()
        .compositingGroup()
        .contentShape(shape)
        .onTapGesture {
            if notice.dismissible {
                onDismiss()
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch notice.tone {
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.komaActiveOnPrimary)
        case .info:
            Image(systemName: "info.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.komaActiveOnPrimary)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.komaWaitingOnPrimary)
        case .error:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.komaAlertOnPrimary)
        case .busy:
            KomaInvertedSpinner()
        }
    }
}

private struct KomaToastTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .scaleEffect(phase.isIdentity ? 1 : 0.96, anchor: .top)
            .offset(y: phase.isIdentity ? 0 : -10)
    }
}

struct KomaToastHost: ViewModifier {
    @ObservedObject var center: KomaNoticeCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var topPadding: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    ForEach(center.visibleNotices) { notice in
                        KomaToastPill(
                            notice: notice,
                            onAction: {
                                center.performAction(for: notice.id)
                            },
                            onDismiss: {
                                center.dismiss(id: notice.id)
                            }
                        )
                        .transition(
                            reduceMotion
                                ? AnyTransition.opacity
                                : AnyTransition(KomaToastTransition())
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.horizontal, 16)
                .padding(.top, topPadding)
                .animation(
                    reduceMotion
                        ? .easeInOut(duration: 0.16)
                        : .snappy(duration: 0.22, extraBounce: 0),
                    value: center.visibleNotices.map(\.id)
                )
                .zIndex(999)
            }
    }
}

extension View {
    @MainActor
    func komaToastHost(_ center: KomaNoticeCenter? = nil, topPadding: CGFloat = 10) -> some View {
        modifier(KomaToastHost(center: center ?? .shared, topPadding: topPadding))
    }
}
