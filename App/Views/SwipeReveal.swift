import SwiftUI

/// Bouton révélé en glissant le bloc vers la droite.
struct SwipeAction: Identifiable {
    let title: String
    let icon: String
    let color: Color
    let perform: () -> Void

    var id: String { title }
}

/// Glisser le bloc vers la droite fait apparaître des boutons à gauche (demande d'Yves du 08/11/2026) ;
/// glisser vers la gauche ou toucher le bloc referme. Seuls les gestes nettement horizontaux comptent :
/// le défilement vertical de la liste n'est pas gêné.
/// Boutons en **grille** sur toute la hauteur de la carte (demande d'Yves du 09/12/2026 : 4 ou 5 petites pastilles sur
/// une seule ligne, rien en dessous, surface de clic trop petite) : 2 boutons par ligne au plus, chacun une grande
/// tuile (pastille + libellé) qui se touche partout ; les lignes se partagent la hauteur de la carte.
struct SwipeReveal<Content: View>: View {
    let actions: [SwipeAction]
    @Binding var isOpen: Bool
    @ViewBuilder let content: Content

    @State private var drag: CGFloat = 0

    /// Boutons par ligne : 1 s'il n'y en a que 2, sinon 2.
    private var columns: Int { actions.count <= 2 ? 1 : 2 }
    private var revealWidth: CGFloat { columns == 1 ? 120 : 210 }
    private let spacing: CGFloat = 8

    private var rows: [[SwipeAction]] {
        stride(from: 0, to: actions.count, by: columns).map {
            Array(actions[$0..<min($0 + columns, actions.count)])
        }
    }

    var body: some View {
        let offset = min(max((isOpen ? revealWidth : 0) + drag, 0), revealWidth + 24)
        content
            .overlay {
                if isOpen {
                    // Bloc ouvert : un toucher le referme au lieu d'ouvrir l'affaire.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                }
            }
            .offset(x: offset)
            .background(alignment: .leading) {
                VStack(spacing: spacing) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: spacing) {
                            ForEach(row) { action in
                                tile(action)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
                .padding(.trailing, spacing)
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity)
                .opacity(offset > 12 ? 1 : 0)
                .accessibilityHidden(!isOpen)
            }
            .simultaneousGesture(dragGesture)
            .accessibilityActions {
                ForEach(actions) { action in
                    Button(action.title, action: action.perform)
                }
            }
    }

    /// Une tuile : toute sa surface se touche.
    private func tile(_ action: SwipeAction) -> some View {
        Button {
            close()
            action.perform()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: action.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(action.color.gradient))
                    .shadow(color: action.color.opacity(0.35), radius: 6, x: 0, y: 3)
                Text(action.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(action.color.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(action.color.opacity(0.25)))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onChanged { value in
                let (dx, dy) = (value.translation.width, value.translation.height)
                guard abs(dx) > abs(dy) * 1.5 else { return }
                drag = dx
            }
            .onEnded { value in
                let (dx, dy) = (value.translation.width, value.translation.height)
                let predicted = value.predictedEndTranslation.width
                let horizontal = abs(dx) > abs(dy) * 1.5
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    if horizontal {
                        isOpen = isOpen ? !(dx < -40 || predicted < -120) : (dx > 44 || predicted > 120)
                    }
                    drag = 0
                }
            }
    }

    private func close() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            isOpen = false
            drag = 0
        }
    }
}
