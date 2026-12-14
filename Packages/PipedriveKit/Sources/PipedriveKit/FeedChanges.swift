import Foundation

/// Ce qui a changé entre deux lectures de la liste (bloc glissé vers la gauche, retour d'Yves du 14/12/2026 : savoir
/// que le rechargement a bien pris en compte les alertes décalées ailleurs).
public struct FeedChanges: Equatable, Sendable {
    /// Alertes dont la date ou l'heure a changé.
    public let rescheduled: Int
    /// Alertes qui ne sont plus dans la liste (faites, supprimées, décalées hors du filtre de dates).
    public let removed: Int
    /// Alertes arrivées dans la liste.
    public let added: Int

    public init(before: [ActivityItem], after: [ActivityItem]) {
        let old = Dictionary(before.map { ($0.id, ListPosition($0)) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(after.map { ($0.id, ListPosition($0)) }, uniquingKeysWith: { first, _ in first })
        rescheduled = new.filter { id, position in old[id].map { !$0.sameDue(as: position) } ?? false }.count
        removed = old.keys.filter { new[$0] == nil }.count
        added = new.keys.filter { old[$0] == nil }.count
    }

    /// « 2 dates changées, 1 alerte en moins, 1 nouvelle alerte », ou « rien n'a changé ».
    public var summary: String {
        var parts: [String] = []
        if rescheduled > 0 { parts.append(rescheduled == 1 ? "1 date changée" : "\(rescheduled) dates changées") }
        if removed > 0 { parts.append(removed == 1 ? "1 alerte en moins" : "\(removed) alertes en moins") }
        if added > 0 { parts.append(added == 1 ? "1 nouvelle alerte" : "\(added) nouvelles alertes") }
        return parts.isEmpty ? "rien n'a changé" : parts.joined(separator: ", ")
    }
}

/// Ce qui place une carte dans la liste : la date et l'heure de l'alerte, le score de son affaire. Une carte dont rien
/// de cela n'a changé garde sa place par rapport aux autres : elle sert de repère pour ne pas faire bouger la liste.
public struct ListPosition: Equatable, Sendable {
    public let dueDate: String?
    public let dueTime: String?
    public let score: Double?

    public init(_ item: ActivityItem) {
        dueDate = item.activity.dueDate
        dueTime = Self.minutes(item.activity.dueTime)
        score = item.score
    }

    func sameDue(as other: ListPosition) -> Bool {
        dueDate == other.dueDate && dueTime == other.dueTime
    }

    /// « 14:30:00 » et « 14:30 » sont la même heure ; heure vide = pas d'heure.
    static func minutes(_ time: String?) -> String? {
        guard let time = time?.trimmingCharacters(in: .whitespaces), !time.isEmpty else { return nil }
        return String(time.prefix(5))
    }
}
