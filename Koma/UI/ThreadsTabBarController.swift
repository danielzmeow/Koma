//
//  ThreadsTabBarController.swift
//  Koma
//
//  Native UIKit UITabBarController wrapper enabling 4 icon-only tabs
//  (Camera, Transfer, Studio, Settings) with distinct outline & solid glyphs.
//

import SwiftUI
import UIKit

struct NativeTabContainer<
    CameraContent: View,
    TransferContent: View,
    StudioContent: View,
    SettingsContent: View,
    AccessoryContent: View
>: UIViewControllerRepresentable {
    @Binding var selection: KomaTab
    let cameraView: CameraContent
    let transferView: TransferContent
    let studioView: StudioContent
    let settingsView: SettingsContent
    let accessoryView: AccessoryContent

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.delegate = context.coordinator

        let cameraVC = UIHostingController(rootView: AnyView(cameraView))
        cameraVC.tabBarItem = makeIconOnlyItem(
            outline: KomaTabIcons.cameraOutline,
            filled: KomaTabIcons.cameraFill,
            accessibilityLabel: String(localized: "Camera"),
            tag: 0
        )

        let transferVC = UIHostingController(rootView: AnyView(transferView))
        transferVC.tabBarItem = makeIconOnlyItem(
            outline: KomaTabIcons.transferOutline,
            filled: KomaTabIcons.transferFill,
            accessibilityLabel: String(localized: "Transfer"),
            tag: 1
        )

        let studioVC = UIHostingController(rootView: AnyView(studioView))
        studioVC.tabBarItem = makeIconOnlyItem(
            outline: KomaTabIcons.studioOutline,
            filled: KomaTabIcons.studioFill,
            accessibilityLabel: String(localized: "Studio"),
            tag: 2
        )

        let settingsVC = UIHostingController(rootView: AnyView(settingsView))
        settingsVC.tabBarItem = makeIconOnlyItem(
            outline: KomaTabIcons.settingsOutline,
            filled: KomaTabIcons.settingsFill,
            accessibilityLabel: String(localized: "Settings"),
            tag: 3
        )

        controller.viewControllers = [cameraVC, transferVC, studioVC, settingsVC]
        controller.selectedIndex = index(for: selection)
        controller.tabBar.tintColor = .label
        controller.tabBar.unselectedItemTintColor = .secondaryLabel

        if #available(iOS 26.0, *) {
            // Adding a child controller here would register a fifth tab.
            // The accessory observes its binding and AppModel in place.
            let content = UIHostingConfiguration {
                accessoryView
                    .environment(\.locale, .current)
            }
                .margins(.all, 0)
                .makeContentView()
            controller.bottomAccessory = UITabAccessory(contentView: content)
        }

        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.selection = $selection

        if let vcs = controller.viewControllers as? [UIHostingController<AnyView>], vcs.count == 4 {
            vcs[0].rootView = AnyView(cameraView)
            vcs[1].rootView = AnyView(transferView)
            vcs[2].rootView = AnyView(studioView)
            vcs[3].rootView = AnyView(settingsView)
        }

        let targetIndex = index(for: selection)
        if controller.selectedIndex != targetIndex {
            controller.selectedIndex = targetIndex
        }
    }

    private func makeIconOnlyItem(
        outline: UIImage,
        filled: UIImage,
        accessibilityLabel: String,
        tag: Int
    ) -> UITabBarItem {
        let item = UITabBarItem(
            title: nil,
            image: outline,
            selectedImage: filled
        )
        item.tag = tag
        item.accessibilityLabel = accessibilityLabel
        if #unavailable(iOS 26.0) {
            item.imageInsets = UIEdgeInsets(top: 6, left: 0, bottom: -6, right: 0)
        }
        return item
    }

    private func index(for tab: KomaTab) -> Int {
        switch tab {
        case .camera: return 0
        case .transfer: return 1
        case .studio: return 2
        case .settings: return 3
        }
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var selection: Binding<KomaTab>

        init(selection: Binding<KomaTab>) {
            self.selection = selection
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            let newTab: KomaTab
            switch tabBarController.selectedIndex {
            case 0: newTab = .camera
            case 1: newTab = .transfer
            case 2: newTab = .studio
            default: newTab = .settings
            }
            if selection.wrappedValue != newTab {
                selection.wrappedValue = newTab
            }
        }
    }
}
