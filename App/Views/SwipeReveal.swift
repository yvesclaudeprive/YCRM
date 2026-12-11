import SwiftUI
import UIKit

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
/// Glisser le bloc **fermé vers la gauche** recharge toute la liste sans remonter en haut (demande d'Yves du 11/12/2026,
/// `onPullLeft`) : une pastille « Recharger » apparaît à droite, il suffit de relâcher une fois le seuil passé.
struct SwipeReveal<Content: View>: View {
    let actions: [SwipeAction]
    @Binding var isOpen: Bool
    let onPullLeft: (() -> Void)?
    let content: Content

    @State private var drag: CGFloat = 0
    /// Seuil du « glisser vers la gauche » passé : relâcher recharge.
    @State private var pullArmed = false

    init(actions: [SwipeAction], isOpen: Binding<Bool>, onPullLeft: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content) {
        self.actions = actions
        self._isOpen = isOpen
        self.onPullLeft = onPullLeft
        self.content = content()
    }

    /// Distance (bloc déplacé) à partir de laquelle relâcher recharge, et déplacement maximal.
    private let pullThreshold: CGFloat = 72
    private let pullMax: CGFloat = 110

    /// Boutons par ligne : 1 s'il n'y en a que 2, sinon 2.
    private var columns: Int { actions.count <= 2 ? 1 : 2 }
    private var revealWidth: CGFloat { columns == 1 ? 120 : 210 }
    private let spacing: CGFloat = 8

    private var rows: [[SwipeAction]] {
        stride(from: 0, to: actions.count, by: columns).map {
            Array(actions[$0..<min($0 + columns, actions.count)])
        }
    }

    /// Déplacement du bloc : vers la droite (boutons), ou vers la gauche avec résistance (recharger).
    private var offset: CGFloat {
        if !isOpen, drag < 0, onPullLeft != nil {
            return -min(-drag * 0.75, pullMax)
        }
        return min(max((isOpen ? revealWidth : 0) + drag, 0), revealWidth + 24)
    }

    var body: some View {
        let offset = self.offset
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
            .background(alignment: .trailing) {
                if onPullLeft != nil {
                    pullIndicator(pulled: max(-offset, 0))
                }
            }
            .simultaneousGesture(dragGesture)
            .accessibilityActions {
                ForEach(actions) { action in
                    Button(action.title, action: action.perform)
                }
                if let onPullLeft {
                    Button("Recharger la liste", action: onPullLeft)
                }
            }
    }

    /// Pastille « Recharger » révélée à droite quand on glisse le bloc vers la gauche ; pleine une fois le seuil passé.
    private func pullIndicator(pulled: CGFloat) -> some View {
        let progress = min(pulled / pullThreshold, 1)
        return VStack(spacing: 6) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(pullArmed ? Color.white : Color.accentColor)
                .frame(width: 48, height: 48)
                .background(Circle().fill(pullArmed ? Color.accentColor : Color.accentColor.opacity(0.14)))
                .rotationEffect(.degrees(Double(progress) * 270))
                .scaleEffect(pullArmed ? 1.08 : 1)
            Text(pullArmed ? "Relâcher" : "Recharger")
                .font(.caption.weight(.semibold))
                .foregroundStyle(pullArmed ? Color.accentColor : Color.secondary)
        }
        .frame(width: pullMax)
        .frame(maxHeight: .infinity)
        .opacity(pulled > 10 ? Double(progress) : 0)
        .animation(.easeOut(duration: 0.15), value: pullArmed)
        .accessibilityHidden(true)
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
                guard onPullLeft != nil, !isOpen else { return }
                let armed = -offset >= pullThreshold
                if armed != pullArmed {
                    pullArmed = armed
                    if armed { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                }
            }
            .onEnded { value in
                let (dx, dy) = (value.translation.width, value.translation.height)
                let predicted = value.predictedEndTranslation.width
                let horizontal = abs(dx) > abs(dy) * 1.5
                let reload = onPullLeft != nil && !isOpen && horizontal && pullArmed
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    if horizontal {
                        isOpen = isOpen ? !(dx < -40 || predicted < -120) : (dx > 44 || predicted > 120)
                    }
                    drag = 0
                }
                pullArmed = false
                if reload { onPullLeft?() }
            }
    }

    private func close() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            isOpen = false
            drag = 0
        }
    }
}
