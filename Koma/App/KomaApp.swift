//
//  KomaApp.swift
//  Koma
//

import SwiftUI

@main
struct KomaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(AppModel.shared)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                AppModel.shared.handleAppDidBecomeActive()
            }
        }
    }
}
