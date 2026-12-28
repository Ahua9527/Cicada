import CicadaClientCore
import CicadaIOSUI
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var rootController: CicadaIOSRootViewController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let directory = DeviceDirectory.persistent()
        let authStore = AuthorizationStore()
        let prober = HTTPHealthRouteProber.makeProber()
        let routeSelector = RouteSelector(monitorNetworkChanges: true, prober: prober)
        let client = CicadaControlClient(
            directory: directory,
            authorizationStore: authStore,
            routeSelector: routeSelector
        )
        let pairingManager = PairingManager(
            directory: directory,
            authorizationStore: authStore
        )

        let root = CicadaIOSRootViewController(client: client, pairingManager: pairingManager)
        rootController = root

        let window = UIWindow(windowScene: windowScene)
        window.tintColor = GalleryPalette.jadeMid
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window

        if let incomingURL = connectionOptions.urlContexts.first?.url {
            DispatchQueue.main.async {
                root.handlePairingDeepLink(incomingURL)
            }
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        rootController?.handlePairingDeepLink(url)
    }
}
