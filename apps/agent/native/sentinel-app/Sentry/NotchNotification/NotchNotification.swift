import CicadaCore
import CicadaUI
import SwiftUI

enum NotchNotificationLevel: String, Codable, Equatable {
    case info
    case success
    case warning
    case error

    static func from(rawValue: String) -> NotchNotificationLevel {
        NotchNotificationLevel(rawValue: rawValue.lowercased()) ?? .info
    }

    var accent: Color {
        switch self {
        case .info:
            Color(red: 0.38, green: 0.66, blue: 1.0)
        case .success:
            CicadaPalette.jadeDarkBright
        case .warning:
            CicadaPalette.amberDark
        case .error:
            CicadaPalette.crimsonBright
        }
    }

    var symbolName: String {
        switch self {
        case .info:
            "info.circle.fill"
        case .success:
            "checkmark.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        case .error:
            "xmark.octagon.fill"
        }
    }
}

struct NotchNotificationPayload: Equatable {
    let level: NotchNotificationLevel
    let title: String
    let message: String?
    let durationMs: Int
    var pairingRequest: PendingPairingRequest? = nil
}

@MainActor
protocol SentinelNotificationRendering: AnyObject {
    func render(_ payload: NotchNotificationPayload)
}

@MainActor
protocol NotchNotificationPresenting: AnyObject {
    func presentNotification(_ payload: NotchNotificationPayload, completion: @escaping () -> Void)
}

struct NotchNotificationCardView: View {
    let payload: NotchNotificationPayload
    let vm: NotchNotificationViewModel

    var body: some View {
        HStack(spacing: DesignMetrics.Spacing.s3) {
            Image(systemName: payload.pairingRequest == nil ? payload.level.symbolName : "iphone")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(payload.level.accent)
                .frame(width: 34, height: 34)
                .background(payload.level.accent.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignMetrics.Radius.sm, style: .continuous)
                        .strokeBorder(payload.level.accent.opacity(0.28), lineWidth: 0.8)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(payload.title)
                    .font(CicadaTypography.cardTitle)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(payload.pairingRequest == nil ? .tail : .middle)

                if let message = payload.message, !message.isEmpty {
                    Text(message)
                        .font(CicadaTypography.caption)
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let request = payload.pairingRequest {
                HStack(spacing: DesignMetrics.Spacing.s2) {
                    Button {
                        vm.onPairingDecision?(request, false)
                    } label: {
                        Text("拒绝").padding(.horizontal, DesignMetrics.Spacing.s3)
                    }
                    .buttonStyle(CicadaSoftPillButtonStyle(isDark: true, height: 30))
                    Button {
                        vm.onPairingDecision?(request, true)
                    } label: {
                        Text("允许控制").padding(.horizontal, DesignMetrics.Spacing.s4)
                    }
                    .buttonStyle(CicadaPrimaryJadeButtonStyle(isDark: true, height: 30))
                }
                .fixedSize()
                .id(request.requestId)
            }
        }
        .padding(.horizontal, DesignMetrics.Spacing.s4)
        .padding(.vertical, DesignMetrics.Spacing.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: vm.cornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: vm.cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [payload.level.accent.opacity(0.38), Color.white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
        )
    }
}
