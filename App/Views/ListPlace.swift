import SwiftUI
import UIKit

/// Place dans la liste, pour la garder au point près pendant un rechargement « sur place » (bloc glissé vers la gauche,
/// retour d'Yves du 14/12/2026 : la liste ne doit pas bouger, sinon autant recharger tout en haut).
///
/// Garde la hauteur à l'écran de chaque carte affichée et la zone de défilement de la liste. Volontairement pas
/// observée : la liste ne se redessine pas à chaque pixel de défilement.
@MainActor
final class ListPlace {
    /// Haut de chaque carte affichée, en points depuis le haut de la zone visible (négatif : en partie au-dessus).
    var cardTops: [Int: CGFloat] = [:]
    weak var scrollView: UIScrollView?

    /// Fait défiler la liste de `delta` points (positif : vers le bas), sans sortir des bornes ; faux si Yves fait déjà
    /// défiler la liste (on ne la lui reprend pas des doigts) ou si la zone de défilement est introuvable.
    @discardableResult
    func scroll(by delta: CGFloat) -> Bool {
        guard let scrollView, !scrollView.isTracking, !scrollView.isDecelerating else { return false }
        guard abs(delta) >= 0.5 else { return true }
        let insets = scrollView.adjustedContentInset
        let top = -insets.top
        let bottom = max(top, scrollView.contentSize.height - scrollView.bounds.height + insets.bottom)
        var offset = scrollView.contentOffset
        offset.y = min(max(offset.y + delta, top), bottom)
        scrollView.setContentOffset(offset, animated: false)
        return true
    }
}

/// Repère invisible posé dans la liste : retrouve la zone de défilement (UIScrollView) qui la contient, SwiftUI ne
/// permettant pas sous iOS 17 de faire défiler au point près.
struct ScrollViewFinder: UIViewRepresentable {
    let place: ListPlace

    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.isUserInteractionEnabled = false
        view.onFound = { [weak place] scrollView in place?.scrollView = scrollView }
        return view
    }

    func updateUIView(_ uiView: FinderView, context: Context) {
        uiView.findScrollView()
    }

    final class FinderView: UIView {
        var onFound: (@MainActor (UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            findScrollView()
        }

        func findScrollView() {
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    onFound?(scrollView)
                    return
                }
                view = current.superview
            }
        }
    }
}
