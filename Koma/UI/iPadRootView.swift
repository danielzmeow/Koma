//
//  iPadRootView.swift
//  Koma
//
//  iPadOS NavigationSplitView root scaffold dedicated to Photo Library
//  management, Photo Journal, USB-C Studio, and Settings, with hardware
//  keyboard shortcuts.
//

import FujiKit
import SwiftUI
import UIKit

enum KomaSidebarDestination: String, Hashable, Identifiable, CaseIterable {
    case transfer
    case journal
    case recipes
    case rawLab
    case filmStats
    case settings

    var id: String { rawValue }

    var correspondingTab: KomaTab {
        switch self {
        case .transfer, .journal: return .transfer
        case .recipes, .rawLab, .filmStats: return .studio
        case .settings: return .settings
        }
    }

    static func defaultDestination(for tab: KomaTab) -> KomaSidebarDestination {
        switch tab {
        case .camera, .transfer: return .transfer
        case .studio: return .recipes
        case .settings: return .settings
        }
    }
}

struct KomaSplitRootView: View {
    @ObservedObject var model: AppModel
    @Binding var selectedTab: KomaTab

    @State private var selection: KomaSidebarDestination? = .transfer
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
        } detail: {
            let active = selection ?? .transfer
            NavigationStack {
                detailView(for: active)
                    .environmentObject(model)
            }
            .id(active)
            .environment(\.komaIsInSplitView, true)
        }
        .navigationSplitViewStyle(.balanced)
        .background {
            keyboardShortcutButtons
        }
        .onAppear {
            if selection?.correspondingTab != selectedTab {
                selection = KomaSidebarDestination.defaultDestination(for: selectedTab)
            }
        }
        .onChange(of: selectedTab) { _, newTab in
            if selection?.correspondingTab != newTab {
                selection = KomaSidebarDestination.defaultDestination(for: newTab)
            }
        }
        .onChange(of: selection) { _, newDestination in
            guard let newDestination else { return }
            if selectedTab != newDestination.correspondingTab {
                selectedTab = newDestination.correspondingTab
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        List(selection: $selection) {
            Section("Library") {
                Label("Library", systemImage: "photo.on.rectangle.angled")
                    .badge(model.transfer.frames.count > 0 ? model.transfer.frames.count : 0)
                    .tag(KomaSidebarDestination.transfer)

                Label("Photo Journal", systemImage: "book.pages")
                    .tag(KomaSidebarDestination.journal)
            }

            Section("Studio") {
                Label("C1–C7 Recipes", systemImage: "slider.horizontal.3")
                    .badge(model.studio.recipes.count > 0 ? model.studio.recipes.count : 0)
                    .tag(KomaSidebarDestination.recipes)

                Label("RAW Lab", systemImage: "wand.and.rays")
                    .tag(KomaSidebarDestination.rawLab)

                Label("Film Stats", systemImage: "chart.bar.xaxis")
                    .tag(KomaSidebarDestination.filmStats)
            }

            Section("App") {
                Label("Settings", systemImage: "gearshape")
                    .tag(KomaSidebarDestination.settings)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Koma")
    }

    // MARK: - Detail Routing

    @ViewBuilder
    private func detailView(for destination: KomaSidebarDestination) -> some View {
        switch destination {
        case .transfer:
            TransferView(transfer: model.transfer, camera: model.camera)
        case .journal:
            PhotoJournal(transfer: model.transfer)
        case .recipes:
            RecipesWorkspaceView()
        case .rawLab:
            RawLabWorkspaceView()
        case .filmStats:
            FilmStatsWorkspaceView()
        case .settings:
            SettingsView()
        }
    }

    // MARK: - Hardware Keyboard Shortcuts

    private var keyboardShortcutButtons: some View {
        Group {
            Button("Library") { selection = .transfer }
                .keyboardShortcut("1", modifiers: .command)
            Button("Photo Journal") { selection = .journal }
                .keyboardShortcut("2", modifiers: .command)
            Button("C1–C7 Recipes") { selection = .recipes }
                .keyboardShortcut("3", modifiers: .command)
            Button("RAW Lab") { selection = .rawLab }
                .keyboardShortcut("4", modifiers: .command)
            Button("Film Stats") { selection = .filmStats }
                .keyboardShortcut("5", modifiers: .command)
            Button("Settings") { selection = .settings }
                .keyboardShortcut(",", modifiers: .command)
        }
        .labelsHidden()
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
