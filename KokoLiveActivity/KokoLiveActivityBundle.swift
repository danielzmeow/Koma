//
//  KokoLiveActivityBundle.swift
//  KokoLiveActivity
//

import SwiftUI
import WidgetKit

@main
struct KokoLiveActivityLauncher {
    static func main() {
        if #available(iOS 18.0, *) {
            KokoLiveActivityBundle18.main()
        } else {
            KokoLiveActivityBundleLegacy.main()
        }
    }
}

@available(iOS 18.0, *)
struct KokoLiveActivityBundle18: WidgetBundle {
    var body: some Widget {
        GeotagLiveActivityWithSmartStack()
    }
}

struct KokoLiveActivityBundleLegacy: WidgetBundle {
    var body: some Widget {
        GeotagLiveActivity()
    }
}
