//
//  Ghost_MilkApp.swift
//  Ghost Milk
//

import SwiftUI

@main
struct Ghost_MilkApp: App {
    @StateObject private var app = AppController()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .preferredColorScheme(.dark)
        }
    }
}
