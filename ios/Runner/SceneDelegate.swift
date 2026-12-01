import CloudKit
import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  /// A launch from a share invitation carries its metadata here. FlutterSceneDelegate still sets
  /// the scene up first.
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let metadata = connectionOptions.cloudKitShareMetadata {
      PamnotSharePlugin.accept(metadata)
    }
  }

  /// An invitation opened while the app runs. `override`: Swift sees UIWindowSceneDelegate's
  /// methods as members of FlutterSceneDelegate; it does not implement this one, so no super call.
  override func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
    PamnotSharePlugin.accept(cloudKitShareMetadata)
  }
}
