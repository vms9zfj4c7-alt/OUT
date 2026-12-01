import SwiftUI

/// Studio de personnalisation des widgets de suivi d'activité et de l'Activité en direct OUT.
struct OUTWidgetCustomizerView: View {
    @ObservedObject var widgetStore: OUTWidgetCenterStore
    @Environment(\.dismiss) private var dismiss
    @State private var previewMode: PreviewSampleMode = .transfer

    private enum PreviewSampleMode: String, CaseIterable, Identifiable {
        case transfer
        case activity

        var id: String { rawValue }
        var label: String {
            switch self {
            case .transfer: return "Transfert"
            case .activity: return "Activités"
            }
        }
    }

    private var custom: OUTWidgetCustomization {
        widgetStore.customization
    }

    var body: some View {
        NavigationStack {
            List {
                previewSection
                themeSection
                appearanceSection
                metricsSection
                widgetsOrderSection
                systemWidgetInfoSection
                resetSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Personnaliser widgets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Terminé") {
                        AppHaptics.light()
                        dismiss()
                    }
                }
            }
        }
    }

    private var previewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Aperçu", selection: $previewMode) {
                    ForEach(PreviewSampleMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                livePreviewCard
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .listRowBackground(Color.clear)
        } header: {
            Text("Aperçu en direct")
        }
    }

    @ViewBuilder
    private var livePreviewCard: some View {
        let theme = custom.accentTheme
        let secondary: Color = custom.surfaceStyle == .solid ? .white.opacity(0.72) : .secondary

        OUTWidgetCardContainer(
            theme: theme,
            surfaceStyle: custom.surfaceStyle,
            density: custom.density
        ) {
            if previewMode == .transfer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(theme.primaryColor)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Archive_OUT_Studio.zip")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if custom.showServer {
                                Text("192.168.1.21")
                                    .font(.caption)
                                    .foregroundColor(secondary)
                            }
                        }

                        Spacer()

                        if custom.showQueue {
                            Text("2/5")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(theme.primaryColor.opacity(0.18), in: Capsule())
                                .foregroundColor(theme.primaryColor)
                        }

                        Text("64%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundColor(theme.primaryColor)
                    }

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(secondary.opacity(0.20))
                                .frame(height: 6)
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [theme.primaryColor, theme.secondaryColor],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(12, proxy.size.width * 0.64), height: 6)
                        }
                    }
                    .frame(height: 6)

                    HStack {
                        Text("64 Mo / 100 Mo")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(secondary)
                        Spacer()
                        if custom.showSpeed {
                            Text("18,4 Mo/s")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundColor(theme.primaryColor)
                        }
                        if custom.showETA {
                            Text("• 3 s")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(secondary)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundColor(theme.primaryColor)
                        Text("Activités récentes")
                            .font(.subheadline.weight(.semibold))
                    }
                    sampleActivityRow(
                        symbol: "arrow.down.circle.fill",
                        color: .green,
                        title: "Récupéré : Backup_Config.json",
                        detail: "Serveur FTP • 142 Ko",
                        time: "10:42",
                        secondary: secondary
                    )
                    sampleActivityRow(
                        symbol: "server.rack",
                        color: theme.primaryColor,
                        title: "Connecté : 192.168.1.21",
                        detail: "Port 21 • /Documents",
                        time: "10:40",
                        secondary: secondary
                    )
                }
            }
        }
    }

    private func sampleActivityRow(
        symbol: String,
        color: Color,
        title: String,
        detail: String,
        time: String,
        secondary: Color
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                if custom.density == .detailed {
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(time)
                .font(.caption2.monospacedDigit())
                .foregroundColor(secondary)
        }
    }

    private var themeSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(OUTWidgetAccentTheme.allCases) { theme in
                        let selected = (custom.accentTheme == theme)
                        Button {
                            AppHaptics.selection()
                            widgetStore.customization.accentTheme = theme
                        } label: {
                            VStack(spacing: 6) {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [theme.primaryColor, theme.secondaryColor],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(selected ? 0.85 : 0.12), lineWidth: selected ? 2.5 : 1)
                                    )
                                    .overlay {
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(.white)
                                        }
                                    }

                                Text(theme.displayName)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .foregroundColor(selected ? .primary : .secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Couleur d'accentuation")
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker("Surface", selection: $widgetStore.customization.surfaceStyle) {
                ForEach(OUTWidgetSurfaceStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            .pickerStyle(.segmented)

            Picker("Densité", selection: $widgetStore.customization.density) {
                ForEach(OUTWidgetDensity.allCases) { density in
                    Text(density.displayName).tag(density)
                }
            }
            .pickerStyle(.segmented)

            Stepper(value: $widgetStore.customization.maxHistoryCount, in: 2...6) {
                HStack {
                    Text("Nombre d'activités")
                    Spacer()
                    Text("\(custom.maxHistoryCount)")
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Apparence et format")
        } footer: {
            Text(custom.surfaceStyle.descriptionText)
        }
    }

    private var metricsSection: some View {
        Section {
            Toggle("Afficher le débit en temps réel", isOn: $widgetStore.customization.showSpeed)
            Toggle("Afficher le temps restant (ETA)", isOn: $widgetStore.customization.showETA)
            Toggle("Afficher le serveur FTP", isOn: $widgetStore.customization.showServer)
            Toggle("Afficher le compteur de file", isOn: $widgetStore.customization.showQueue)
        } header: {
            Text("Métriques affichées")
        } footer: {
            Text("Ces réglages pilotent aussi l'affichage de l'Activité en direct sur l'écran verrouillé et la Dynamic Island.")
        }
    }

    private var widgetsOrderSection: some View {
        Section {
            let ordered = custom.normalizedOrderedKinds
            ForEach(ordered) { kind in
                HStack(spacing: 10) {
                    Image(systemName: kind.symbolName)
                        .font(.body.weight(.semibold))
                        .foregroundColor(custom.accentTheme.primaryColor)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(kind.subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Button {
                            AppHaptics.selection()
                            widgetStore.moveWidget(kind, direction: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.bold))
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                        .disabled(ordered.first == kind)

                        Button {
                            AppHaptics.selection()
                            widgetStore.moveWidget(kind, direction: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                        .disabled(ordered.last == kind)
                    }

                    Toggle("", isOn: Binding(
                        get: { custom.isEnabled(kind) },
                        set: { enabled in
                            AppHaptics.selection()
                            widgetStore.setWidget(kind, enabled: enabled)
                        }
                    ))
                    .labelsHidden()
                }
            }
            .onMove { source, destination in
                widgetStore.moveWidgets(from: source, to: destination)
            }
        } header: {
            Text("Widgets actifs et ordre")
        }
    }

    private var systemWidgetInfoSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Widget écran d'accueil et verrouillé iOS")
                        .font(.subheadline.weight(.medium))
                    Text("Appui long sur l'écran d'accueil ou verrouillé iPhone, puis + et choisis OUT pour suivre tes transferts et activités.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } icon: {
                Image(systemName: "iphone.gen3")
                    .foregroundColor(custom.accentTheme.primaryColor)
            }
        } header: {
            Text("Widgets iOS")
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                AppHaptics.medium()
                widgetStore.resetDefaults()
            } label: {
                HStack {
                    Spacer()
                    Text("Réinitialiser la configuration")
                    Spacer()
                }
            }
        }
    }
}
