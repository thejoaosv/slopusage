import SwiftUI

// The settings pages that every device has. `SettingsScreen` shows them on a Mac.

/// A setting's title, with what it does: behind an info icon where there is a pointer, else under it.
struct SettingsRowTitle: View {
    let title: LocalizedStringResource
    let info: LocalizedStringResource

    init(_ title: LocalizedStringResource, info: LocalizedStringResource) {
        self.title = title
        self.info = info
    }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .hoverTooltip(String(localized: info))
        }
        #else
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(info)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        #endif
    }
}

struct SettingsPicker<Value: Hashable>: View {
    let label: LocalizedStringKey
    @Binding var selection: Value
    let options: [(Value, String)]

    init(_ label: LocalizedStringKey, selection: Binding<Value>, options: [(Value, String)]) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        Picker(label, selection: $selection) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
    }
}

struct DisplaySettings: View {
    @Environment(WidgetDataStore.self) private var dataStore
    @Environment(LayoutStore.self) private var layout
    @AppStorage(AppearanceSetting.key) private var appearance = AppearanceSetting.system
    @AppStorage(TimeFormatSetting.key) private var timeFormat = TimeFormatSetting.auto

    var body: some View {
        @Bindable var dataStore = dataStore
        Section("Appearance") {
            SettingsPicker("Theme", selection: $appearance, options: AppearanceSetting.allCases.map { ($0, $0.label) })
                #if os(macOS)
                .onChange(of: appearance) { AppearanceSetting.applyCurrent() }
                #endif
            SettingsPicker("Time Format", selection: $timeFormat, options: TimeFormatSetting.allCases.map { ($0, $0.label) })
        }
        Section("Usage") {
            SettingsPicker("Show Usage As", selection: $dataStore.meterStyle, options: WidgetDisplayMode.allCases.map { ($0, $0.label) })
            SettingsPicker("Reset Times", selection: $dataStore.resetDisplayMode, options: ResetDisplayMode.allCases.map { ($0, $0.label) })
            Toggle(isOn: $dataStore.showsPaceMarks) {
                SettingsRowTitle("Pace Marks", info: "Where usage would be at an even pace")
            }
        }
        Section {
            ForEach(ProviderKind.unifiable, id: \.self) { kind in
                Toggle(isOn: Binding(
                    get: { layout.unifiesAccounts(of: kind) },
                    set: { unifies in withAnimation(Motion.spring) { _ = layout.setUnifiesAccounts(unifies, of: kind) } }
                )) {
                    HStack(spacing: 8) {
                        ProviderIcon(id: kind.rawValue, side: 16, inset: 0.04)
                        Text(kind.displayName)
                    }
                }
            }
        } header: {
            SettingsRowTitle("Unify Accounts", info: "Show usage limits as if all accounts were one")
        }
    }
}

struct AlertSettings<Denied: View>: View {
    let notifications: AppNotifications
    /// What to show while the system keeps notifications off.
    @ViewBuilder let denied: Denied

    @Environment(WidgetDataStore.self) private var dataStore
    @AppStorage(PaceMilestone.critical.settingKey) private var criticalAlert = false
    @AppStorage(PaceMilestone.warning.settingKey) private var warningAlert = false
    @AppStorage(PaceMilestone.burningFast.settingKey) private var burningFastAlert = false
    @AppStorage(PaceMilestone.useItOrLoseIt.settingKey) private var useItOrLoseIt = false
    @State private var isDenied = false

    private static var columnWidth: CGFloat { PanelMetrics.scaled(56) }

    var body: some View {
        @Bindable var dataStore = dataStore
        Section("Thresholds") {
            levelPicker("Warning", severity: .warning, selection: $dataStore.priorityLimits.warning, options: PriorityLimits.warningOptions)
            levelPicker("Critical", severity: .critical, selection: $dataStore.priorityLimits.critical, options: PriorityLimits.criticalOptions)
        }
        Section {
            row("Warning", info: "When a limit turns into a priority", priority: nil, notify: $warningAlert) {
                severityDot(.warning)
            }
            row("Critical", info: "When a limit turns critically low", priority: nil, notify: $criticalAlert) {
                severityDot(.critical)
            }
            row("Burning Fast", info: "Will run out before it resets", priority: $dataStore.showsBurningFast, notify: $burningFastAlert) {
                Image(systemName: "flame.fill")
                    .font(.panel(size: 9))
                    .foregroundStyle(Theme.severityColor(.warning))
            }
            row("Use It or Lose It", info: "Over 50% left a day before its reset", priority: $dataStore.showsUseItOrLoseIt, notify: $useItOrLoseIt) {
                Image(systemName: "hourglass.tophalf.filled")
                    .font(.panel(size: 9))
                    .foregroundStyle(Theme.severityColor(.normal))
            }
        } header: {
            HStack {
                Text("Alerts")
                Spacer()
                ForEach([String(localized: "Priority"), String(localized: "Notify")], id: \.self) {
                    Text($0)
                        .fontWeight(.regular)
                        .foregroundStyle(.secondary)
                        .frame(width: Self.columnWidth)
                }
            }
        } footer: {
            if isDenied { denied }
        }
        .onAppear {
            if criticalAlert || warningAlert || burningFastAlert || useItOrLoseIt { checkPermission() }
        }
    }

    private func levelPicker(_ title: LocalizedStringKey, severity: WidgetData.MeterSeverity, selection: Binding<Int>, options: [Int]) -> some View {
        Picker(selection: selection) {
            ForEach(options, id: \.self) { Text("\($0)% left").tag($0) }
        } label: {
            HStack(spacing: 8) {
                severityDot(severity)
                Text(title)
            }
        }
    }

    private func severityDot(_ severity: WidgetData.MeterSeverity) -> some View {
        Circle().fill(Theme.severityColor(severity)).frame(width: 8, height: 8)
    }

    /// One alert condition: its mark and title, a switch that lists it in Priority, and one that notifies about it.
    /// Warning and Critical always show in Priority, so a nil `priority` draws that switch on and dimmed.
    private func row(
        _ title: LocalizedStringResource, info: LocalizedStringResource, priority: Binding<Bool>?, notify: Binding<Bool>, @ViewBuilder mark: () -> some View
    ) -> some View {
        HStack {
            HStack(spacing: 8) {
                mark().frame(width: 8)
                SettingsRowTitle(title, info: info)
            }
            Spacer()
            Toggle(String(localized: "\(String(localized: title)) in Priority"), isOn: priority ?? .constant(true))
                .disabled(priority == nil)
                .frame(width: Self.columnWidth)
            Toggle(String(localized: "Notify About \(String(localized: title))"), isOn: notify)
                .frame(width: Self.columnWidth)
                .onChange(of: notify.wrappedValue) { _, enabled in
                    if enabled { checkPermission() }
                }
        }
        .toggleStyle(.switch)
        .labelsHidden()
    }

    private func checkPermission() {
        Task { isDenied = await !notifications.requestAuthorization() }
    }
}
