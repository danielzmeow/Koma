//
//  RootView.swift
//  Koko
//
//  Root tab scaffold: a flat dark canvas with a black tab bar, echoing the
//  minimal layout of first-party camera companion apps.
//

import SwiftUI
import UIKit

enum KokoTab: Hashable {
    case camera, activity, settings
}

struct RootView: View {
    @State private var selection: KokoTab = .camera

    init() {
        // Solid black tab bar to match the flat dark aesthetic.
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor.black
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem { Label("Camera", systemImage: "camera.aperture") }
                .tag(KokoTab.camera)

            ActivityView()
                .tabItem { Label("Activity", systemImage: "dot.radiowaves.up.forward") }
                .tag(KokoTab.activity)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(KokoTab.settings)
        }
        .tint(.white)
        .preferredColorScheme(.dark)
    }
}
