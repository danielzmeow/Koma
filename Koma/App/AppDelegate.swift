//
//  AppDelegate.swift
//  Koma
//
//  Boots the shared AppModel at launch. Critically, this runs even when iOS
//  relaunches the app into the background for CoreBluetooth state restoration,
//  so the central manager is recreated with the same restore identifier.
//

import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppModel.shared.boot()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            application.registerForRemoteNotifications()
        }
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        AppModel.shared.terminate()
    }
}
