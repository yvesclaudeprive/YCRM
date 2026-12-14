import SwiftUI
import PipedriveKit

/// « Debrief call » (demandes d'Yves du 10/11, du 13/11 et du 14/12/2026) : le compte rendu de l'appel s'écrit dans l'app,
/// sans passer par Pipedrive. Chaque retour à la ligne crée une puce ; au-dessus du clavier, « Gauche » / « Droite »
/// décalent la puce et « Gras » met en gras. « Enregistrer » crée l'activité terminée « Call effectué » avec ce texte
/// en note (puces, retraits et gras repris au format Pipedrive), puis la fenêtre « Décaler l'alerte » s'ouvre.
/// Au-dessus du texte, Tél. · Mail · WhatsApp · Aircall · Onoff changent la première ligne (« Je l'ai eu au Onoff et : »…).
struct DebriefSheet: View {
    let item: ActivityItem
    /// Enregistre le compte rendu dans Pipedrive ; renvoie un message d'erreur, ou nil si c'est fait.
    let save: ([DebriefRun]) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var editor = DebriefEditorController()
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.clientName)
                        .font(.headline)
                    if let name = item.person?.name, !name.isEmpty {
                        Text(name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                channelButtons
                DebriefTextView(controller: editor)
                    .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(ButtonRowStyle.alerts.color.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(ButtonRowStyle.alerts.color.opacity(0.25)))
                    .disabled(saving)
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color.yateoRed)
                }
                Text("Chaque retour à la ligne crée une puce. Au-dessus du clavier : « Gauche » et « Droite » décalent la puce, « Gras » met en gras. Tout est repris tel quel dans la note Pipedrive.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .navigationTitle("Debrief call")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        // Orange quand le compte rendu peut être enregistré (demande d'Yves du 08/12/2026).
                        Button("Enregistrer") {
                            Task { await submit() }
                        }
                        .fontWeight(.bold)
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(!editor.hasContent)
                    }
                }
            }
            .task {
                // Le clavier s'ouvre une fois la fenêtre affichée.
                try? await Task.sleep(nanoseconds: 400_000_000)
                editor.focus()
            }
        }
        .presentationDetents([.large])
        .presentationBackground(.background)
        .interactiveDismissDisabled(saving)
    }

    /// Tél. · Mail · WhatsApp · Aircall · Onoff : changent la première ligne du compte rendu (demande d'Yves du
    /// 14/12/2026). Même orange que les boutons d'appel de la carte ; le bouton choisi est plein.
    private var channelButtons: some View {
        HStack(spacing: 8) {
            ForEach(DebriefChannel.allCases, id: \.self) { channel in
                let selected = editor.channel == channel
                Button {
                    editor.setChannel(channel)
                } label: {
                    VStack(spacing: 4) {
                        GlyphIcon(name: channel.icon, size: 17)
                        Text(channel.label)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(selected ? Color.white : ButtonRowStyle.contact.color)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ButtonRowStyle.contact.color.opacity(selected ? 1 : 0.12)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .disabled(saving)
                .accessibilityLabel("Je l'ai eu par \(channel.label)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func submit() async {
        saving = true
        error = nil
        if let message = await save(editor.runs) {
            error = message
            saving = false
        } else {
            dismiss()
        }
    }
}

extension DebriefChannel {
    /// Icône du bouton : symbole système, ou logo du catalogue (« asset:… »).
    var icon: String {
        switch self {
        case .phone: return "phone.fill"
        case .mail: return "envelope.fill"
        case .whatsapp: return "asset:WhatsApp"
        case .aircall: return "asset:Aircall"
        case .onoff: return "asset:OnOff"
        }
    }
}
