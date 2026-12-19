import Cocoa
import SwiftUI

// MARK: - Shared Design Tokens (Obsidian Studio Craft — uniform 1px borders only)
enum SettingsTheme {
    static let canvasBg = Color(red: 0.067, green: 0.071, blue: 0.086)
    static let sidebarBg = Color(red: 0.086, green: 0.092, blue: 0.114)
    static let cardBg = Color(red: 0.106, green: 0.114, blue: 0.141)
    static let cardElevatedBg = Color(red: 0.133, green: 0.143, blue: 0.176)
    static let inputBg = Color(red: 0.075, green: 0.080, blue: 0.102)
    static let hairline = Color.white.opacity(0.085)
    static let inputBorder = Color.white.opacity(0.12)

    static let textPrimary = Color.white.opacity(0.94)
    static let textSecondary = Color.white.opacity(0.58)
    static let textMuted = Color.white.opacity(0.38)

    static let accentSky = Color(red: 0.36, green: 0.70, blue: 1.0)
    static let accentViolet = Color(red: 0.65, green: 0.54, blue: 0.99)
    static let accentEmerald = Color(red: 0.24, green: 0.84, blue: 0.58)
    static let accentAmber = Color(red: 0.98, green: 0.75, blue: 0.24)
    static let accentCoral = Color(red: 0.97, green: 0.44, blue: 0.44)
}

// MARK: - Window Controller (Preserves Public API for ConsuelaApp & ConsuelaPlugins)
final class ConsuelaSettingsWindowController: NSWindowController, NSWindowDelegate {
    let store: ConsuelaSettingsStore

    init(backendURL: String, onCharactersChanged: @escaping () -> Void) {
        let store = ConsuelaSettingsStore(backendURL: backendURL, onCharactersChanged: onCharactersChanged)
        self.store = store

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 670),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Consuela Settings"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 840, height: 580)
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(red: 0.067, green: 0.071, blue: 0.086, alpha: 1.0)
        win.center()

        let hosting = NSHostingController(rootView: ConsuelaSettingsRootView(store: store))
        win.contentViewController = hosting

        super.init(window: win)
        win.delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndRefresh() {
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        store.refreshAll()
    }

    func reloadCharactersList() {
        store.reloadCharacters()
    }

    func windowWillClose(_ notification: Notification) {
        store.stopVoiceDemo()
    }
}

// MARK: - Root Shell (Sidebar + Active Canvas)
struct ConsuelaSettingsRootView: View {
    @ObservedObject var store: ConsuelaSettingsStore

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebarView(store: store)
                .frame(width: 218)

            Rectangle()
                .fill(SettingsTheme.hairline)
                .frame(width: 1)

            ZStack {
                SettingsTheme.canvasBg.ignoresSafeArea()
                switch store.selectedTab {
                case .connections:
                    ConnectionsTabView(store: store)
                case .characters:
                    CharactersGalleryTabView(store: store)
                case .agents:
                    CarnivoreAgentsTabView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 880, idealWidth: 960, minHeight: 610, idealHeight: 660)
    }
}

// MARK: - Left Sidebar
private struct SettingsSidebarView: View {
    @ObservedObject var store: ConsuelaSettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top Brand Header (clears macOS traffic lights)
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SettingsTheme.accentSky.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(SettingsTheme.accentSky.opacity(0.28), lineWidth: 1)
                        )
                        .frame(width: 34, height: 34)
                    if let first = store.characters.first,
                       let img = store.spriteImage(for: first.idlePath) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 28, height: 28)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(SettingsTheme.accentSky)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Consuela")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(SettingsTheme.textPrimary)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(store.backendOnline ? SettingsTheme.accentEmerald : SettingsTheme.accentCoral)
                            .frame(width: 6, height: 6)
                        Text(store.backendOnline ? "Engine Ready" : "Offline")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(SettingsTheme.textSecondary)
                    }
                }
                Spacer()
            }
            .padding(.top, 38)
            .padding(.horizontal, 16)
            .padding(.bottom, 22)

            // Navigation Items
            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    SidebarNavRow(
                        tab: tab,
                        isSelected: store.selectedTab == tab,
                        badge: badgeText(for: tab)
                    ) {
                        withAnimation(.easeOut(duration: 0.15)) {
                            store.selectedTab = tab
                        }
                        if tab == .agents && store.cvAgents.isEmpty && store.cvEnabled {
                            store.fetchCarnivoreAgents(useFormFields: false)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Bottom Keychain Badge
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 12))
                        .foregroundColor(SettingsTheme.accentEmerald)
                    Text("Keychain Protected")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(SettingsTheme.textSecondary)
                }
                Text("All tokens & API keys stay in macOS Keychain — never saved to JSON.")
                    .font(.system(size: 10.5))
                    .foregroundColor(SettingsTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.03))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(SettingsTheme.hairline, lineWidth: 1)
                    )
            )
            .padding(12)
        }
        .background(SettingsTheme.sidebarBg)
    }

    private func badgeText(for tab: SettingsTab) -> String? {
        switch tab {
        case .connections:
            return "\(store.activeConnectionsCount)/2"
        case .characters:
            return store.characters.isEmpty ? nil : "\(store.characters.count)"
        case .agents:
            return store.pinnedCharactersCount > 0 ? "\(store.pinnedCharactersCount)" : nil
        }
    }
}

