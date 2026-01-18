//
//  ContentView.swift
//  Aeriall
//
//  Created by Mahad Qureshi on 1/18/26.
//

import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var manager = WallpaperManager()
    @State private var toastMessage = ""
    @State private var showToast = false
    @State private var toastWorkItem: DispatchWorkItem?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Aeriall")
                    .font(.title2)
                    .bold()
                Spacer()
            }

            Text(settingsBlurb)
                .font(.callout)
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                WallpaperCard(
                    systemImage: "sun.max.fill",
                    name: manager.lightName,
                    actionLabel: "Use active Aerial",
                    accessibilityLabel: "Use active Aerial for light"
                ) {
                    manager.captureLight()
                }
                WallpaperCard(
                    systemImage: "moon.stars.fill",
                    name: manager.darkName,
                    actionLabel: "Use active Aerial",
                    accessibilityLabel: "Use active Aerial for dark"
                ) {
                    manager.captureDark()
                }
            }
            
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .onAppear {
            manager.refreshStatus()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                manager.refreshStatus()
            }
        }
        .onChange(of: manager.statusToken) { _, _ in
            guard let message = manager.statusMessage else {
                return
            }
            toastMessage = message
            withAnimation(.easeInOut(duration: 0.2)) {
                showToast = true
            }
            toastWorkItem?.cancel()
            let workItem = DispatchWorkItem {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showToast = false
                }
            }
            toastWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
        }
        .overlay(alignment: .bottom) {
            if showToast {
                ToastView(message: toastMessage)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var settingsBlurb: AttributedString {
        var text = AttributedString(
            "Choose a Live Aerial wallpaper in System Settings, then come back to set it for Light or Dark Mode."
        )
        if let range = text.range(of: "System Settings") {
            text[range].link = URL(
                string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"
            )
        }
        return text
    }
}

#Preview {
    ContentView()
}

private struct WallpaperCard: View {
    let systemImage: String
    let name: String
    let actionLabel: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            Image(systemName: systemImage)
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(.primary)
            Text(name)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button(actionLabel, action: action)
                .buttonStyle(.bordered)
                .clipShape(Capsule())
                .accessibilityLabel(accessibilityLabel)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .frame(maxWidth: .infinity)
    }
}

private struct ToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.callout)
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )
            .shadow(radius: 4)
    }
}
