//
//  ThreadsTabBarController.swift
//  Koko
//
//  Native UIKit UITabBarController wrapper enabling icon-only tabs (no text
//  labels) with distinct outline `image` and solid `selectedImage` SF Symbols,
//  so iOS's native Liquid Glass tab bar smoothly transitions outline → fill
//  both on tap and while sliding across tabs.
//

import SwiftUI
import UIKit

/// SwiftUI bridge hosting a genuine UIKit `UITabBarController`.
struct NativeTabContainer<CameraContent: View, ActivityContent: View, SettingsContent: View>: UIViewControllerRepresentable {
    @Binding var selection: KokoTab
    let cameraView: CameraContent
    let activityView: ActivityContent
    let settingsView: SettingsContent

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.delegate = context.coordinator

        let cameraVC = UIHostingController(rootView: AnyView(cameraView))
        cameraVC.tabBarItem = makeIconOnlyItem(
            outline: "camera",
            filled: "camera.fill",
            accessibilityLabel: "Camera",
            tag: 0
        )

        let activityVC = UIHostingController(rootView: AnyView(activityView))
        activityVC.tabBarItem = makeIconOnlyItem(
            outline: "clock",
            filled: "clock.fill",
            accessibilityLabel: "Activity",
            tag: 1
        )

        let settingsVC = UIHostingController(rootView: AnyView(settingsView))
        settingsVC.tabBarItem = makeIconOnlyItem(
            outline: "gearshape",
            filled: "gearshape.fill",
            accessibilityLabel: "Settings",
            tag: 2
        )

        controller.viewControllers = [cameraVC, activityVC, settingsVC]
        controller.selectedIndex = index(for: selection)
        controller.tabBar.tintColor = .label
        controller.tabBar.unselectedItemTintColor = .secondaryLabel
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.selection = $selection

        if let vcs = controller.viewControllers as? [UIHostingController<AnyView>], vcs.count == 3 {
            vcs[0].rootView = AnyView(cameraView)
            vcs[1].rootView = AnyView(activityView)
            vcs[2].rootView = AnyView(settingsView)
        }

        let targetIndex = index(for: selection)
        if controller.selectedIndex != targetIndex {
            controller.selectedIndex = targetIndex
        }
    }

    private func makeIconOnlyItem(
        outline: String,
        filled: String,
        accessibilityLabel: String,
        tag: Int
    ) -> UITabBarItem {
        let outlineConfig = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        let filledConfig = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)

        let item = UITabBarItem(
            title: nil,
            image: UIImage(systemName: outline, withConfiguration: outlineConfig),
            selectedImage: UIImage(systemName: filled, withConfiguration: filledConfig)
        )
        item.tag = tag
        item.accessibilityLabel = accessibilityLabel
        if #unavailable(iOS 26.0) {
            item.imageInsets = UIEdgeInsets(top: 6, left: 0, bottom: -6, right: 0)
        }
        return item
    }

    private func index(for tab: KokoTab) -> Int {
        switch tab {
        case .camera: return 0
        case .activity: return 1
        case .settings: return 2
        }
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var selection: Binding<KokoTab>

        init(selection: Binding<KokoTab>) {
            self.selection = selection
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            let newTab: KokoTab
            switch tabBarController.selectedIndex {
            case 0: newTab = .camera
            case 1: newTab = .activity
            default: newTab = .settings
            }
            if selection.wrappedValue != newTab {
                selection.wrappedValue = newTab
            }
        }
    }
}
