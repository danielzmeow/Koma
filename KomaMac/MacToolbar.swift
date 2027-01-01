//
//  MacToolbar.swift
//  KomaMac
//
//  Single data-driven toolbar renderer shared by every workspace.
//

import SwiftUI

// MARK: - Workspace Toolbar

struct MacWorkspaceToolbar: ToolbarContent {
    let workspace: MacSidebarItem
    let router: MacActionRouter

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(workspace.toolbarActions) { action in
                toolbarItem(for: action)
            }
        }

        if !workspace.overflowActions.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                MacToolbarOverflowMenu(actions: workspace.overflowActions, router: router)
            }
        }

        if workspace.supportsInspector {
            ToolbarItem(placement: .primaryAction) {
                let descriptor = router.descriptor(.toggleInspector)
                Button {
                    router.perform(.toggleInspector)
                } label: {
                    Label(descriptor.title, systemImage: descriptor.systemImage)
                }
                .help(descriptor.help)
                .disabled(!router.isEnabled(.toggleInspector))
            }
        }
    }

    @ViewBuilder
    private func toolbarItem(for action: MacAppAction) -> some View {
        let descriptor = router.descriptor(action)

        if action == .importMenu {
            Button {
                router.toggleImportPopover(at: .toolbar)
            } label: {
                Label(descriptor.title, systemImage: descriptor.systemImage)
            }
            .help(descriptor.help)
            .disabled(!router.isEnabled(action))
            .popover(isPresented: router.importPopoverBinding(for: .toolbar), arrowEdge: .bottom) {
                MacImportPopover(transfer: router.transfer, router: router) {
                    router.commands.importPopoverAnchor = nil
                }
            }
        } else {
            Button {
                router.perform(action)
            } label: {
                Label(descriptor.title, systemImage: descriptor.systemImage)
            }
            .help(descriptor.help)
            .disabled(!router.isEnabled(action))
        }
    }
}

// MARK: - Overflow Menu

private struct MacToolbarOverflowMenu: View {
    let actions: [MacAppAction]
    let router: MacActionRouter

    var body: some View {
        Menu {
            ForEach(actions) { action in
                let descriptor = router.descriptor(action)
                if action == .shareRendered, let url = router.activeRawOutput?.fileURL {
                    ShareLink(item: url) {
                        Label(descriptor.title, systemImage: descriptor.systemImage)
                    }
                    .disabled(!router.isEnabled(action))
                } else {
                    Button {
                        router.perform(action)
                    } label: {
                        Label(descriptor.title, systemImage: descriptor.systemImage)
                    }
                    .disabled(!router.isEnabled(action))
                }
            }
        } label: {
            Label("More Actions", systemImage: "ellipsis.circle")
        }
        .help("More Actions")
    }
}

// MARK: - Unified Import Popover (Sources + Inline Filters)

struct MacImportPopover: View {
    @ObservedObject var transfer: PhotoTransferService
    let router: MacActionRouter
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            importRow(for: .importUSBCamera, subtitle: String(localized: "USB CARD READER mode"))
            importRow(for: .importFolder, subtitle: String(localized: "Or drag & drop into Library"))
            importRow(for: .importPhotos, subtitle: String(localized: "Scan Fujifilm photos"))

            Divider()
                .overlay(Color.komaHairline)
                .padding(.vertical, 4)

            HStack {
                Text("Include")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                filterToggleButton(title: "RAW", isOn: $transfer.includeRAW)
                filterToggleButton(title: String(localized: "Movies"), isOn: $transfer.includeMovies)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)

            HStack {
                Text("Scan Limit")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 2) {
                    limitPill(title: "30", value: 30)
                    limitPill(title: "100", value: 100)
                    limitPill(title: String(localized: "All"), value: nil)
                }
                .padding(2)
                .background(Color.komaMacWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
        }
        .padding(8)
        .frame(width: 320)
        .background(Color.komaMacPaper)
    }

    private func importRow(for action: MacAppAction, subtitle: String) -> some View {
        let descriptor = router.descriptor(action)
        return Button {
            onDismiss()
            router.perform(action)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: descriptor.systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(descriptor.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if let shortcut = descriptor.shortcut {
                    Text(shortcut.label)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(Color.clear)
        .disabled(!router.isEnabled(action))
        .opacity(router.isEnabled(action) ? 1 : 0.45)
        .help(descriptor.help)
    }

    private func filterToggleButton(title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(isOn.wrappedValue ? "\(title) ✓" : title)
                .font(KomaMacFont.mono(10, bold: true))
                .foregroundStyle(isOn.wrappedValue ? Color.komaPrimaryButtonFg : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isOn.wrappedValue ? Color.komaPrimaryButtonBg : Color.komaMacCanvas,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(isOn.wrappedValue ? Color.clear : Color.komaHairline, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private func limitPill(title: String, value: Int?) -> some View {
        let isSelected = transfer.lastCountLimit == value
        return Button {
            transfer.lastCountLimit = value
        } label: {
            Text(title)
                .font(KomaMacFont.mono(10, bold: isSelected))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    isSelected ? Color.komaMacPaper : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}
