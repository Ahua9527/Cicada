import CicadaCore
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
final class NotchNotificationViewModel: ObservableObject {
    enum Status: Equatable {
        case closed
        case opened
    }

    @Published private(set) var status: Status = .closed
    @Published private(set) var payload: NotchNotificationPayload?
    @Published var deviceNotchRect: CGRect = .zero
    @Published var screenRect: CGRect = .zero

    let spacing: CGFloat = 16
    let cornerRadius: CGFloat = 16
    let openedSize: CGSize = .init(width: 600, height: 160)
    let animation: Animation = .interactiveSpring(
        duration: 0.5,
        extraBounce: 0.25,
        blendDuration: 0.125
    )

    var onDismiss: (() -> Void)?
    var onPairingDecision: ((PendingPairingRequest, Bool) -> Void)?

    func showNotification(_ payload: NotchNotificationPayload) {
        self.payload = payload
        status = .opened
    }

    func dismissNotification() {
        payload = nil
        status = .closed
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    func clearNotificationIfNeeded() {
        if payload != nil || status == .opened {
            dismissNotification()
        }
    }
}
