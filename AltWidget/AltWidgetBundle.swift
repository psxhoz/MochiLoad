//
//  AltWidgetBundle.swift
//  AltWidgetExtension
//
//  Created by Riley Testut on 8/22/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

import SwiftUI
import WidgetKit

@main
struct AltWidgetBundle: WidgetBundle
{
    var body: some Widget {
        AppDetailWidget()
        
        IconLockScreenWidget()
        TextLockScreenWidget()
        
        ActiveAppsWidget()
        
        // MochiLoad: "Refreshing apps" on the lock screen and Dynamic Island.
        MochiRefreshActivityWidget()
        
        // MochiLoad: pairing code in the Dynamic Island and on the lock screen.
        MochiPairingActivityWidget()
        
        // MochiLoad: "Refresh Apps" button in Control Center (iOS 18+).
        if #available(iOSApplicationExtension 18.0, *)
        {
            MochiRefreshControl()
        }
    }
}
