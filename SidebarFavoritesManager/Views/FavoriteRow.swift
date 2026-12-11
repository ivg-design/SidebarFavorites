import SwiftUI

struct FavoriteRow: View {
    let favorite: Favorite
    let inSidebar: Bool     // coordinator.boundItems[favorite.id] != nil
    let isAdopted: Bool     // favorite.sidebarProvenance == .adopted
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onToggle: () -> Void
    let onReveal: () -> Void
    /// Moves the row one place in Finder's sidebar: -1 up, +1 down. Spacers only -
    /// a blank row gives Finder nothing to drag.
    var onMove: ((Int) -> Void)? = nil

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            // Icon
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.1))
                    .frame(width: 40, height: 40)

                iconImage
                    .font(.system(size: 20))
                    .foregroundColor(.accentColor)
            }

            // Info
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(favorite.listTitle)
                        .font(.headline)
                    if favorite.mode == .advanced {
                        Text("BOTH ICONS")
                            // Hovering reveals the row's action buttons, and
                            // SwiftUI answered the tighter HStack by wrapping
                            // the chip onto a second line. The chip is two words
                            // and always fits - it just has to be told it is not
                            // the flexible one.
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.5)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .overlay(
                                Capsule().strokeBorder(Color.accentColor.opacity(0.6))
                            )
                            .foregroundColor(.accentColor)
                            .help("The folder keeps its own icon; a Finder Sync helper draws the sidebar glyph")
                    }
                }

                // A spacer's path is the app's own bookkeeping, not the user's.
                if !favorite.isSpacer {
                    Text(favorite.folderPath)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            // Status and actions — every row shares the same three right-hand
            // columns (move chevrons, status/hover actions, toggle) so chevrons
            // align vertically across managed, spacer, and unmanaged rows.
            if let onMove {
                SidebarMoveButtons(enabled: inSidebar, onMove: onMove)
            }

            // The status and the hover actions share one slot, sized to a fixed
            // minimum width and swapped by opacity, so nothing shifts on hover.
            ZStack(alignment: .trailing) {
                statusIndicator
                    .opacity(isHovering ? 0 : 1)

                HStack(spacing: 8) {
                    // A spacer has no folder worth revealing and nothing to edit.
                    if !favorite.isSpacer {
                        Button(action: onReveal) {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("Reveal in Finder")

                        Button(action: onEdit) {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Edit")
                    }

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.red)
                    .help("Delete")
                }
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .accessibilityHidden(!isHovering)
            }
            .frame(minWidth: 74, alignment: .trailing)

            // Enable/disable toggle
            Toggle("", isOn: Binding(
                get: { favorite.enabled },
                set: { _ in onToggle() }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(isHovering ? Color(NSColor.selectedContentBackgroundColor).opacity(0.3) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        let dot = HStack(spacing: 4) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.caption)
                .foregroundColor(.secondary)
        }

        if isAdopted {
            dot.help("This row was already in your sidebar. Removing this favorite restores its normal icon but keeps the row.")
        } else {
            dot
        }
    }

    private var statusColor: Color {
        if !favorite.enabled {
            return .gray
        }
        return inSidebar ? .green : .orange
    }

    private var statusText: String {
        if !favorite.enabled {
            return "Disabled"
        }
        return inSidebar ? "In Sidebar" : "Not in Sidebar"
    }

    @ViewBuilder
    private var iconImage: some View {
        if favorite.isSpacer {
            // Its real glyph is blank by design; show what it is instead.
            Image(systemName: "rectangle.dashed")
        } else if favorite.iconType == .custom, let svgPath = favorite.customSVGPath {
            let url = ConfigManager.shared.customIconURL(relativePath: svgPath)
            SVGThumbnailView(
                url: url,
                size: 36,
                iconScale: CGFloat(favorite.effectiveIconScale)
            )
        } else {
            Image(systemName: favorite.iconValue)
        }
    }
}

struct SidebarMoveButtons: View {
    let enabled: Bool
    let onMove: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: { onMove(-1) }) {
                Image(systemName: "chevron.up")
            }
            .help("Move up one place in Finder's sidebar")

            Button(action: { onMove(1) }) {
                Image(systemName: "chevron.down")
            }
            .help("Move down one place in Finder's sidebar")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!enabled)
    }
}

/// A native or user-added Finder Favorites row that is not yet managed by
/// SidebarFavorites Manager. Shown muted in the main list so users see the
/// full Finder order and can adopt/manage any item with one click.
struct UnmanagedSidebarRow: View {
    let item: SidebarItem
    let onManage: () -> Void
    let onReveal: () -> Void
    let onMove: (Int) -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.1))
                    .frame(width: 40, height: 40)

                Image(systemName: "folder")
                    .font(.system(size: 20))
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.headline)
                    .foregroundColor(.secondary)

                if let location = item.location {
                    Text(location)
                        .font(.caption)
                        .foregroundColor(.secondary.opacity(0.8))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            SidebarMoveButtons(enabled: true, onMove: onMove)

            ZStack(alignment: .trailing) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text("Finder")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .opacity(isHovering ? 0 : 1)

                HStack(spacing: 8) {
                    if item.location != nil {
                        Button(action: onReveal) {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("Reveal in Finder")

                        Button(action: onManage) {
                            Image(systemName: "plus.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(.accentColor)
                        .help("Assign a custom icon in SidebarFavorites")
                    }
                }
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .accessibilityHidden(!isHovering)
            }
            .frame(minWidth: 74, alignment: .trailing)

            // Reserve exact switch width so move chevrons align with managed rows.
            Toggle("", isOn: .constant(false))
                .toggleStyle(.switch)
                .labelsHidden()
                .hidden()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(isHovering ? Color(NSColor.selectedContentBackgroundColor).opacity(0.3) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }
}

#Preview {
    VStack(spacing: 0) {
        FavoriteRow(
            favorite: Favorite(name: "GitHub", folderPath: "~/github", iconValue: "folder.fill.badge.gearshape"),
            inSidebar: true,
            isAdopted: false,
            onEdit: {},
            onDelete: {},
            onToggle: {},
            onReveal: {}
        )
        Divider()
        FavoriteRow(
            favorite: Favorite(name: "Documents", folderPath: "~/Documents", iconValue: "doc.fill"),
            inSidebar: true,
            isAdopted: true,
            onEdit: {},
            onDelete: {},
            onToggle: {},
            onReveal: {}
        )
        Divider()
        FavoriteRow(
            favorite: Favorite(name: "Projects", folderPath: "~/Projects", iconValue: "star.fill", enabled: false),
            inSidebar: false,
            isAdopted: false,
            onEdit: {},
            onDelete: {},
            onToggle: {},
            onReveal: {}
        )
    }
    .frame(width: 400)
}
