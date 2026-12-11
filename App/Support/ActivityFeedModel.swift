import Foundation
import Observation
import PipedriveKit

/// Historique d'une activité (notes + activités commentées, et appels Leexi), chargé à l'ouverture d'un menu.
enum HistoryState {
    case loading
    case loaded(HistoryBundle)
    case failed(String)
}

/// Les deux fenêtres d'historique d'un bloc.
enum HistorySection: String {
    case activities, leexi
}

/// Avancement du calcul de toutes les étiquettes (filtre « Étiquettes » actif).
struct TagsProgress: Equatable {
    var done: Int
    let total: Int
}

/// État de la liste : chargement, filtre de dates, recherche, affichage par pages.
@MainActor
@Observable
final class ActivityFeedModel {
    static let pageSize = 30

    private(set) var items: [ActivityItem] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var errorMessage: String?
    // Filtres : période (défaut « jusqu'à aujourd'hui ») et utilisateurs (défaut : moi).
    private(set) var datePreset: DatePreset = .defaultPreset
    private(set) var customFrom = Date()
    private(set) var customTo = Date()
    private(set) var ownerIDs: Set<Int> = []
    private(set) var scoreFilter: ScoreFilter = .all
    /// Étiquettes choisies (plusieurs possibles ; vide = toutes les activités).
    private(set) var tagFilters: Set<TagFilter> = []
    private(set) var users: [PipedriveUser] = []

    var filter: ActivityDateFilter {
        datePreset.filter(timeZone: parisTimeZone, customFrom: customFrom, customTo: customTo)
    }
    private(set) var search = ""
    private(set) var visibleCount = ActivityFeedModel.pageSize
    private var activityTypes: [ActivityType] = []
    private(set) var history: [Int: HistoryState] = [:]
    /// Étiquettes « Devis envoyé » / « 1er call à faire », par activité, calculées quand la carte apparaît
    /// (ou pour toute la liste quand le filtre « Étiquettes » est actif). Gardées 15 min entre deux rechargements.
    private(set) var tags: [Int: LeadTags] = [:]
    private var tagsComputedAt: [Int: Date] = [:]
    /// Étiquettes à recalculer mais encore affichées en attendant (rechargement « sur place » : les cartes ne changent
    /// pas de hauteur pendant le calcul, la liste ne bouge pas).
    private var staleTags: Set<Int> = []
    private var tagsInFlight: Set<Int> = []
    /// Calcul de toutes les étiquettes en cours (nil sinon).
    private(set) var tagsProgress: TagsProgress?
    private var allTagsTask: Task<Void, Never>?
    static let tagsLifetime: TimeInterval = 15 * 60
    /// Incrémenté quand des étiquettes doivent être recalculées (les cartes visibles relancent leur calcul).
    private(set) var tagsGeneration = 0

    var filteredItems: [ActivityItem] {
        items.filter { item in
            guard item.matches(search: search), scoreFilter.matches(item) else { return false }
            guard !tagFilters.isAll else { return true }
            // Filtre « Étiquettes » : seules les activités dont les étiquettes sont déjà calculées et correspondent
            // à au moins une des étiquettes choisies.
            return tags[item.id].map(tagFilters.matches) ?? false
        }
    }

    /// Jour courant à Paris (groupes « en retard / du jour » puis « à venir »).
    var today: String { FrenchFormat.apiDay(from: Date(), timeZone: parisTimeZone) }

    func isUpcoming(_ item: ActivityItem) -> Bool {
        item.isUpcoming(today: today, timeZone: parisTimeZone)
    }

    /// Nombre d'activités à venir dans la liste affichée (bandeau « À venir »).
    var upcomingCount: Int {
        let today = self.today
        return filteredItems.filter { $0.isUpcoming(today: today, timeZone: parisTimeZone) }.count
    }

    /// Nombre d'activités sans score du même groupe (en retard / du jour, ou à venir) : bandeau « Sans score ».
    func unscoredCount(upcoming: Bool) -> Int {
        let today = self.today
        return filteredItems.filter { $0.score == nil && $0.isUpcoming(today: today, timeZone: parisTimeZone) == upcoming }.count
    }

    var visibleItems: [ActivityItem] {
        Array(filteredItems.prefix(visibleCount))
    }

    var canLoadMore: Bool {
        visibleCount < filteredItems.count
    }

