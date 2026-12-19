import Cocoa
import SwiftUI

// MARK: - Tab 3: Per-Character Carnivore Agent Liaison Browser
struct CarnivoreAgentsTabView: View {
    @ObservedObject var store: ConsuelaSettingsStore
    @State private var expandedCompanies: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Agent Links")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(SettingsTheme.textPrimary)
                    Text("Pin a permanent Carnivore agent to each character. Asleep agents wake automatically.")
                        .font(.system(size: 12.5))
                        .foregroundColor(SettingsTheme.textSecondary)
                }
                Spacer()
                Button {
                    let hasUrl = !store.cvUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    store.fetchCarnivoreAgents(useFormFields: hasUrl)
                } label: {
                    HStack(spacing: 5) {
                        if store.isLoadingAgents {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text("Refresh")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(SecondaryPillButtonStyle())
                .disabled(store.isLoadingAgents)

                Button {
                    store.presentNewAgentSheet()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .bold))
                        Text("New Agent")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(PrimaryAccentButtonStyle(color: SettingsTheme.accentViolet))
                .disabled(!store.cvEnabled || store.cvProjects.isEmpty)
            }
            .padding(.top, 24)
            .padding(.horizontal, 26)
            .padding(.bottom, 14)

            // Character Avatar Strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.characters) { char in
                        CharacterSelectorPill(
                            char: char,
                            avatar: store.spriteImage(for: char.idlePath),
                            isSelected: store.selectedCharId == char.id,
                            pinnedLabel: store.characterAgents[char.id]?.label
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                store.selectedCharId = char.id
                            }
                        }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 2)
            }
            .padding(.bottom, 12)

            // Active Liaison Hero Card
            ActiveLiaisonCard(
                character: store.selectedCharacter,
                avatar: store.selectedCharacter.flatMap { store.spriteImage(for: $0.idlePath) },
                pin: store.selectedPin,
                onClearPin: { store.clearAgentPin() }
            )
            .padding(.horizontal, 26)
            .padding(.bottom, 12)

            // Split Workspace: Company/Project Rail + Searchable Agent Cards
            HStack(spacing: 0) {
                // Left Company -> Project Tree Rail
                companyProjectTreeRail
                    .frame(width: 214)

                Rectangle()
                    .fill(SettingsTheme.hairline)
                    .frame(width: 1)

                // Right Agent Cards List
                agentCardsPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(SettingsTheme.cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(SettingsTheme.hairline, lineWidth: 1)
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 26)
            .padding(.bottom, 12)

            // Compact Footer Status Line
            HStack(spacing: 8) {
                if !store.agentStatusMessage.isEmpty {
                    Circle()
                        .fill(store.agentStatusIsError ? SettingsTheme.accentCoral : SettingsTheme.accentEmerald)
                        .frame(width: 6, height: 6)
                    Text(store.agentStatusMessage)
                        .font(.system(size: 11.5))
                        .foregroundColor(store.agentStatusIsError ? SettingsTheme.accentCoral : SettingsTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if store.selectedProjectName != "__all__" {
                    Text("Filtered to \(store.selectedProjectName)")
                        .font(.system(size: 11))
                        .foregroundColor(SettingsTheme.textMuted)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 14)
        }
        .sheet(isPresented: $store.showNewAgentSheet) {
            CreateCarnivoreAgentSheet(store: store)
        }
    }

    // MARK: - Left Company -> Project Hierarchy Rail
    private var companyProjectTreeRail: some View {
        VStack(spacing: 0) {
            HStack {
                Text("COMPANIES & PROJECTS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundColor(SettingsTheme.textMuted)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 8)

            Rectangle().fill(SettingsTheme.hairline).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // All Agents root item
                    TreeFilterRow(
                        icon: "square.grid.2x2",
                        title: "All Projects",
                        count: store.cvAgents.count,
                        isSelected: store.selectedCompanyId == "__all__" && store.selectedProjectName == "__all__",
                        indent: 0
                    ) {
                        store.selectedCompanyId = "__all__"
                        store.selectedProjectName = "__all__"
                    }
                    .padding(.top, 4)

                    ForEach(store.cvCompanies) { comp in
                        let compProjects = store.cvProjects.filter { $0.companyId == comp.id }
                        let compAgentsCount = store.cvAgents.filter { $0.companyId == comp.id }.count
                        let isExpanded = expandedCompanies.contains(comp.id) || store.selectedCompanyId == comp.id
                        let isCompSelected = store.selectedCompanyId == comp.id && store.selectedProjectName == "__all__"

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if expandedCompanies.contains(comp.id) {
                                            expandedCompanies.remove(comp.id)
                                        } else {
                                            expandedCompanies.insert(comp.id)
                                        }
                                    }
                                } label: {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(SettingsTheme.textMuted)
                                        .frame(width: 14, height: 18)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        if store.selectedCompanyId == comp.id && store.selectedProjectName == "__all__" {
                                            if expandedCompanies.contains(comp.id) {
                                                expandedCompanies.remove(comp.id)
                                            } else {
                                                expandedCompanies.insert(comp.id)
                                            }
                                        } else {
                                            expandedCompanies.insert(comp.id)
                                            store.selectedCompanyId = comp.id
                                            store.selectedProjectName = "__all__"
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "building.2.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(isCompSelected ? SettingsTheme.accentViolet : SettingsTheme.textMuted)
                                        Text(comp.name)
                                            .font(.system(size: 12, weight: isCompSelected ? .semibold : .medium))
                                            .foregroundColor(isCompSelected ? SettingsTheme.textPrimary : SettingsTheme.textSecondary)
                                            .lineLimit(1)
                                        Spacer(minLength: 2)
                                        if compAgentsCount > 0 {
                                            Text("\(compAgentsCount)")
                                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                                .foregroundColor(SettingsTheme.textMuted)
                                        }
                                    }
                                    .padding(.vertical, 5)
                                    .padding(.trailing, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.leading, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isCompSelected ? SettingsTheme.accentViolet.opacity(0.16) : Color.clear)
                            )

                            if isExpanded {
                                ForEach(compProjects) { proj in
                                    let pCount = store.cvAgents.filter {
                                        $0.project.caseInsensitiveCompare(proj.name) == .orderedSame
                                    }.count
                                    let isProjSelected = store.selectedProjectName.caseInsensitiveCompare(proj.name) == .orderedSame
                                    TreeFilterRow(
                                        icon: "folder.fill",
                                        title: proj.name,
                                        count: pCount,
                                        isSelected: isProjSelected,
                                        indent: 16
                                    ) {
                                        store.selectedCompanyId = comp.id
                                        store.selectedProjectName = proj.name
                                    }
                                }
                            }
                        }
                        .padding(.top, 4)
                    }

                    // Projects without a matching company entry (if any)
                    let knownCompanyIds = Set(store.cvCompanies.map(\.id))
                    let orphanProjects = store.cvProjects.filter { !knownCompanyIds.contains($0.companyId) }
                    if !orphanProjects.isEmpty {
                        Text("OTHER PROJECTS")
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.5)
                            .foregroundColor(SettingsTheme.textMuted)
                            .padding(.leading, 10)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                        ForEach(orphanProjects) { proj in
                            let pCount = store.cvAgents.filter {
                                $0.project.caseInsensitiveCompare(proj.name) == .orderedSame
                            }.count
                            TreeFilterRow(
                                icon: "folder.fill",
                                title: proj.name,
                                count: pCount,
                                isSelected: store.selectedProjectName.caseInsensitiveCompare(proj.name) == .orderedSame,
                                indent: 6
                            ) {
                                store.selectedCompanyId = "__all__"
                                store.selectedProjectName = proj.name
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
            }
        }
        .background(SettingsTheme.sidebarBg.opacity(0.55))
    }

    // MARK: - Right Searchable Agent Cards Pane
    private var agentCardsPane: some View {
        VStack(spacing: 0) {
            // Search Bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundColor(SettingsTheme.textMuted)
                TextField("Search agents, projects, or providers...", text: $store.agentSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(SettingsTheme.textPrimary)
                if !store.agentSearchText.isEmpty {
                    Button {
                        store.agentSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(SettingsTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                Text("\(store.filteredAgents.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundColor(SettingsTheme.textMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(SettingsTheme.inputBg.opacity(0.65))

            Rectangle().fill(SettingsTheme.hairline).frame(height: 1)

            // Agent Rows
            if !store.cvEnabled {
                emptyPaneState(
                    icon: "bolt.slash.fill",
                    title: "Carnivore MCP is Disabled",
                    subtitle: "Enable Carnivore in the Connections tab to browse and link agents."
                )
            } else if store.isLoadingAgents && store.cvAgents.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading live Carnivore agents...")
                        .font(.system(size: 12.5))
                        .foregroundColor(SettingsTheme.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.filteredAgents.isEmpty && store.selectedProjectName == "__all__" {
                emptyPaneState(
                    icon: "magnifyingglass",
                    title: store.cvAgents.isEmpty ? "No Agents Loaded" : "No Matching Agents",
                    subtitle: store.cvAgents.isEmpty
                        ? "Click Refresh or test your Carnivore connection in Connections."
                        : "Try clearing the search filter or pick another project."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        let pinnedSid = store.selectedPin?.sessionId ?? ""
                        ForEach(store.filteredAgents) { ag in
                            AgentRowCard(
                                agent: ag,
                                isPinned: !pinnedSid.isEmpty && pinnedSid == ag.id,
                                onPin: { store.pinAgent(ag) }
                            )
                        }

                        // Inline '+ New Agent...' row when browsing a specific project
                        if store.selectedProjectName != "__all__" && !store.selectedProjectName.isEmpty {
                            Button {
                                store.presentNewAgentSheet(preselectedProject: store.selectedProjectName)
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(SettingsTheme.accentViolet.opacity(0.16))
                                            .frame(width: 28, height: 28)
                                        Image(systemName: "plus")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(SettingsTheme.accentViolet)
                                    }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("Create New Agent in \(store.selectedProjectName)...")
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundColor(SettingsTheme.accentViolet)
                                        Text("Pick AI provider + name, auto-create in Carnivore, and pin immediately")
                                            .font(.system(size: 11))
                                            .foregroundColor(SettingsTheme.textMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(SettingsTheme.accentViolet.opacity(0.75))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(SettingsTheme.accentViolet.opacity(0.08))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .stroke(SettingsTheme.accentViolet.opacity(0.26), lineWidth: 1)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func emptyPaneState(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .light))
                .foregroundColor(SettingsTheme.textMuted)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(SettingsTheme.textSecondary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundColor(SettingsTheme.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Character Avatar Selector Pill
private struct CharacterSelectorPill: View {
    let char: CharacterItem
    let avatar: NSImage?
    let isSelected: Bool
    let pinnedLabel: String?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(char.accentColor.opacity(isSelected ? 0.24 : 0.12))
                        .frame(width: 28, height: 28)
                    if let img = avatar {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 24)
                    } else {
                        Text(String(char.name.prefix(1)))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(char.accentColor)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(char.name)
                        .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                        .foregroundColor(isSelected ? SettingsTheme.textPrimary : SettingsTheme.textSecondary)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(pinnedLabel != nil ? SettingsTheme.accentEmerald : SettingsTheme.textMuted)
                            .frame(width: 5, height: 5)
                        Text(pinnedLabel ?? "Auto")
                            .font(.system(size: 10))
                            .foregroundColor(pinnedLabel != nil ? SettingsTheme.accentEmerald : SettingsTheme.textMuted)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? SettingsTheme.cardElevatedBg : (isHovered ? SettingsTheme.cardBg : SettingsTheme.cardBg.opacity(0.6)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isSelected ? char.accentColor.opacity(0.55) : SettingsTheme.hairline, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Active Liaison Hero Banner
private struct ActiveLiaisonCard: View {
    let character: CharacterItem?
    let avatar: NSImage?
    let pin: PinnedAgentInfo?
    let onClearPin: () -> Void

    var body: some View {
        let accent = character?.accentColor ?? SettingsTheme.accentViolet
        let name = character?.name ?? "Character"

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(accent.opacity(0.32), lineWidth: 1)
                    )
                    .frame(width: 38, height: 38)
                if let img = avatar {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                } else {
                    Image(systemName: "person.fill")
                        .foregroundColor(accent)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(name)'s Liaison")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(SettingsTheme.textMuted)
                    if pin != nil {
                        Text("PINNED")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(SettingsTheme.accentEmerald)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(SettingsTheme.accentEmerald.opacity(0.15)))
                    }
                }
                if let pin = pin {
                    HStack(spacing: 6) {
                        Text(pin.label)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(SettingsTheme.textPrimary)
                        Text("·")
                            .foregroundColor(SettingsTheme.textMuted)
                        Text(pin.scopeBreadcrumb)
                            .font(.system(size: 12))
                            .foregroundColor(SettingsTheme.textSecondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("Auto-managed default — pick any agent below to pin permanently")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(SettingsTheme.textSecondary)
                }
            }

            Spacer()

            if pin != nil {
                Button("Unpin", action: onClearPin)
                    .font(.system(size: 11.5, weight: .medium))
                    .buttonStyle(SecondaryPillButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SettingsTheme.cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(pin != nil ? SettingsTheme.accentEmerald.opacity(0.28) : SettingsTheme.hairline, lineWidth: 1)
                )
        )
    }
}

// MARK: - Left Tree Row
private struct TreeFilterRow: View {
    let icon: String
    let title: String
    let count: Int
    let isSelected: Bool
    let indent: CGFloat
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                    .foregroundColor(isSelected ? SettingsTheme.accentSky : SettingsTheme.textMuted)
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? SettingsTheme.textPrimary : SettingsTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundColor(isSelected ? SettingsTheme.accentSky : SettingsTheme.textMuted)
                }
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 8)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? SettingsTheme.accentSky.opacity(0.16)
                            : (isHovered ? Color.white.opacity(0.04) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Single Agent Row Card
private struct AgentRowCard: View {
    let agent: CarnivoreAgentItem
    let isPinned: Bool
    let onPin: () -> Void
    @State private var isHovered = false

    private var statusColor: Color {
        if agent.isActive { return SettingsTheme.accentEmerald }
        if agent.isSleeping { return SettingsTheme.accentAmber }
        return SettingsTheme.accentSky
    }

    var body: some View {
        Button(action: onPin) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: statusColor.opacity(0.55), radius: 3)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.label)
                            .font(.system(size: 13, weight: isPinned ? .bold : .semibold))
                            .foregroundColor(SettingsTheme.textPrimary)
                            .lineLimit(1)
                        if !agent.agentType.isEmpty {
                            Text(agent.agentType)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(SettingsTheme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.white.opacity(0.07)))
                        }
                    }
                    HStack(spacing: 5) {
                        let scope = [agent.companyName, agent.project].filter { !$0.isEmpty }.joined(separator: " › ")
                        if !scope.isEmpty {
                            Text(scope)
                                .foregroundColor(SettingsTheme.textSecondary)
                                .lineLimit(1)
                            Text("·")
                                .foregroundColor(SettingsTheme.textMuted)
                        }
                        Text(agent.statusLabel)
                            .foregroundColor(agent.isSleeping ? SettingsTheme.accentAmber.opacity(0.9) : SettingsTheme.textMuted)
                    }
                    .font(.system(size: 11))
                }

                Spacer(minLength: 8)

                if isPinned {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                        Text("Linked")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundColor(SettingsTheme.accentEmerald)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(SettingsTheme.accentEmerald.opacity(0.14))
                            .overlay(Capsule().stroke(SettingsTheme.accentEmerald.opacity(0.32), lineWidth: 1))
                    )
                } else {
                    Text("Pin")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(isHovered ? SettingsTheme.textPrimary : SettingsTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(isHovered ? SettingsTheme.accentViolet.opacity(0.24) : Color.white.opacity(0.06))
                                .overlay(
                                    Capsule().stroke(
                                        isHovered ? SettingsTheme.accentViolet.opacity(0.45) : Color.white.opacity(0.09),
                                        lineWidth: 1
                                    )
                                )
                        )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isPinned
                            ? SettingsTheme.accentEmerald.opacity(0.08)
                            : (isHovered ? SettingsTheme.cardElevatedBg : Color.white.opacity(0.025))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(
                                isPinned
                                    ? SettingsTheme.accentEmerald.opacity(0.32)
                                    : (isHovered ? Color.white.opacity(0.14) : SettingsTheme.hairline),
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Modal Sheet: Create & Pin New Carnivore Agent
private struct CreateCarnivoreAgentSheet: View {
    @ObservedObject var store: ConsuelaSettingsStore

    var body: some View {
        let charName = store.selectedCharacter?.name ?? store.selectedCharId.capitalized
        let uniqueProjectNames: [String] = {
            var seen = Set<String>()
            var out: [String] = []
            for p in store.cvProjects where !p.name.isEmpty {
                if seen.insert(p.name).inserted { out.append(p.name) }
            }
            if !store.newAgentProject.isEmpty && !seen.contains(store.newAgentProject) {
                out.insert(store.newAgentProject, at: 0)
            }
            return out
        }()

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SettingsTheme.accentViolet.opacity(0.18))
                        .frame(width: 36, height: 36)
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(SettingsTheme.accentViolet)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Carnivore Agent")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(SettingsTheme.textPrimary)
                    Text("Auto-created in Carnivore and pinned to \(charName).")
                        .font(.system(size: 12))
                        .foregroundColor(SettingsTheme.textSecondary)
                }
                Spacer()
            }

            Rectangle().fill(SettingsTheme.hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                // Project Picker
                VStack(alignment: .leading, spacing: 5) {
                    Text("Project")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(SettingsTheme.textSecondary)
                    Picker("", selection: $store.newAgentProject) {
                        ForEach(uniqueProjectNames, id: \.self) { pname in
                            Text(pname).tag(pname)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                // AI Provider / Launch Profile Picker
                VStack(alignment: .leading, spacing: 5) {
                    Text("AI Provider / Launch Profile")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(SettingsTheme.textSecondary)
                    Picker("", selection: $store.newAgentProfileId) {
                        ForEach(store.cvLaunchProfiles) { prof in
                            Text(prof.displayTitle).tag(prof.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                // Agent Name Field
                LabeledTextFieldRow(
                    label: "Agent Name",
                    placeholder: charName,
                    text: $store.newAgentName
                )
            }

            if !store.newAgentError.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(store.newAgentError)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(SettingsTheme.accentCoral)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    store.showNewAgentSheet = false
                }
                .buttonStyle(SecondaryPillButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button {
                    store.createAndPinAgent()
                } label: {
                    HStack(spacing: 6) {
                        if store.isCreatingAgent {
                            ProgressView().controlSize(.small)
                        }
                        Text(store.isCreatingAgent ? "Creating..." : "Create & Pin")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                .buttonStyle(PrimaryAccentButtonStyle(color: SettingsTheme.accentViolet))
                .keyboardShortcut(.defaultAction)
                .disabled(store.isCreatingAgent)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 420)
        .background(SettingsTheme.cardBg)
        .preferredColorScheme(.dark)
    }
}