private struct SidebarNavRow: View {
    let tab: SettingsTab
    let isSelected: Bool
    let badge: String?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(isSelected ? SettingsTheme.accentSky : SettingsTheme.textSecondary)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? SettingsTheme.textPrimary : SettingsTheme.textSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer()
                if let badge = badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(isSelected ? SettingsTheme.accentSky : SettingsTheme.textMuted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(isSelected ? SettingsTheme.accentSky.opacity(0.16) : Color.white.opacity(0.06))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.white.opacity(0.09)
                            : (isHovered ? Color.white.opacity(0.04) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isSelected ? Color.white.opacity(0.10) : Color.clear, lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Tab 1: Connections (Airy, Progressive-Disclosure Cards)
struct ConnectionsTabView: View {
    @ObservedObject var store: ConsuelaSettingsStore
    @State private var showSetupGuide = false
    @State private var showHaHelp = false
    @State private var showCvHelp = false
    @State private var showCvAdvanced = false
    @State private var showAiKeys = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Header Row
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Connections")
                                .font(.system(size: 21, weight: .bold))
                                .foregroundColor(SettingsTheme.textPrimary)
                            Text("Enable Home Assistant, Carnivore, or both. Turn off anything you don't use.")
                                .font(.system(size: 12.5))
                                .foregroundColor(SettingsTheme.textSecondary)
                        }
                        Spacer()
                        Button {
                            showSetupGuide.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "questionmark.circle")
                                Text("Setup Guide")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SettingsTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(SettingsTheme.cardBg)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(SettingsTheme.hairline, lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showSetupGuide, arrowEdge: .bottom) {
                            SetupGuidePopover()
                        }
                    }
                    .padding(.top, 24)

                    // 1. Home Assistant Card
                    IntegrationCard(
                        icon: "house.fill",
                        iconTint: SettingsTheme.accentSky,
                        title: "Home Assistant",
                        subtitle: "Direct local smart-home control",
                        isEnabled: $store.haEnabled,
                        statusPill: haStatusPill
                    ) {
                        VStack(spacing: 10) {
                            HStack(spacing: 12) {
                                LabeledTextFieldRow(
                                    label: "Server URL",
                                    placeholder: "http://homeassistant.local:8123",
                                    text: $store.haUrl
                                )
                                LabeledSecureFieldRow(
                                    label: "Access Token",
                                    placeholder: store.hasHaToken ? "Blank = keep saved" : "Paste Long-Lived Token",
                                    text: $store.haTokenInput,
                                    savedBadge: store.hasHaToken ? store.haTokenSource : nil
                                )
                            }

                            HStack(spacing: 10) {
                                Button {
                                    store.testHA()
                                } label: {
                                    HStack(spacing: 6) {
                                        if store.haTestState == .testing {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Image(systemName: "antenna.radiowaves.left.and.right")
                                                .font(.system(size: 11.5))
                                        }
                                        Text("Test Connection")
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(SecondaryPillButtonStyle())
                                .disabled(store.haTestState == .testing)

                                Button {
                                    showHaHelp.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "info.circle")
                                        Text("Where do I get a token?")
                                    }
                                    .font(.system(size: 11.5))
                                    .foregroundColor(SettingsTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                                .popover(isPresented: $showHaHelp, arrowEdge: .bottom) {
                                    TokenHelpPopover(
                                        title: "Home Assistant Access Token",
                                        steps: [
                                            "Open your Home Assistant web UI.",
                                            "Click your Profile icon in the bottom-left sidebar.",
                                            "Open the Security tab → scroll to Long-Lived Access Tokens.",
                                            "Click Create Token, name it Consuela, and paste it here."
                                        ]
                                    )
                                }

                                Spacer()
                                ConnectionResultInline(state: store.haTestState)
                            }
                            .padding(.top, 2)
                        }
                    }

                    // 2. Carnivore MCP Card
                    IntegrationCard(
                        icon: "terminal.fill",
                        iconTint: SettingsTheme.accentViolet,
                        title: "Carnivore MCP",
                        subtitle: "Route character requests to your Carnivore agents",
                        isEnabled: $store.cvEnabled,
                        statusPill: cvStatusPill
                    ) {
                        VStack(spacing: 10) {
                            HStack(spacing: 12) {
                                LabeledTextFieldRow(
                                    label: "MCP URL",
                                    placeholder: "http://127.0.0.1:8000/mcp",
                                    text: $store.cvUrl
                                )
                                LabeledSecureFieldRow(
                                    label: "MCP Token",
                                    placeholder: store.hasCvToken ? "Blank = keep saved" : "cmcp_...",
                                    text: $store.cvTokenInput,
                                    savedBadge: store.hasCvToken ? store.cvTokenSource : nil
                                )
                            }

                            if showCvAdvanced {
                                HStack(spacing: 12) {
                                    LabeledTextFieldRow(
                                        label: "Default Project",
                                        placeholder: "Home",
                                        text: $store.cvProject
                                    )
                                    LabeledTextFieldRow(
                                        label: "Default Profile",
                                        placeholder: "antigravity",
                                        text: $store.cvProfile
                                    )
                                }
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }

                            HStack(spacing: 10) {
                                Button {
                                    store.testCarnivore()
                                } label: {
                                    HStack(spacing: 6) {
                                        if store.cvTestState == .testing {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Image(systemName: "antenna.radiowaves.left.and.right")
                                                .font(.system(size: 11.5))
                                        }
                                        Text("Test Connection")
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(SecondaryPillButtonStyle())
                                .disabled(store.cvTestState == .testing)

                                Button {
                                    store.selectedTab = .agents
                                    if store.cvAgents.isEmpty {
                                        store.fetchCarnivoreAgents(useFormFields: true)
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "link")
                                            .font(.system(size: 11))
                                        Text(store.pinnedCharactersCount > 0 ? "Agent Links (\(store.pinnedCharactersCount))" : "Link Agents")
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 10))
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(SecondaryPillButtonStyle(tint: SettingsTheme.accentViolet))

                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showCvAdvanced.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text("Defaults")
                                        Image(systemName: showCvAdvanced ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    .font(.system(size: 11.5))
                                    .foregroundColor(SettingsTheme.textMuted)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    showCvHelp.toggle()
                                } label: {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 12.5))
                                        .foregroundColor(SettingsTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                                .help("How to mint a Carnivore MCP token")
                                .popover(isPresented: $showCvHelp, arrowEdge: .bottom) {
                                    TokenHelpPopover(
                                        title: "Carnivore MCP Token",
                                        steps: [
                                            "Open Carnivore → Settings → Sessions & Agents.",
                                            "Under MCP Server, click Mint Token with write scope.",
                                            "Paste the cmcp_... token here and click Test Connection.",
                                            "Use the Agent Links tab to pin any Carnivore agent per character."
                                        ]
                                    )
                                }

                                Spacer()
                                ConnectionResultInline(state: store.cvTestState)
                            }
                            .padding(.top, 2)
                        }
                    }

                    // 3. AI & Speech Keys (Compact Collapsible Card)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAiKeys.toggle()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(SettingsTheme.accentEmerald.opacity(0.14))
                                        .frame(width: 34, height: 34)
                                    Image(systemName: "waveform.and.mic")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(SettingsTheme.accentEmerald)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("AI Router & Speech Keys")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(SettingsTheme.textPrimary)
                                    Text(aiSummarySubtitle)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(SettingsTheme.textSecondary)
                                }
                                Spacer()
                                StatusPill(
                                    text: store.hasOrKey ? "Configured" : "Needs OpenRouter Key",
                                    color: store.hasOrKey ? SettingsTheme.accentEmerald : SettingsTheme.accentAmber
                                )
                                Image(systemName: showAiKeys ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(SettingsTheme.textMuted)
                                    .padding(.leading, 4)
                            }
                            .padding(16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if showAiKeys || !store.hasOrKey {
                            Rectangle()
                                .fill(SettingsTheme.hairline)
                                .frame(height: 1)
                                .padding(.horizontal, 16)

                            VStack(spacing: 12) {
                                HStack(spacing: 12) {
                                    LabeledSecureFieldRow(
                                        label: "OpenRouter API Key",
                                        placeholder: store.hasOrKey ? "Saved — blank to keep" : "sk-or-...",
                                        text: $store.orKeyInput,
                                        savedBadge: store.hasOrKey ? store.orKeySource : nil
                                    )
                                    LabeledTextFieldRow(
                                        label: "Router Model",
                                        placeholder: "google/gemini-2.5-flash-lite",
                                        text: $store.orModel
                                    )
                                }
                                LabeledSecureFieldRow(
                                    label: "Deepgram Flux Key (Optional)",
                                    placeholder: store.hasDgKey ? "Saved — blank to keep (~260ms EOT)" : "Optional — leave blank to use Apple on-device STT",
                                    text: $store.dgKeyInput,
                                    savedBadge: store.hasDgKey ? "Keychain" : nil
                                )
                            }
                            .padding(16)
                            .transition(.opacity)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SettingsTheme.cardBg)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SettingsTheme.hairline, lineWidth: 1)
                            )
                    )
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 24)
            }
            .scrollContentBackground(.hidden)
            .background(SettingsTheme.canvasBg)

            // Sticky Bottom Save Bar
            Rectangle().fill(SettingsTheme.hairline).frame(height: 1)
            HStack(spacing: 12) {
                if !store.saveMessage.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: store.saveIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(store.saveIsError ? SettingsTheme.accentCoral : SettingsTheme.accentEmerald)
                        Text(store.saveMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(store.saveIsError ? SettingsTheme.accentCoral : SettingsTheme.textSecondary)
                    }
                } else {
                    Text("Changes apply live without restarting.")
                        .font(.system(size: 11.5))
                        .foregroundColor(SettingsTheme.textMuted)
                }
                Spacer()
                Button {
                    store.saveConfig()
                } label: {
                    HStack(spacing: 6) {
                        if store.isSaving {
                            ProgressView().controlSize(.small)
                        }
                        Text(store.isSaving ? "Applying..." : "Save & Apply")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                }
                .buttonStyle(PrimaryAccentButtonStyle())
                .keyboardShortcut("s", modifiers: .command)
                .disabled(store.isSaving)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(SettingsTheme.sidebarBg.opacity(0.9))
        }
    }

    private var haStatusPill: (String, Color) {
        if !store.haEnabled { return ("Disabled", SettingsTheme.textMuted) }
        switch store.haTestState {
        case .connected(let msg): return (msg, SettingsTheme.accentEmerald)
        case .failed: return ("Unreachable", SettingsTheme.accentCoral)
        case .testing: return ("Testing...", SettingsTheme.accentSky)
        case .idle:
            return store.hasHaToken ? ("Ready", SettingsTheme.accentEmerald) : ("Needs Token", SettingsTheme.accentAmber)
        }
    }

    private var cvStatusPill: (String, Color) {
        if !store.cvEnabled { return ("Disabled", SettingsTheme.textMuted) }
        switch store.cvTestState {
        case .connected(let msg): return (msg, SettingsTheme.accentEmerald)
        case .failed: return ("Unreachable", SettingsTheme.accentCoral)
        case .testing: return ("Testing...", SettingsTheme.accentViolet)
        case .idle:
            return store.hasCvToken ? ("Ready", SettingsTheme.accentEmerald) : ("Needs Token", SettingsTheme.accentAmber)
        }
    }

    private var aiSummarySubtitle: String {
        let shortModel = store.orModel.split(separator: "/").last.map(String.init) ?? store.orModel
        let stt = store.hasDgKey ? "Deepgram Flux" : "Apple STT"
        return "\(shortModel) · \(stt)"
    }
}

