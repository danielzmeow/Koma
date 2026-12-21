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
    @EnvironmentObject private var model: AppModel
    @State private var selection: KokoTab = .camera
    #if DEBUG
    @State private var debugColorScheme: ColorScheme? = nil
    #endif

    var body: some View {
        NativeTabContainer(
            selection: $selection,
            cameraView: HomeView(selection: $selection),
            activityView: ActivityView(),
            settingsView: SettingsView()
        )
        .ignoresSafeArea()
        .tint(.primary)
        .onOpenURL { url in
            if url.scheme == "koko" {
                selection = .camera
            }
        }
        #if DEBUG
        .preferredColorScheme(debugColorScheme)
        .overlay(alignment: .bottomTrailing) {
            debugScenarioMenu
                .padding(.trailing, 16)
                .padding(.bottom, 18)
        }
        #endif
    }

    #if DEBUG
    private var debugScenarioMenu: some View {
        Menu {
            Section("Appearance") {
                Button {
                    debugColorScheme = nil
                } label: {
                    if debugColorScheme == nil { Label("System", systemImage: "checkmark") }
                    else { Text("System") }
                }
                Button {
                    debugColorScheme = .light
                } label: {
                    if debugColorScheme == .light { Label("Light Mode", systemImage: "checkmark") }
                    else { Text("Light Mode") }
                }
                Button {
                    debugColorScheme = .dark
                } label: {
                    if debugColorScheme == .dark { Label("Dark Mode", systemImage: "checkmark") }
                    else { Text("Dark Mode") }
                }
            }
            Section("Preview State") {
                ForEach(DebugScenario.allCases) { scenario in
                    Button {
                        model.applyDebugScenario(scenario)
                    } label: {
                        if model.debugScenario == scenario {
                            Label(scenario.rawValue, systemImage: "checkmark")
                        } else {
                            Text(scenario.rawValue)
                        }
                    }
                }
            }
            Section("Actions") {
                Button {
                    model.debugTriggerSyncPulse()
                } label: {
                    Label("Simulate Sync (+1)", systemImage: "location.fill")
                }
                Button {
                    model.debugToggleLocationAuth()
                } label: {
                    Label(
                        model.location.authorization == .authorizedAlways
                            ? "GPS Auth → While Using"
                            : "GPS Auth → Always",
                        systemImage: "lock.shield"
                    )
                }
            }
        } label: {
            Image(systemName: "ladybug.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.debugScenario == .live ? Color.primary : Color.kokoWaiting)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.kokoHairline, lineWidth: 0.75))
        }
    }
    #endif
}
