//
//  psstApp.swift
//  psst
//
//  Created by Aidan Wu on 16/10/2026.
//

import SwiftUI

@main
struct psstApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    private var environment: AppEnvironment { appDelegate.environment }

    var body: some Scene {
        // No menu bar icon while hosting unit tests.
        MenuBarExtra("psst", systemImage: "checklist", isInserted: .constant(!environment.isTesting)) {
            PopoverView(store: environment.store, capture: environment.capture,
                        onOpenChange: { environment.capturePill?.list(.menuBar, isOpen: $0) })
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: environment.store, typesafeKey: environment.typesafeKey)
        }
    }
}
