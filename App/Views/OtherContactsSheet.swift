import SwiftUI
import PipedriveKit

/// « Autres contacts » du menu qui s'ouvre en glissant le bloc vers la droite (demande d'Yves du 08/12/2026) : les
/// contacts de la société de l'alerte, chacun avec une pastille téléphone pour l'appeler tout de suite (demande d'Yves
/// du 11/12/2026) ; en toucher un ouvre tous ses boutons pour le joindre (appels, WhatsApp, SMS, mail, fiche Pipedrive).
struct OtherContactsRequest: Identifiable {
    let id = UUID()
    let organization: String?
    let load: () async throws -> [PersonContact]
}

struct OtherContactsSheet: View {
    let request: OtherContactsRequest
    let whatsappInstalled: Bool
    /// Appel, SMS ou WhatsApp vers un numéro (même chemin que les boutons de la carte, OnOff compris).
    let contact: (ActivityListView.CallChannel, String) -> Void
    let mail: (String) -> Void
    let openPerson: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var people: [PersonContact]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let people {
                    if people.isEmpty {
                        Text("Aucun autre contact pour cette société dans Pipedrive.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(people) { person in
                        NavigationLink(value: person) {
                            HStack(spacing: 12) {
                                ContactSummaryRow(person: person)
                                Spacer(minLength: 0)
                                QuickCallButton(person: person) { number in
                                    // La fenêtre se ferme, puis l'appel part (demande d'Yves du 11/12/2026).
                                    dismiss()
                                    contact(.phone, number)
                                }
                            }
                        }
                    }
                } else if let error {
                    Text(error)
                        .foregroundStyle(Color.yateoRed)
                } else {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
            .navigationTitle(request.organization ?? "Autres contacts")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: PersonContact.self) { person in
                ContactActionsView(person: person, organization: request.organization,
                                   whatsappInstalled: whatsappInstalled, contact: contact, mail: mail,
                                   openPerson: openPerson) { action in
                    // La fenêtre se ferme, puis l'app d'appel ou de mail s'ouvre.
                    dismiss()
                    action()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
            .task { await load() }
        }
        .presentationDetents([.large])
        .presentationBackground(.background)
    }

    private func load() async {
        guard people == nil else { return }
        do {
            people = try await request.load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Petite pastille téléphone au bout de chaque ligne : appel direct (« Appel tel. »), choix du numéro s'il y en a
/// plusieurs ; rien si le contact n'a pas de numéro. Style « borderless » : toucher la pastille appelle, toucher le
/// reste de la ligne ouvre toujours les boutons du contact.
private struct QuickCallButton: View {
    let person: PersonContact
    let call: (String) -> Void

    var body: some View {
        let numbers = person.callableNumbers
        if numbers.count > 1 {
            Menu {
                ForEach(Array(numbers.enumerated()), id: \.offset) { _, number in
                    Button("\(PhoneNumber.display(number.e164)) · \(number.label)") { call(number.e164) }
                }
            } label: {
                icon
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Appeler \(person.name)")
        } else if let number = numbers.first {
            Button {
                call(number.e164)
            } label: {
                icon
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Appeler \(person.name)")
        }
    }

    private var icon: some View {
        Image(systemName: "phone.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Circle().fill(ButtonRowStyle.contact.color))
            .contentShape(Circle())
    }
}

/// Une ligne de la liste : le nom, et de quoi le joindre en un coup d'œil.
private struct ContactSummaryRow: View {
    let person: PersonContact

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(person.name)
                .font(.headline)
            Text(details)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        let numbers = person.callableNumbers
        var parts: [String] = []
        if let first = numbers.first {
            parts.append(PhoneNumber.display(first.e164) + (numbers.count > 1 ? " (+\(numbers.count - 1))" : ""))
        } else {
            parts.append("Pas de numéro")
        }
        if let email = person.emails.first?.value {
            parts.append(email)
        }
        return parts.joined(separator: " · ")
    }
}

/// Le contact choisi : son nom en grand, puis tous les boutons pour le joindre, façon app Contacts. Plusieurs
/// numéros : le bouton propose le choix (WhatsApp : mobiles seulement).
struct ContactActionsView: View {
    let person: PersonContact
    let organization: String?
    let whatsappInstalled: Bool
    let contact: (ActivityListView.CallChannel, String) -> Void
    let mail: (String) -> Void
    let openPerson: (Int) -> Void
    let finish: (@escaping () -> Void) -> Void

    private struct Number: Hashable {
        let label: String
        let e164: String
    }

    private var numbers: [Number] { person.callableNumbers.map { Number(label: $0.label, e164: $0.e164) } }
    private var mobiles: [Number] { numbers.filter { PhoneNumber.isLikelyMobile($0.e164) } }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                        .font(.title2.weight(.bold))
                    if let organization, !organization.isEmpty {
                        Text(organization)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: columns, spacing: 10) {
                    numberTile("Appel tel.", icon: "phone.fill", channel: .phone, numbers: numbers)
                    numberTile("Appel Onoff", icon: "asset:OnOff", channel: .onoff, numbers: numbers)
                    numberTile("Appel Aircall", icon: "asset:Aircall", channel: .aircall, numbers: numbers)
                    numberTile("WhatsApp", icon: "asset:WhatsApp", channel: .whatsapp,
                               numbers: whatsappInstalled ? mobiles : [])
                    numberTile("SMS", icon: "message.fill", channel: .sms, numbers: numbers)
                    mailTile
                }
                Button {
                    finish { openPerson(person.id) }
                } label: {
                    ContactActionTile(title: "Fiche Pipedrive", icon: "person.crop.circle.fill",
                                      color: ButtonRowStyle.alerts.color, enabled: true, wide: true)
                }
                .buttonStyle(.borderless)
                details
            }
            .padding(16)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Appel, WhatsApp ou SMS : direct avec un seul numéro, choix du numéro s'il y en a plusieurs.
    @ViewBuilder
    private func numberTile(_ title: String, icon: String, channel: ActivityListView.CallChannel,
                            numbers: [Number]) -> some View {
        let color = ButtonRowStyle.contact.color
        if numbers.count > 1 {
            Menu {
                ForEach(numbers, id: \.self) { number in
                    Button("\(PhoneNumber.display(number.e164)) · \(number.label)") {
                        finish { contact(channel, number.e164) }
                    }
                }
            } label: {
                ContactActionTile(title: title, icon: icon, color: color, enabled: true)
            }
            .buttonStyle(.borderless)
        } else {
            Button {
                if let number = numbers.first {
                    finish { contact(channel, number.e164) }
                }
            } label: {
                ContactActionTile(title: title, icon: icon, color: color, enabled: !numbers.isEmpty)
            }
            .buttonStyle(.borderless)
            .disabled(numbers.isEmpty)
        }
    }

    @ViewBuilder
    private var mailTile: some View {
        let addresses = person.emails.map(\.value)
        let color = ButtonRowStyle.mails.color
        if addresses.count > 1 {
            Menu {
                ForEach(addresses, id: \.self) { address in
                    Button(address) { finish { mail(address) } }
                }
            } label: {
                ContactActionTile(title: "Mail", icon: "envelope.fill", color: color, enabled: true)
            }
            .buttonStyle(.borderless)
        } else {
            Button {
                if let address = addresses.first {
                    finish { mail(address) }
                }
            } label: {
                ContactActionTile(title: "Mail", icon: "envelope.fill", color: color, enabled: !addresses.isEmpty)
            }
            .buttonStyle(.borderless)
            .disabled(addresses.isEmpty)
        }
    }

    /// Numéros et adresses, pour mémoire.
    @ViewBuilder
    private var details: some View {
        if !numbers.isEmpty || !person.emails.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(numbers, id: \.self) { number in
                    HStack {
                        Image(systemName: "phone")
                            .foregroundStyle(.secondary)
                        Text(PhoneNumber.display(number.e164))
                        Spacer()
                        Text(number.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(person.emails, id: \.self) { email in
                    HStack {
                        Image(systemName: "envelope")
                            .foregroundStyle(.secondary)
                        Text(email.value)
                            .lineLimit(1)
                        Spacer()
                    }
                }
            }
            .font(.subheadline)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.cardPrimary))
        }
    }
}

/// Bouton façon app Contacts : pastille ronde et libellé dessous (grisé s'il n'y a pas de quoi joindre).
private struct ContactActionTile: View {
    let title: String
    let icon: String
    let color: Color
    let enabled: Bool
    var wide = false

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if icon.hasPrefix("asset:") {
                    Image(String(icon.dropFirst("asset:".count)))
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(Circle().fill(enabled ? color : Color.gray.opacity(0.45)))
            Text(title)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(enabled ? Color.primary : Color.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, wide ? 8 : 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill((enabled ? color : Color.gray).opacity(0.1)))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
