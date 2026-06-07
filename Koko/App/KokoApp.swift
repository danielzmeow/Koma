//
//  KokoApp.swift
//  Koko
//
//  Created by Vincent Yang on 6/4/26.
//

import SwiftUI

@main
struct KokoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(AppModel.shared)
        }
    }
}