    /// `fresh` : tirer vers le bas = tout relire, étiquettes comprises (demande d'Yves du 08/11/2026 : pas d'attente
    /// de 15 min après une modification). Les autres rechargements (changement de filtre) gardent les étiquettes récentes.
    /// `keepPlace` : bloc glissé vers la gauche (demande d'Yves du 11/12/2026) : les pages déjà affichées le restent et
    /// les anciennes étiquettes restent visibles jusqu'au nouveau calcul, pour que la liste ne bouge pas.
    func reload(session: AppSession, fresh: Bool = false, keepPlace: Bool = false) async {
        guard !isLoading else { return }
        let shownCount = visibleCount
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let api = try session.makeClient()
            let myID = try await session.ensureUserID()
            if ownerIDs.isEmpty { ownerIDs = [myID] }
            if users.isEmpty { users = (try? await api.users()) ?? [] }
            let previousAnalysis = Dictionary(items.map { ($0.id, $0.deal?.quoteAnalysis ?? "") },
                                              uniquingKeysWith: { first, _ in first })
            items = try await ActivityFeedLoader(client: api).load(ownerIDs: Array(ownerIDs), filter: filter,
                                                                   timeZone: parisTimeZone)
            visibleCount = keepPlace ? max(shownCount, Self.pageSize) : Self.pageSize
            history = [:]
            // Étiquettes récentes conservées (évite de tout recalculer à chaque rechargement)…
            let freshSince = fresh ? Date.distantFuture : Date().addingTimeInterval(-Self.tagsLifetime)
            func drop(_ id: Int) {
                if keepPlace && tags[id] != nil {
                    staleTags.insert(id)
                } else {
                    tags[id] = nil
                }
                tagsComputedAt[id] = nil
            }
            for (id, date) in tagsComputedAt where date < freshSince {
                drop(id)
            }
            // … sauf si l'analyse de Claude de l'affaire a changé depuis (note traitée, passage de 3h17 / 12h17).
            for item in items {
                if let old = previousAnalysis[item.id], old != (item.deal?.quoteAnalysis ?? "") {
                    drop(item.id)
                }
            }
            tagsGeneration += 1
            errorMessage = nil
            if !tagFilters.isAll { startComputingAllTags(session: session) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateSearch(_ text: String) {
        search = text
        visibleCount = Self.pageSize
    }

    func applyFilters(preset: DatePreset, from: Date, to: Date, owners: Set<Int>, score: ScoreFilter,
                      tags tagSelection: Set<TagFilter>, session: AppSession) async {
        let sameQuery = preset == datePreset && owners == ownerIDs
            && (preset != .custom || (from == customFrom && to == customTo))
        scoreFilter = score
        tagFilters = tagSelection.isAll ? [] : tagSelection
        visibleCount = Self.pageSize
        if tagFilters.isAll {
            allTagsTask?.cancel()
            tagsProgress = nil
        }
        // Seuls les filtres de score / d'étiquettes ont changé : pas besoin de recharger Pipedrive.
        if sameQuery && hasLoaded {
            if !tagFilters.isAll { startComputingAllTags(session: session) }
            return
        }
        datePreset = preset
        customFrom = from
        customTo = to
        if !owners.isEmpty { ownerIDs = owners }
        await reload(session: session)
    }

    /// Filtres d'origine : jusqu'à aujourd'hui, mes activités.
    func isDefaultFilter(myID: Int?) -> Bool {
        datePreset == .defaultPreset && scoreFilter == .all && tagFilters.isAll
            && (ownerIDs.isEmpty || ownerIDs == Set([myID].compactMap { $0 }))
    }

    func userName(_ id: Int?) -> String? {
        guard let id else { return nil }
        return users.first { $0.id == id }?.name
    }

    var ownersSummary: String {
        if ownerIDs.count <= 1 {
            return ownerIDs.first.flatMap { userName($0) } ?? "moi"
        }
        return "\(ownerIDs.count) utilisateurs"
    }

    /// Alerte touchée dans le widget de l'écran de gauche : la rend visible dans la liste (recherche effacée si elle la
    /// cache, pages suivantes affichées si besoin). Faux si elle n'est pas dans la liste (faite, décalée, filtrée).
    func reveal(activityID id: Int) -> Bool {
        if !search.isEmpty, !filteredItems.contains(where: { $0.id == id }), items.contains(where: { $0.id == id }) {
            search = ""
        }
        return showPage(of: id)
    }

    /// Affiche les pages nécessaires pour que l'activité soit dans la liste ; faux si elle n'y est plus.
    func showPage(of id: Int) -> Bool {
        guard let index = filteredItems.firstIndex(where: { $0.id == id }) else { return false }
        if index >= visibleCount {
            visibleCount = (index / Self.pageSize + 1) * Self.pageSize
        }
        return true
    }

    /// Pagination au scroll : quand la dernière ligne affichée apparaît, on en montre 30 de plus.
    func loadMoreIfNeeded(after item: ActivityItem) {
        guard canLoadMore, item.id == visibleItems.last?.id else { return }
        visibleCount += Self.pageSize
    }

    /// Charge l'historique d'un bloc (une fois) : notes et activités commentées, et appels Leexi.
    func loadHistory(for item: ActivityItem, session: AppSession) async {
        switch history[item.id] {
        case .loaded?, .loading?: return
        default: break
        }
        history[item.id] = .loading
        do {
            try await loadActivityTypes(session: session)
            let names = Dictionary(activityTypes.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
            let myID = try await session.ensureUserID()
            // Historique de la personne à qui l'activité est attribuée (pas les appels des collègues).
            let ownerID = item.activity.ownerID ?? myID
            let ownerEmail = ownerID == myID ? session.myEmail : users.first { $0.id == ownerID }?.email
            let bundle = try await HistoryLoader(client: session.makeClient()).load(
                for: item, typeNames: names, ownerID: ownerID, ownerEmail: ownerEmail)
            history[item.id] = .loaded(bundle)
        } catch {
            history[item.id] = .failed(error.localizedDescription)
        }
    }

    /// Calcule les étiquettes d'une carte (une fois ; erreurs ignorées : pas d'étiquette plutôt qu'un message).
    func loadTags(for item: ActivityItem, session: AppSession) async {
        guard needsTags(item.id), !tagsInFlight.contains(item.id) else { return }
        tagsInFlight.insert(item.id)
        defer { tagsInFlight.remove(item.id) }
        do {
            try await loadActivityTypes(session: session)
            let result = try await LeadTagsLoader(client: session.makeClient()).load(
                for: item, typeNames: activityTypeNames, timeZone: parisTimeZone, myEmail: session.myEmail,
                ownerName: userName(item.activity.ownerID), checkMail: true)
            guard !Task.isCancelled else { return }
            store(result, for: item.id)
        } catch {
            // Carte quittée ou erreur réseau : on réessaiera à la prochaine apparition.
        }
    }

    private func needsTags(_ id: Int) -> Bool {
        tags[id] == nil || staleTags.contains(id)
    }

    private var activityTypeNames: [String: String] {
        Dictionary(activityTypes.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func store(_ result: LeadTags, for id: Int) {
        tags[id] = result.adding(meetings: feedMeetings(for: id), timeZone: parisTimeZone)
        tagsComputedAt[id] = Date()
        staleTags.remove(id)
    }

    /// Rendez-vous à venir déjà dans la liste (activités Pipedrive de type rendez-vous, agenda synchronisé) avec la même
    /// affaire ou le même contact : ajoutés à l'étiquette « RDV à venir », sans requête en plus.
    private func feedMeetings(for id: Int) -> [UpcomingMeeting] {
        guard let item = items.first(where: { $0.id == id }) else { return [] }
        let dealID = item.activity.dealID
        let personID = item.person?.id ?? item.activity.personID
        let names = activityTypeNames
        return items.compactMap { other in
            guard other.id != id else { return nil }
            let sameDeal = dealID != nil && other.activity.dealID == dealID
            let samePerson = personID != nil && (other.person?.id ?? other.activity.personID) == personID
            guard sameDeal || samePerson else { return nil }
            return UpcomingMeeting(activity: other.activity, typeNames: names, timeZone: parisTimeZone)
        }
    }

    /// Filtre « Étiquettes » actif : calcule les étiquettes de toute la liste, 4 activités à la fois.
    func startComputingAllTags(session: AppSession) {
        allTagsTask?.cancel()
        allTagsTask = Task { await computeAllTags(session: session) }
    }

    private func computeAllTags(session: AppSession) async {
        let pending = items.filter { needsTags($0.id) && !tagsInFlight.contains($0.id) }
        guard !pending.isEmpty, let client = try? session.makeClient() else {
            tagsProgress = nil
            return
        }
        try? await loadActivityTypes(session: session)
        let names = activityTypeNames
        let myEmail = session.myEmail
        let ownerNames = Dictionary(users.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(pending.map(\.id))
        tagsInFlight.formUnion(ids)
        defer { tagsInFlight.subtract(ids) }
        tagsProgress = TagsProgress(done: 0, total: pending.count)
        await withTaskGroup(of: (Int, LeadTags?).self) { group in
            var queue = pending[...]
            func enqueue() {
                guard let item = queue.popFirst() else { return }
                let ownerName = ownerNames[item.activity.ownerID ?? -1]
                group.addTask {
                    (item.id, try? await LeadTagsLoader(client: client).load(for: item, typeNames: names,
                                                                            timeZone: parisTimeZone, myEmail: myEmail,
                                                                            ownerName: ownerName))
                }
            }
            for _ in 0..<4 { enqueue() }
            for await (id, result) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let result { store(result, for: id) }
                tagsProgress?.done += 1
                enqueue()
            }
        }
        if !Task.isCancelled { tagsProgress = nil }
    }

    /// Alerte décalée (bouton « Décaler ») : nouvelle date dans la liste, retri (retards / jour / à venir), et retrait
    /// si elle sort du filtre de dates choisi.
    func replaceActivity(_ activity: Activity) {
        let today = FrenchFormat.apiDay(from: Date(), timeZone: parisTimeZone)
        let updated = items.compactMap { item -> ActivityItem? in
            guard item.id == activity.id else { return item }
            guard filter.contains(day: activity.localDay(timeZone: parisTimeZone)) else { return nil }
            return ActivityItem(activity: activity, organizationName: item.organizationName, person: item.person,
                                deal: item.deal)
        }
        items = ActivityItem.feedOrder(updated, today: today, timeZone: parisTimeZone)
    }

    /// Champs « Score priorisation » et « Source de la qualification » (lus une fois, pour « Modifier le score »).
    private var scoreFieldsCache: ScoreFields?

    func scoreFields(session: AppSession) async throws -> ScoreFields {
        if let scoreFieldsCache { return scoreFieldsCache }
        guard let fields = try await ActivityFeedLoader(client: session.makeClient()).scoreFields() else {
            throw PipedriveError.validation("Champ « Score priorisation » introuvable dans Pipedrive")
        }
        scoreFieldsCache = fields
        return fields
    }

    /// Score modifié (« Modifier le score », « Score auto », « Annuler ») : toutes les cartes de l'affaire prennent le
    /// nouveau score et la liste est retriée tout de suite.
    func replaceDeal(_ deal: DealSummary) {
        let today = FrenchFormat.apiDay(from: Date(), timeZone: parisTimeZone)
        let updated = items.map { $0.deal?.id == deal.id ? $0.withDeal(deal) : $0 }
        items = ActivityItem.feedOrder(updated, today: today, timeZone: parisTimeZone)
    }

    /// Relit l'affaire dans Pipedrive (après une « Note pour Claude ») ; si l'analyse de Claude a changé, met à jour les
    /// cartes de l'affaire et recalcule leurs étiquettes. Renvoie true si l'analyse a changé.
    @discardableResult
    func refreshDeal(for item: ActivityItem, session: AppSession) async -> Bool {
        guard let dealID = item.activity.dealID,
              let fresh = try? await ActivityFeedLoader(client: session.makeClient()).deal(id: dealID) else { return false }
        let current = items.first { $0.activity.dealID == dealID }?.deal?.quoteAnalysis ?? ""
        guard current != (fresh.quoteAnalysis ?? "") else { return false }
        items = items.map { $0.activity.dealID == dealID ? $0.withDeal(fresh) : $0 }
        invalidateTags(for: item)
        return true
    }

    /// Après une alerte enregistrée ou annulée : recalcule les étiquettes des cartes du même contact / de la même affaire.
    func invalidateTags(for item: ActivityItem) {
        let dealID = item.activity.dealID
        let personID = item.person?.id ?? item.activity.personID
        for other in items {
            let sameDeal = dealID != nil && other.activity.dealID == dealID
            let samePerson = personID != nil && (other.person?.id ?? other.activity.personID) == personID
            if sameDeal || samePerson {
                tags[other.id] = nil
                tagsComputedAt[other.id] = nil
                staleTags.remove(other.id)
            }
        }
        tagsGeneration += 1
    }

    private func loadActivityTypes(session: AppSession) async throws {
        if activityTypes.isEmpty {
            activityTypes = try await session.makeClient().activityTypes()
        }
    }

    /// Type d'activité Pipedrive par son nom (liste chargée une fois).
    func activityType(named name: String, session: AppSession) async throws -> ActivityType {
        try await loadActivityTypes(session: session)
        guard let type = ActivityType.named(name, in: activityTypes) else {
            throw PipedriveError.validation("Type d'activité « \(name) » introuvable dans Pipedrive.")
        }
        return type
    }
}
