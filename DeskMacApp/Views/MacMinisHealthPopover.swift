import DeskCore
import SwiftUI

/// Per-machine health detail, opened from the header strip's mini dots.
struct MacMinisHealthPopover: View {
    let machines: [MachineTelemetry]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mac Minis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                let online = machines.filter(\.reachable).count
                Text("\(online)/\(machines.count) online")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(online == machines.count && online > 0 ? palette.working : palette.waiting)
            }

            if machines.isEmpty {
                Text("Waiting for fleet telemetry...")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(machines) { machine in
                        machineRow(machine)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(palette.surface)
    }

    private func machineRow(_ machine: MachineTelemetry) -> some View {
        let statusColor = machine.reachable ? palette.color(for: machine.health) : palette.blocked
        let ramText = machine.memFreeGb.map { String(format: "%.1f GB", $0) } ?? "--"
        let diskText: String = {
            guard let d = machine.diskFreeGb else { return "--" }
            return String(format: "%.0f GB", d)
        }()
        let loadCpuText: String = {
            let load = machine.load1m.map { String(format: "%.1f", $0) } ?? "--"
            if let cpus = machine.cpus, cpus > 0 { return "\(load) / \(cpus)c" }
            return load
        }()
        let workCountText: String = {
            var parts: [String] = []
            if let jobs = machine.jobs, jobs > 0 { parts.append("\(jobs) job\(jobs == 1 ? "" : "s")") }
            if let suites = machine.suites, suites > 0 { parts.append("\(suites) suite\(suites == 1 ? "" : "s")") }
            if let c = machine.containers, c > 0 { parts.append("\(c) ctr") }
            return parts.isEmpty ? "Idle" : parts.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(machine.label)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                if machine.isLocal {
                    Text("CONTROLLER")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }
                Spacer()
                Text(machine.reachable ? machine.health.rawValue.uppercased() : "OFFLINE")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(statusColor)
            }

            HStack(spacing: 12) {
                miniStat("Load / CPU", value: loadCpuText)
                miniStat("RAM Free", value: ramText)
                miniStat("Disk Free", value: diskText)
                miniStat("Work", value: workCountText)
            }

            if !machine.runningWork.isEmpty {
                Text(machine.runningWork.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(2)
            }

            if let err = machine.error, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func miniStat(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1.5) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
