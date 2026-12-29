import DeskCore
import SwiftUI

struct MacUpdateSheet: View {
    @Bindable var updater: MacUpdateManager
    /// The room on the screen without the menu bar and the Dock.
    var screenHeight: CGFloat = NSScreen.main?.visibleFrame.height ?? 800
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var showChangelog = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            VStack(alignment: .leading, spacing: 14) {
                contentBody
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)

            footerBar
        }
        .frame(width: 680)
        // On a short screen the release notes give way, so the buttons stay in view. 60 is for the title bar of the
        // window that this sheet hangs from.
        .frame(maxHeight: screenHeight - 60)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.canvas)
        .interactiveDismissDisabled(updater.isBusyInstalling)
        .sheet(isPresented: $showChangelog) {
            MacChangelogSheet(installedVersion: updater.currentVersion, incoming: updater.activeRelease)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    private var changelogButton: some View {
        Button("View Full Changelog") { showChangelog = true }
            .buttonStyle(.link)
            .font(.system(size: 12))
            .disabled(updater.isBusyInstalling)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.accent)
            Text("Software Update")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Spacer()
            Text("Installed \(updater.currentDisplayVersion)")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch updater.state {
        case .idle, .checking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking for macOS updates...")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkSecondary)
            }
            .padding(.vertical, 10)

        case .upToDate:
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(palette.working)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Desk is up to date")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("You are running Desk \(updater.currentDisplayVersion).")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
            .padding(.vertical, 6)
            changelogButton

        case .available(let release):
            releaseDetailsView(release)

        case .downloading(let release, let progress):
            releaseDetailsView(release)
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress, total: 1.0)
                    .tint(palette.accent)
                HStack {
                    Text("Downloading \(release.filename)...")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkSecondary)
                }
            }

        case .verifying(let release):
            releaseDetailsView(release)
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                Text("Verifying SHA-256 digest, slices, and signature...")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
            }

        case .installing(let release):
            releaseDetailsView(release)
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                Text("Replacing Desk.app and relaunching...")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.accent)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(palette.blocked)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Update could not be completed")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkSecondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.blocked.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.blocked.opacity(0.32), lineWidth: 1)
                )
            }
        }
    }

    @ViewBuilder
    private func releaseDetailsView(_ release: MacReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Desk \(release.displayVersion)")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text(Self.formattedBytes(release.sizeBytes))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
            }

            HStack(spacing: 12) {
                Label("\(updater.currentDisplayVersion) -> \(release.displayVersion)", systemImage: "arrow.right.circle")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                Spacer()
                Text(release.arch.joined(separator: " + "))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
            }

            Label("Signed release from \(release.sourceDisplayName)", systemImage: "checkmark.seal")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkTertiary)

            ReleaseNotesPanel(notes: release.notes)
                .padding(.vertical, 4)
            changelogButton
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            switch updater.state {
            case .downloading:
                Button("Cancel") {
                    updater.cancelDownload()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Update & Relaunch") {}
                    .buttonStyle(.borderedProminent)
                    .disabled(true)

            case .verifying, .installing:
                Spacer()
                Text("Please wait...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkTertiary)

            case .available:
                Button("Later") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Update & Relaunch") {
                    updater.installAvailableUpdate()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .keyboardShortcut(.defaultAction)

            case .failed:
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                if updater.activeRelease != nil {
                    Button("Try Install Again") {
                        updater.installAvailableUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                } else {
                    Button("Check Again") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                }

            case .upToDate:
                Button("Check Again") {
                    updater.checkForUpdates(userInitiated: true)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .keyboardShortcut(.defaultAction)

            case .idle, .checking:
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private static func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