// MARK: - Reusable Crafted Components
struct IntegrationCard<Content: View>: View {
    let icon: String
    let iconTint: Color
    let title: String
    let subtitle: String
    @Binding var isEnabled: Bool
    let statusPill: (String, Color)
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(iconTint.opacity(isEnabled ? 0.16 : 0.08))
                        .frame(width: 34, height: 34)
                    Image(systemName: icon)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(isEnabled ? iconTint : SettingsTheme.textMuted)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(isEnabled ? SettingsTheme.textPrimary : SettingsTheme.textSecondary)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(SettingsTheme.textMuted)
                }

                Spacer()

                StatusPill(text: statusPill.0, color: statusPill.1)

                Toggle("", isOn: Binding(
                    get: { isEnabled },
                    set: { newVal in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isEnabled = newVal
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            if isEnabled {
                Rectangle()
                    .fill(SettingsTheme.hairline)
                    .frame(height: 1)
                    .padding(.horizontal, 16)

                content()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsTheme.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isEnabled ? Color.white.opacity(0.10) : SettingsTheme.hairline, lineWidth: 1)
                )
        )
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(color == SettingsTheme.textMuted ? SettingsTheme.textSecondary : color)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(color.opacity(0.12))
                .overlay(Capsule().stroke(color.opacity(0.22), lineWidth: 1))
        )
    }
}

