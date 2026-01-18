//
//  AeriallApp.swift
//  Aeriall
//
//  Created by Mahad Qureshi on 1/18/26.
//

import SwiftUI

@main
struct AeriallApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(width: 520, height: 320)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}
