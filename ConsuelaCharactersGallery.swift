import Cocoa
import SwiftUI

// MARK: - Tab 2: Modular Character Plugin Gallery (with Portrait Stage & Voice Demo)
struct CharactersGalleryTabView: View {
    @ObservedObject var store: ConsuelaSettingsStore

    private let columns = [
        GridItem(.adaptive(minimum: 200, maximum: 255), spacing: 14, alignment: .top)
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Top Header & Action Toolbar
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Characters")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(SettingsTheme.textPrimary)
                    Text("Preview voices, export `.consuelachar` bundles, or import plugins from friends.")
                        .font(.system(size: 12.5))
                        .foregroundColor(SettingsTheme.textSecondary)
                }
                Spacer()
                Button {
                    store.importCharacterPanel()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Import")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(PrimaryAccentButtonStyle())

                Button {
                    store.createTemplateDialog()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("New Template")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(SecondaryPillButtonStyle())

                Button {
                    store.openPluginsFolder()
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(SecondaryPillButtonStyle())
                .help("Open Plugins Folder in Finder")
            }
            .padding(.top, 24)
            .padding(.horizontal, 26)
            .padding(.bottom, 16)

            // Status toast banner (only when active)
            if !store.charBannerMessage.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: store.charBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(store.charBannerIsError ? SettingsTheme.accentCoral : SettingsTheme.accentEmerald)
                    Text(store.charBannerMessage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(SettingsTheme.textPrimary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        store.charBannerMessage = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(SettingsTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill((store.charBannerIsError ? SettingsTheme.accentCoral : SettingsTheme.accentEmerald).opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke((store.charBannerIsError ? SettingsTheme.accentCoral : SettingsTheme.accentEmerald).opacity(0.28), lineWidth: 1)
                        )
                )
                .padding(.horizontal, 26)
                .padding(.bottom, 12)
            }

            // Character Gallery Grid
            ScrollView {
                if store.characters.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading characters...")
                            .font(.system(size: 12.5))
                            .foregroundColor(SettingsTheme.textMuted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(store.characters) { char in
                            CharacterGalleryCard(
                                char: char,
                                portrait: store.spriteImage(for: char.idlePath),
                                pinnedAgent: store.characterAgents[char.id],
                                isPlaying: store.playingCharId == char.id,
                                isLoadingDemo: store.loadingDemoCharId == char.id,
                                onToggleVoice: { store.toggleVoiceDemo(for: char) },
                                onExport: { store.exportCharacter(char) },
                                onDelete: { store.deleteCharacter(char) },
                                onLinkAgent: { store.openAgentLinks(for: char.id) }
                            )
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 2)
                    .padding(.bottom, 26)
                }
            }
            .scrollContentBackground(.hidden)
            .background(SettingsTheme.canvasBg)
        }
    }
}

// MARK: - Single Character Gallery Card
private struct CharacterGalleryCard: View {
    let char: CharacterItem
    let portrait: NSImage?
    let pinnedAgent: PinnedAgentInfo?
    let isPlaying: Bool
    let isLoadingDemo: Bool
    let onToggleVoice: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void
    let onLinkAgent: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Stage Portrait Header
            ZStack {
                // Soft radial signature glow
                RadialGradient(
                    colors: [
                        char.accentColor.opacity(isPlaying ? 0.34 : (isHovered ? 0.24 : 0.16)),
                        SettingsTheme.canvasBg.opacity(0.45)
                    ],
                    center: .center,
                    startRadius: 8,
                    endRadius: 128
                )

                // Character Cartoon Portrait
                if let img = portrait {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 132)
                        .shadow(color: Color.black.opacity(0.45), radius: 10, x: 0, y: 6)
                        .scaleEffect(isPlaying ? 1.04 : (isHovered ? 1.02 : 1.0))
                        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isPlaying)
                        .animation(.easeOut(duration: 0.18), value: isHovered)
                        .padding(.top, 10)
                        .padding(.bottom, 6)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "person.crop.square")
                            .font(.system(size: 36, weight: .light))
                            .foregroundColor(char.accentColor.opacity(0.7))
                        Text("No idle.png")
                            .font(.system(size: 10.5))
                            .foregroundColor(SettingsTheme.textMuted)
                    }
                }

                // Top-left & Top-right floating chips
                VStack {
                    HStack {
                        // Voice Ref indicator
                        HStack(spacing: 4) {
                            Image(systemName: char.hasVoiceRef ? "waveform" : "speaker.wave.2")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(char.hasVoiceRef ? "Custom Voice" : "Default Voice")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(SettingsTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.42))
                                .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
                        )

                        Spacer()

                        Text(char.builtin ? "Built-in" : "Plugin")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(char.builtin ? SettingsTheme.textSecondary : char.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(Color.black.opacity(0.42))
                                    .overlay(
                                        Capsule().stroke(
                                            char.builtin ? Color.white.opacity(0.10) : char.accentColor.opacity(0.35),
                                            lineWidth: 1
                                        )
                                    )
                            )
                    }
                    Spacer()
                }
                .padding(10)
            }
            .frame(height: 150)
            .clipped()

            Rectangle()
                .fill(SettingsTheme.hairline)
                .frame(height: 1)

            // Card Details & Controls
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(char.name)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(SettingsTheme.textPrimary)
                        .lineLimit(1)
                    Text(char.subtitle.isEmpty ? "Custom character plugin" : char.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(SettingsTheme.textSecondary)
                        .lineLimit(1)
                }

                // Wake phrase & Carnivore link chips
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9.5))
                            .foregroundColor(char.accentColor)
                        Text("\"\(char.primaryWakePhrase)\"")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(SettingsTheme.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                            )
                    )

                    Button(action: onLinkAgent) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(pinnedAgent != nil ? SettingsTheme.accentEmerald : SettingsTheme.textMuted)
                                .frame(width: 5.5, height: 5.5)
                            Text(pinnedAgent?.label ?? "Auto agent")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(pinnedAgent != nil ? SettingsTheme.textPrimary : SettingsTheme.textMuted)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(pinnedAgent != nil ? SettingsTheme.accentEmerald.opacity(0.11) : Color.white.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(
                                            pinnedAgent != nil ? SettingsTheme.accentEmerald.opacity(0.28) : Color.white.opacity(0.08),
                                            lineWidth: 1
                                        )
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Configure Carnivore agent link for \(char.name)")

                    Spacer(minLength: 0)
                }

                // Action Row: Voice Demo + Export + Delete
                HStack(spacing: 8) {
                    Button(action: onToggleVoice) {
                        HStack(spacing: 6) {
                            if isLoadingDemo {
                                ProgressView().controlSize(.small)
                            } else if isPlaying {
                                EqualizerBarsView(color: char.accentColor)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10.5))
                            }
                            Text(isLoadingDemo ? "Synthesizing..." : (isPlaying ? "Stop Demo" : "Voice Demo"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundColor(isPlaying ? char.accentColor : SettingsTheme.textPrimary)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isPlaying ? char.accentColor.opacity(0.18) : Color.white.opacity(0.075))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(isPlaying ? char.accentColor.opacity(0.45) : Color.white.opacity(0.11), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingDemo)

                    Button(action: onExport) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SettingsTheme.textSecondary)
                            .frame(width: 32, height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.055))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Export \(char.name) as .consuelachar")

                    if !char.builtin {
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(SettingsTheme.accentCoral)
                                .frame(width: 32, height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(SettingsTheme.accentCoral.opacity(0.10))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(SettingsTheme.accentCoral.opacity(0.25), lineWidth: 1)
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Delete custom plugin")
                    }
                }
            }
            .padding(14)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SettingsTheme.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            isPlaying
                                ? char.accentColor.opacity(0.55)
                                : (isHovered ? char.accentColor.opacity(0.32) : SettingsTheme.hairline),
                            lineWidth: 1
                        )
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(isHovered ? 0.34 : 0.18), radius: isHovered ? 12 : 6, x: 0, y: 4)
        .offset(y: isHovered ? -2 : 0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Animated Mini Equalizer Bars (Voice Demo Playing Indicator)
private struct EqualizerBarsView: View {
    let color: Color
    @State private var phase = false

    var body: some View {
        HStack(spacing: 2) {
            Capsule().fill(color).frame(width: 2.5, height: phase ? 12 : 5)
            Capsule().fill(color).frame(width: 2.5, height: phase ? 6 : 13)
            Capsule().fill(color).frame(width: 2.5, height: phase ? 11 : 4)
        }
        .frame(height: 13)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.35).repeatForever(autoreverses: true)) {
                phase = true
            }
        }
    }
}