private struct ConnectionResultInline: View {
    let state: ConnectionCheckState

    var body: some View {
        switch state {
        case .idle, .testing:
            EmptyView()
        case .connected(let msg):
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(SettingsTheme.accentEmerald)
                Text(msg)
                    .foregroundColor(SettingsTheme.accentEmerald)
                    .lineLimit(1)
            }
            .font(.system(size: 11.5, weight: .medium))
        case .failed(let msg):
            HStack(spacing: 5) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(SettingsTheme.accentCoral)
                Text(msg)
                    .foregroundColor(SettingsTheme.accentCoral)
                    .lineLimit(1)
            }
            .font(.system(size: 11.5, weight: .medium))
        }
    }
}

struct LabeledTextFieldRow: View {
    let label: String
    let placeholder: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(SettingsTheme.textSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(SettingsTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SettingsTheme.inputBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(SettingsTheme.inputBorder, lineWidth: 1)
                        )
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LabeledSecureFieldRow: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    let savedBadge: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(SettingsTheme.textSecondary)
                Spacer()
                if let badge = savedBadge {
                    HStack(spacing: 4) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 9))
                        Text(badge)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(SettingsTheme.accentEmerald.opacity(0.9))
                }
            }
            SecureField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(SettingsTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SettingsTheme.inputBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(SettingsTheme.inputBorder, lineWidth: 1)
                        )
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SetupGuidePopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick Setup Modes")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(SettingsTheme.textPrimary)
            guideRow(icon: "house.fill", color: SettingsTheme.accentSky, title: "Home Assistant Only", detail: "Toggle Home Assistant on and Carnivore off for instant local smart-home voice control.")
            guideRow(icon: "terminal.fill", color: SettingsTheme.accentViolet, title: "Carnivore Only", detail: "Toggle Carnivore on and Home Assistant off to drive your AI agents by voice.")
            guideRow(icon: "bolt.fill", color: SettingsTheme.accentEmerald, title: "Both (Recommended)", detail: "Smart-home commands hit HA directly (~600ms); everything else routes to each character's linked Carnivore agent.")
        }
        .padding(16)
        .frame(width: 310)
    }

    private func guideRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 18, height: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct TokenHelpPopover: View {
    let title: String
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(idx + 1).")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(SettingsTheme.accentSky)
                        .frame(width: 14, alignment: .trailing)
                    Text(step)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(15)
        .frame(width: 300)
    }
}

// MARK: - Custom Button Styles
struct PrimaryAccentButtonStyle: ButtonStyle {
    var color: Color = SettingsTheme.accentSky

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(Color.black.opacity(0.9))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color.opacity(configuration.isPressed ? 0.78 : 1.0))
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct SecondaryPillButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let fg = tint ?? SettingsTheme.textPrimary
        let bg = tint?.opacity(configuration.isPressed ? 0.22 : 0.14) ?? Color.white.opacity(configuration.isPressed ? 0.12 : 0.07)
        let border = tint?.opacity(0.32) ?? Color.white.opacity(0.11)
        return configuration.label
            .foregroundColor(fg)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(bg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(border, lineWidth: 1)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
