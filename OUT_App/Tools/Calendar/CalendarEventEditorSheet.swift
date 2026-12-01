import SwiftUI

/// Formulaire de création d'un événement directement dans l'application Calendrier de l'iPhone.
struct CalendarEventEditorSheet: View {
    @ObservedObject var viewModel: CalendarViewModel
    let initialDate: Date

    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var location: String = ""
    @State private var notes: String = ""
    @State private var isAllDay: Bool = false
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var selectedCalendarID: String

    init(viewModel: CalendarViewModel, initialDate: Date) {
        self.viewModel = viewModel
        self.initialDate = initialDate

        let cal = Calendar.current
        let hour = cal.component(.hour, from: Date())
        let baseStart = cal.date(bySettingHour: min(max(hour + 1, 8), 21), minute: 0, second: 0, of: initialDate) ?? initialDate
        _startDate = State(initialValue: baseStart)
        _endDate = State(initialValue: baseStart.addingTimeInterval(3600))
        _selectedCalendarID = State(initialValue: viewModel.writablePhoneCalendars.first?.id ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if !viewModel.phoneAuthStatus.canWriteEvents {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Connexion requise")
                                .font(.subheadline.weight(.semibold))
                            Text("Autorise OUT à accéder au calendrier du téléphone pour enregistrer cet événement dans Apple Calendrier.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button("Connecter le calendrier iPhone") {
                                AppHaptics.selection()
                                Task {
                                    await viewModel.connectPhoneCalendar()
                                    if selectedCalendarID.isEmpty, let first = viewModel.writablePhoneCalendars.first?.id {
                                        selectedCalendarID = first
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Détails") {
                    TextField("Titre de l'événement ou du cours", text: $title)
                    TextField("Salle, adresse ou lien", text: $location)
                    Toggle("Toute la journée", isOn: $isAllDay)
                }

                Section("Horaires") {
                    DatePicker(
                        "Début",
                        selection: $startDate,
                        displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute]
                    )
                    DatePicker(
                        "Fin",
                        selection: $endDate,
                        in: startDate...,
                        displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute]
                    )
                }
                .onChange(of: startDate) { newStart in
                    if endDate <= newStart {
                        endDate = newStart.addingTimeInterval(3600)
                    }
                }

                if !viewModel.writablePhoneCalendars.isEmpty {
                    Section("Calendrier iPhone") {
                        Picker("Enregistrer dans", selection: $selectedCalendarID) {
                            ForEach(viewModel.writablePhoneCalendars) { cal in
                                Text("\(cal.title) (\(cal.sourceTitle))").tag(cal.id)
                            }
                        }
                    }
                }

                Section("Notes") {
                    TextField("Devoirs, remarques, professeur...", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .navigationTitle("Nouvel événement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ajouter") {
                        viewModel.createCustomPhoneEvent(
                            title: title,
                            startDate: startDate,
                            endDate: endDate,
                            isAllDay: isAllDay,
                            location: location.isEmpty ? nil : location,
                            notes: notes.isEmpty ? nil : notes,
                            calendarID: selectedCalendarID.isEmpty ? nil : selectedCalendarID
                        )
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
