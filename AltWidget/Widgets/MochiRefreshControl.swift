//
//  MochiRefreshControl.swift
//  MochiLoad
//
//  A "Refresh Apps" button for Control Center and the Lock Screen (iOS 18+).
//

import SwiftUI
import WidgetKit
import AppIntents

@available(iOS 18.0, *)
struct MochiRefreshControl: ControlWidget
{
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.psxhoz.MochiLoad.refreshControl") {
            ControlWidgetButton(action: RefreshAllAppsWidgetIntent()) {
                Label("Refresh Apps", systemImage: "arrow.triangle.2.circlepath")
            }
        }
        .displayName("Refresh MochiLoad Apps")
        .description("Refreshes all your sideloaded apps so they keep opening.")
    }
}
