import SwiftUI
import WidgetKit
import PipedriveKit

/// Choix d'un numéro ou d'une adresse quand le contact en a plusieurs.
struct ContactPicker: Identifiable {
    struct Choice: Hashable {
        let label: String
        let display: String
        let value: String
        var isEnabled = true
        var note: String?
    }

    /// Haut de la fenêtre des numéros (demande d'Yves du 13/11/2026) : le nom de la personne, sa fiche Pipedrive,
    /// un mail et les autres contacts de la société.
    struct Card {
        let name: String
        let organization: String?
        let profileURL: URL?
        let emails: [String]
        /// Contacts de la société, sans la personne affichée (nil : pas de société).
        let colleagues: (() async throws -> [PersonContact])?
        /// Numéro utilisable avec ce bouton (ex. pas de fixe pour WhatsApp).
        let isUsable: (String) -> Bool
        /// Appelle (ou écrit à) un numéro avec le même bouton que celui touché.
        let call: (String) -> Void
        let open: (URL?) -> Void
        let personURL: (Int) -> URL?
        let mailURL: (String) -> URL?
    }

    let id = UUID()
    let title: String
    var card: Card? = nil
    let choices: [Choice]
    let onPick: (String) -> Void
}

/// Message bref en bas d'écran, avec « Annuler » après la création d'une activité.
struct Toast: Identifiable {
    let id = UUID()
    let message: String
    var isError = false
    var undo: (@MainActor () async -> Void)?
}

/// Écran principal : mes activités jusqu'à aujourd'hui, triées par score de priorisation.
struct ActivityListView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var feed = ActivityFeedModel()
    @State private var showFilter = false
    @State private var showSettings = false
    @State private var picker: ContactPicker?
    @State private var toast: Toast?
    @State private var busyItemIDs: Set<Int> = []
    @State private var whatsappInstalled = true
    @State private var historySheet: HistoryRequest?
    @State private var quoteSheet: ActivityItem?
    @State private var claudeNote: ActivityItem?
    /// Fenêtre « Modifier le score » (bloc glissé vers la droite).
    @State private var scoreItem: ActivityItem?
    /// Fenêtre « Autres contacts » (bloc glissé vers la droite).
    @State private var otherContacts: OtherContactsRequest?
    @State private var rescheduleRequest: RescheduleRequest?
    /// Fenêtre « Debrief call » ouverte ; une fois le compte rendu enregistré, « Décaler l'alerte » s'ouvre ensuite.
    @State private var debriefItem: ActivityItem?
    @State private var meetingItem: ActivityItem?
    /// Brouillon du mail de confirmation, ouvert une fois la fenêtre « Créer un RDV » fermée.
    @State private var pendingMeetingMail: URL?
    @State private var pendingReschedule: RescheduleRequest?
    /// Bloc glissé vers la droite (boutons « Note pour Claude » / « Analyse devis » visibles).
    @State private var swipedItemID: Int?
    @State private var explanation: String?
    @FocusState private var searchFocused: Bool
    /// Barre du haut masquée pendant une recherche quand on fait défiler vers le bas (demande d'Yves du 25/11/2026).
    @State private var headerHidden = false
    @State private var lastScrollY: CGFloat = 0
    @State private var headerToggledAt = Date.distantPast
    /// Alerte touchée dans le widget : la liste défile jusqu'à sa carte, entourée un instant.
    @State private var scrollTarget: Int?
    @State private var highlightedID: Int?
    /// Bloc glissé vers la gauche : carte amenée en haut de l'écran si le rechargement l'a repoussée loin.
    @State private var keepPlaceTarget: Int?
    @State private var reloadingInPlace = false
    /// Hauteur à l'écran des cartes affichées et zone de défilement : la liste reste au point près au même endroit.
    @State private var listPlace = ListPlace()

    /// Façon de joindre un numéro (aussi utilisée par la fenêtre « Autres contacts »).
    enum CallChannel {
        case phone, onoff, aircall, whatsapp, sms
    }

    var body: some View {
        ScrollViewReader { proxy in
            feedScroll
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(target, anchor: .top) }
                    scrollTarget = nil
                }
                .onChange(of: keepPlaceTarget) { _, target in
                    guard let target else { return }
                    proxy.scrollTo(target, anchor: .top)
                    keepPlaceTarget = nil
                }
        }
        .coordinateSpace(name: Self.scrollSpace)
        .onPreferenceChange(ScrollOffsetKey.self) { y in
            MainActor.assumeIsolated { scrolled(to: y) }
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.appBackground.ignoresSafeArea())
        .overlay { placeholder }
        .refreshable { await feed.reload(session: session, fresh: true) }
        .safeAreaInset(edge: .top, spacing: 0) {
            if headerHidden {
                // Barre masquée : la zone de l'heure et de la batterie reste floutée.
                Color.clear
                    .frame(height: 0)
                    .background(.ultraThinMaterial)
            } else {
                header
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: headerHidden)
        .overlay(alignment: .bottom) { toastView }
        .task {
            whatsappInstalled = InstalledApps.whatsapp
            if !feed.hasLoaded { await feed.reload(session: session) }
        }
        .onOpenURL { handleLink($0) }
        .onChange(of: scenePhase) { _, phase in
            // Le widget de l'écran de gauche relit Pipedrive quand on quitte l'app (alertes faites, décalées…).
            if phase == .background { WidgetCenter.shared.reloadAllTimelines() }
        }
        .onChange(of: feed.search) { _, text in
            if text.isEmpty { setHeader(hidden: false) }
        }
        .sheet(isPresented: $showFilter) {
            FilterView(preset: feed.datePreset, customFrom: feed.customFrom, customTo: feed.customTo,
                       owners: feed.ownerIDs, users: feed.users, myID: session.userID,
                       score: feed.scoreFilter, tags: feed.tagFilters) { preset, from, to, owners, score, tags in
                Task {
                    await feed.applyFilters(preset: preset, from: from, to: to, owners: owners, score: score,
                                            tags: tags, session: session)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
            }
            .presentationBackground(.background)
        }
        .sheet(item: $historySheet) { request in
            HistorySheet(request: request, feed: feed)
        }
        .sheet(item: $quoteSheet) { item in
            QuoteSheet(item: item, tags: feed.tags[item.id] ?? .none, openDeal: {
                open(pipedriveLink(for: item), failure: "Aucune fiche Pipedrive liée à cette activité.")
            }, writeNote: {
                quoteSheet = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    claudeNote = item
                }
            })
        }
        .sheet(item: $rescheduleRequest) { request in
            let item = request.item
            RescheduleSheet(item: item, meeting: feed.tags[item.id]?.nextMeeting(timeZone: parisTimeZone),
                            logged: request.logged, undoLogged: undoAction(for: request)) { day, time, subject in
                Task { await reschedule(item, day: day, parisTime: time, subject: subject) }
            }
        }
        .sheet(item: $debriefItem, onDismiss: {
            // Compte rendu enregistré : on enchaîne sur « Décaler l'alerte » une fois la fenêtre fermée.
            if let next = pendingReschedule {
                pendingReschedule = nil
                rescheduleRequest = next
            }
        }) { item in
            DebriefSheet(item: item) { runs in
                await saveDebrief(runs, for: item)
            }
        }
        .sheet(item: $meetingItem, onDismiss: {
            if let mail = pendingMeetingMail {
                pendingMeetingMail = nil
                open(mail, failure: "Aucune app de messagerie n'a pu s'ouvrir.")
            }
        }) { item in
            MeetingSheet(item: item, googleConnected: session.isGoogleConnected) { request in
                let token = try await session.googleAccessToken()
                guard let client = session.makeGoogleClient() else { throw GoogleCalendarError.notConfigured }
                return try await client.createEvent(request, accessToken: token, timeZone: parisTimeZone)
            } created: { request, meeting in
                show(Toast(message: "✅ RDV créé, invitation envoyée à \(request.attendeeEmail)"))
                pendingMeetingMail = ActionLinks.mailto(
                    to: request.attendeeEmail,
                    subject: MeetingInvite.mailSubject(start: request.start, timeZone: parisTimeZone),
                    body: MeetingInvite.mailBody(contactName: item.person?.name, start: request.start,
                                                 meetLink: meeting.meetLink, timeZone: parisTimeZone))
            }
        }
        .sheet(item: $claudeNote) { item in
            ClaudeNoteSheet(item: item) { text in
                Task { await sendNoteForClaude(text, for: item) }
            }
        }
        .sheet(item: $otherContacts) { request in
            OtherContactsSheet(request: request, whatsappInstalled: whatsappInstalled,
                               contact: { channel, number in call(channel, number) },
                               mail: { address in
                                   open(ActionLinks.mailto(to: address), failure: "Aucune app de messagerie n'a pu s'ouvrir.")
                               },
                               openPerson: { id in
                                   open(ActionLinks.pipedrivePerson(domain: session.companyDomain, id: id),
                                        failure: "La fiche Pipedrive n'a pas pu s'ouvrir.")
                               })
        }
        .sheet(item: $scoreItem) { item in
            ScoreSheet(item: item) { value in
                await saveScore(value, for: item)
            }
        }
        .alert("Bouton indisponible", isPresented: explanationBinding, presenting: explanation) { _ in
            Button("OK", role: .cancel) {}
        } message: { reason in
            Text(reason)
        }
        .sheet(item: $picker) { current in
            ChoiceSheet(picker: current)
        }
    }

    /// La liste des alertes (défilement suivi pour masquer la barre du haut pendant une recherche).
    private var feedScroll: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if let progress = feed.tagsProgress {
                    tagsProgressBanner(progress)
                }
                if let error = feed.errorMessage, !feed.items.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color.yateoRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(Array(feed.visibleItems.enumerated()), id: \.element.id) { index, item in
                    let upcoming = feed.isUpcoming(item)
                    let previous = index > 0 ? feed.visibleItems[index - 1] : nil
                    let groupStarts = previous.map { feed.isUpcoming($0) != upcoming } ?? true
                    if upcoming, groupStarts {
                        sectionHeader(icon: "calendar.badge.clock", text: "À venir", count: feed.upcomingCount)
                    }
                    if item.score == nil, groupStarts || previous?.score != nil {
                        sectionHeader(icon: "number.circle", text: "Sans score",
                                      count: feed.unscoredCount(upcoming: upcoming))
                    }
                    SwipeReveal(actions: swipeActions(for: item), isOpen: swipeBinding(for: item),
                                onPullLeft: { reloadInPlace(around: item) }) {
                        ActivityRow(
                            item: item,
                            isBusy: busyItemIDs.contains(item.id),
                            whatsappInstalled: whatsappInstalled,
                            ownerName: item.activity.ownerID == session.userID ? nil : feed.userName(item.activity.ownerID),
                            isAlternate: !index.isMultiple(of: 2),
                            tags: feed.tags[item.id],
                            perform: { action in handle(action, for: item) }
                        )
                    }
                    .overlay {
                        // Alerte touchée dans le widget de l'écran de gauche : entourée un instant.
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.yateoRed, lineWidth: 3)
                            .opacity(highlightedID == item.id ? 1 : 0)
                            .animation(.easeInOut(duration: 0.3), value: highlightedID)
                            .allowsHitTesting(false)
                    }
                    .contextMenu {
                        Button("Recharger la liste", systemImage: "arrow.clockwise") {
                            reloadInPlace(around: item)
                        }
                        Button("Note pour Claude", systemImage: "bubble.left.and.text.bubble.right") {
                            handle(.noteForClaude, for: item)
                        }
                        Button("Analyse des devis", systemImage: "doc.text.magnifyingglass") {
                            handle(.showQuotes, for: item)
                        }
                        if item.orgID != nil {
                            Button("Autres contacts", systemImage: "person.2") {
                                showOtherContacts(for: item)
                            }
                        }
                        if item.deal != nil {
                            Button("Modifier le score", systemImage: "slider.horizontal.3") {
                                scoreItem = item
                            }
                            if item.scoreIsManual {
                                Button("Score auto (Extraction)", systemImage: "lock.open") {
                                    Task { await unlockScore(for: item) }
                                }
                            }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named(Self.scrollSpace)).minY
                    } action: { top in
                        listPlace.cardTops[item.id] = top
                    }
                    .onAppear { feed.loadMoreIfNeeded(after: item) }
                    .onDisappear { listPlace.cardTops[item.id] = nil }
                    .task(id: feed.tagsGeneration) { await feed.loadTags(for: item, session: session) }
                }
                if feed.canLoadMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .onAppear {
                            if let last = feed.visibleItems.last { feed.loadMoreIfNeeded(after: last) }
                        }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 24)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: ScrollOffsetKey.self, value: proxy.frame(in: .named(Self.scrollSpace)).minY)
            })
            .background(ScrollViewFinder(place: listPlace))
        }
    }

    // MARK: Barre du haut : logo, recherche, filtre, réglages

    /// Barre du haut : logo, champ de recherche arrondi, boutons ronds Filtres (point rouge si filtre actif) et Réglages.
    private var header: some View {
        HStack(spacing: 10) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(height: 22)
                .accessibilityLabel("YCRM")
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Société, contact, texte…", text: searchBinding)
                    .focused($searchFocused)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !feed.search.isEmpty {
                    Button {
                        feed.updateSearch("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Capsule().fill(Color.cardPrimary))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 6, x: 0, y: 2)
            circleButton(icon: "line.3.horizontal.decrease", label: "Filtres", showsDot: !isDefaultFilter) {
                showFilter = true
            }
            circleButton(icon: "gearshape.fill", label: "Réglages", showsDot: false) {
                showSettings = true
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)
        }
    }

    private func circleButton(icon: String, label: String, showsDot: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Color.yateoRed)
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.cardPrimary))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.05), radius: 6, x: 0, y: 2)
                .overlay(alignment: .topTrailing) {
                    if showsDot {
                        Circle()
                            .fill(Color.yateoRed)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Color.cardPrimary, lineWidth: 2))
                            .offset(x: 1, y: -1)
                    }
                }
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }

    // MARK: Barre du haut masquée au défilement, liens du widget

    private static let scrollSpace = "feedScroll"

    /// Pendant une recherche, la barre du haut disparaît quand on fait défiler vers le bas et revient dès qu'on
    /// remonte (demande d'Yves du 25/11/2026). `y` : haut de la liste dans la zone de défilement.
    private func scrolled(to y: CGFloat) {
        let delta = y - lastScrollY
        lastScrollY = y
        guard !feed.search.isEmpty else { return }
        // Pas d'aller-retour pendant l'animation (la hauteur de la barre change la zone de défilement).
        guard Date().timeIntervalSince(headerToggledAt) > 0.4 else { return }
        if delta < -10 && !headerHidden {
            setHeader(hidden: true)
        } else if delta > 10 && headerHidden {
            setHeader(hidden: false)
        }
    }

    private func setHeader(hidden: Bool) {
        guard headerHidden != hidden else { return }
        headerHidden = hidden
        headerToggledAt = Date()
        if hidden { searchFocused = false }
    }

    /// Liens « ycrm:// » du widget de l'écran de gauche : la recherche, ou la carte d'une alerte.
    private func handleLink(_ url: URL) {
        guard let destination = YCRMLink.destination(of: url) else { return }
        setHeader(hidden: false)
        switch destination {
        case .home:
            break
        case .search:
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                searchFocused = true
            }
        case let .alert(id):
            Task { await focusAlert(id) }
        }
    }

    /// Alerte touchée dans le widget (retour d'Yves du 25/11/2026 : YCRM, pas Pipedrive) : la liste défile jusqu'à
    /// sa carte, entourée de rouge un instant.
    private func focusAlert(_ id: Int) async {
        // Lancement depuis le widget : on attend le premier chargement de la liste.
        var waited = 0
        while !feed.hasLoaded && waited < 60 {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 1
        }
        guard feed.reveal(activityID: id) else {
            if feed.hasLoaded {
                show(Toast(message: "Cette alerte n'est plus dans la liste (faite, décalée ou masquée par un filtre)."))
            }
            return
        }
        try? await Task.sleep(for: .milliseconds(200))
        scrollTarget = id
        highlightedID = id
        try? await Task.sleep(for: .seconds(2.5))
        if highlightedID == id { highlightedID = nil }
    }

    private var explanationBinding: Binding<Bool> {
        Binding(get: { explanation != nil }, set: { if !$0 { explanation = nil } })
    }

    private var searchBinding: Binding<String> {
        Binding(get: { feed.search }, set: { feed.updateSearch($0) })
    }

    /// Filtre « Étiquettes » : vérification de toute la liste en cours (les activités apparaissent au fur et à mesure).
    private func tagsProgressBanner(_ progress: TagsProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("« \(feed.tagFilters.label) » : vérification de \(progress.done) / \(progress.total) activités…")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                .tint(.purple)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.purple.opacity(0.08)))
    }

    /// Bandeau de groupe : « À venir · N activités » (après les retards et le jour),
    /// « Sans score · N activités » (après les activités notées du même groupe).
    private func sectionHeader(icon: String, text: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text("\(text) · \(count) activité\(count > 1 ? "s" : "")")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.horizontal, 4)
    }

    private var isDefaultFilter: Bool {
        feed.isDefaultFilter(myID: session.userID)
    }

    @ViewBuilder
    private var placeholder: some View {
        if !feed.hasLoaded {
            ProgressView("Chargement des activités…")
        } else if let error = feed.errorMessage, feed.items.isEmpty {
            ContentUnavailableView {
                Label("Chargement impossible", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Réessayer") { Task { await feed.reload(session: session) } }
            }
        } else if feed.filteredItems.isEmpty, feed.tagsProgress != nil {
            ProgressView("Recherche des activités « \(feed.tagFilters.label) »…")
        } else if feed.filteredItems.isEmpty {
            if !feed.tagFilters.isAll && feed.search.isEmpty {
                ContentUnavailableView("Aucune activité", systemImage: "tag",
                                       description: Text("Aucune activité avec l'étiquette « \(feed.tagFilters.label) »."))
            } else if feed.search.isEmpty {
                ContentUnavailableView("Aucune activité", systemImage: "checkmark.circle",
                                       description: Text("Rien à faire pour « \(feed.filter.label) ».") )
            } else {
                ContentUnavailableView.search(text: feed.search)
            }
        }
    }

    // MARK: Toast

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 12) {
                Text(toast.message)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .lineLimit(3)
                Spacer(minLength: 0)
                if let undo = toast.undo {
                    Button("Annuler") {
                        self.toast = nil
                        Task { await undo() }
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(.yellow)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(toast.isError ? Color.yateoRed.opacity(0.95) : Color.black.opacity(0.85)))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func show(_ newToast: Toast) {
        withAnimation { toast = newToast }
        let id = newToast.id
        let delay: Double = newToast.undo == nil ? 3 : 6
        Task {
            try? await Task.sleep(for: .seconds(delay))
            if toast?.id == id {
                withAnimation { toast = nil }
            }
        }
    }

    private func showError(_ message: String) {
        show(Toast(message: message, isError: true))
    }

    // MARK: Actions

    private func handle(_ action: ActivityAction, for item: ActivityItem) {
        switch action {
        case .open:
            open(pipedriveLink(for: item), failure: "Aucune fiche Pipedrive liée à cette activité.")
        case .showHistory, .showLeexi:
            historySheet = HistoryRequest(item: item, section: action.isLeexi ? .leexi : .activities)
            Task { await feed.loadHistory(for: item, session: session) }
        case .showQuotes:
            quoteSheet = item
            Task { await feed.loadTags(for: item, session: session) }
        case .noteForClaude:
            claudeNote = item
        case .reschedule:
            rescheduleRequest = RescheduleRequest(item: item)
        case .createMeeting:
            meetingItem = item
        case .openMeeting(let meeting):
            // Lien universel : l'app Google Agenda si elle le prend en charge, sinon Google Agenda dans Safari.
            open(meeting.calendarURL, failure: "Google Agenda n'a pas pu s'ouvrir.")
        case .explain(let reason):
            explanation = reason
        // Alertes : activité terminée datée du clic (texte par défaut = nom du type)
        case .voicemailEmpty:
            Task { await logDoneActivity(type: "Répondeur sans message", for: item) }
        case .voicemailOnOff:
            Task { await logDoneActivity(type: "Répondeur ON/OFF", for: item) }
        case .debriefCall:
            // Compte rendu écrit dans l'app (demande d'Yves du 10/11/2026), puis « Décaler l'alerte ».
            debriefItem = item
        case .voiceMessage:
            // Message vocal laissé (type natif « Msg vocal », demande d'Yves du 18/11/2026).
            Task { await logDoneActivity(type: ActivityType.voiceMessageName, for: item) }
        case .messageColleagues:
            Task { await logDoneActivity(type: "Msg laissé aux collègues", for: item) }
        case .smsSent:
            Task { await logDoneActivity(type: "Sms envoyé", for: item) }
        // Contacter
        case .phone:
            choosePhone(.phone, for: item, title: "Appeler")
        case .onoff:
            choosePhone(.onoff, for: item, title: "Appeler avec OnOff")
        case .aircall:
            choosePhone(.aircall, for: item, title: "Appeler avec Aircall")
        case .whatsapp:
            choosePhone(.whatsapp, for: item, title: "Ouvrir WhatsApp")
        case .sms:
            choosePhone(.sms, for: item, title: "Envoyer un SMS")
        // E-mails
        case .newMail:
            chooseEmail(for: item) { address in
                open(ActionLinks.mailto(to: address), failure: "Aucune app de messagerie n'a pu s'ouvrir.")
            }
        case .replyMail:
            Task { await replyToLastMail(for: item) }
        case .mailToSelf:
            open(ActionLinks.mailto(to: session.myEmail, subject: item.selfMailSubject,
                                    body: pipedriveLink(for: item)?.absoluteString),
                 failure: "Vérifiez votre adresse e-mail dans Réglages.")
        }
    }

    private func pipedriveLink(for item: ActivityItem) -> URL? {
        ActionLinks.pipedrive(domain: session.companyDomain, dealID: item.activity.dealID,
                              personID: item.person?.id ?? item.activity.personID, orgID: item.orgID)
    }

    private func open(_ url: URL?, failure: String) {
        guard let url else {
            showError(failure)
            return
        }
        openURL(url) { accepted in
            if !accepted {
                Task { @MainActor in showError(failure) }
            }
        }
    }

    private func choosePhone(_ channel: CallChannel, for item: ActivityItem, title: String) {
        let numbers = item.phoneNumbers
        let usable = channel == .whatsapp ? numbers.filter { PhoneNumber.isLikelyMobile($0.e164) } : numbers
        guard let first = usable.first else {
            showError(channel == .whatsapp ? "Aucun numéro mobile (WhatsApp) pour ce contact." : "Aucun numéro pour ce contact.")
            return
        }
        // Un seul numéro : appel direct. Plusieurs : choix (pour WhatsApp, les fixes sont grisés).
        if numbers.count == 1 {
            call(channel, first.e164)
            return
        }
        picker = ContactPicker(
            title: title,
            card: contactCard(for: item, channel: channel),
            choices: numbers.map { number in
                let mobile = PhoneNumber.isLikelyMobile(number.e164)
                let allowed = channel != .whatsapp || mobile
                return ContactPicker.Choice(label: number.label, display: PhoneNumber.display(number.e164),
                                            value: number.e164, isEnabled: allowed,
                                            note: allowed ? nil : "pas de WhatsApp (fixe)")
            }
        ) { number in
            call(channel, number)
        }
    }

    /// Haut de la fenêtre des numéros : la personne, sa fiche, un mail, les autres contacts de la société.
    private func contactCard(for item: ActivityItem, channel: CallChannel) -> ContactPicker.Card? {
        guard let person = item.person else { return nil }
        let domain = session.companyDomain
        let client = try? session.makeClient()
        var colleagues: (() async throws -> [PersonContact])?
        if let orgID = item.orgID {
            colleagues = {
                guard let client else { throw PipedriveError.validation("Connexion Pipedrive à vérifier dans Réglages") }
                return try await client.persons(organizationID: orgID, excluding: person.id)
            }
        }
        return ContactPicker.Card(
            name: person.name,
            organization: item.organizationName,
            profileURL: ActionLinks.pipedrivePerson(domain: domain, id: person.id),
            emails: item.emailAddresses.map { $0.address },
            colleagues: colleagues,
            isUsable: { channel != .whatsapp || PhoneNumber.isLikelyMobile($0) },
            call: { call(channel, $0) },
            open: { open($0, failure: "Ce lien n'a pas pu s'ouvrir.") },
            personURL: { ActionLinks.pipedrivePerson(domain: domain, id: $0) },
            mailURL: { ActionLinks.mailto(to: $0) }
        )
    }

    private func call(_ channel: CallChannel, _ number: String) {
        switch channel {
        case .phone:
            open(ActionLinks.phoneCall(number), failure: "Appel impossible depuis cet appareil.")
        case .onoff:
            callWithOnOff(number)
        case .aircall:
            open(ActionLinks.aircall(number), failure: "Aircall n'a pas pu s'ouvrir (app installée ?).")
        case .whatsapp:
            open(ActionLinks.whatsapp(number), failure: "WhatsApp n'a pas pu s'ouvrir.")
        case .sms:
            open(ActionLinks.sms(number), failure: "SMS impossible depuis cet appareil.")
        }
    }

    /// OnOff ne publie aucun lien d'appel : raccourci iPhone, ou lien réglable avec repli
    /// (ouvre OnOff et copie le numéro à coller).
    private func callWithOnOff(_ number: String) {
        if session.onoffMethod == .defaultCallingApp {
            open(ActionLinks.phoneCall(number), failure: "Appel impossible depuis cet appareil.")
            return
        }
        if session.onoffMethod == .shortcut {
            open(ActionLinks.shortcut(named: session.onoffShortcutName, text: number),
                 failure: "Raccourci « \(session.onoffShortcutName) » introuvable : créez-le dans l'app Raccourcis.")
            return
        }
        guard let url = ActionLinks.onoff(number, template: session.onoffTemplate) else {
            openOnOffWithClipboard(number)
            return
        }
        openURL(url) { accepted in
            if !accepted {
                Task { @MainActor in openOnOffWithClipboard(number) }
            }
        }
    }

    /// Copie le numéro puis ouvre l'app Number (OnOff) : il ne reste qu'à coller et appeler.
    private func openOnOffWithClipboard(_ number: String) {
        InstalledApps.copyToClipboard(number)
        let display = PhoneNumber.display(number)
        Task {
            if await InstalledApps.openOnOffApp() {
                show(Toast(message: "Numéro \(display) copié : collez-le dans Number."))
            } else {
                show(Toast(message: "Numéro \(display) copié, mais Number ne s'ouvre pas depuis une autre app : ouvrez-la et collez-le."))
            }
        }
    }

    private func chooseEmail(for item: ActivityItem, then action: @escaping (String) -> Void) {
        let emails = item.emailAddresses
        guard let first = emails.first else {
            showError("Aucune adresse e-mail pour ce contact.")
            return
        }
        if emails.count == 1 {
            action(first.address)
            return
        }
        picker = ContactPicker(
            title: "Quelle adresse ?",
            choices: emails.map { ContactPicker.Choice(label: $0.label, display: $0.address, value: $0.address) },
            onPick: action
        )
    }

    /// Alerte Pipedrive (Rép. tel, Répondeur ON/OFF, WhatsApp, Msg laissé aux collègues, Sms envoyé) : activité
    /// terminée datée de maintenant, puis fenêtre « Décaler l'alerte » pour fixer la prochaine relance (demande d'Yves
    /// du 10/11/2026 : on reste dans l'app, plus d'ouverture de Pipedrive). L'activité s'annule depuis cette fenêtre.
    private func logDoneActivity(type typeName: String, subject: String? = nil, for item: ActivityItem) async {
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }
        do {
            let logged = try await createDoneActivity(type: typeName, subject: subject, note: nil, for: item)
            rescheduleRequest = RescheduleRequest(item: item, logged: logged)
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// « Debrief call » : « Call effectué » avec le compte rendu écrit dans l'app ; « Décaler l'alerte » s'ouvre à la
    /// fermeture de la fenêtre. Renvoie le message d'erreur à afficher dans la fenêtre, nil si c'est enregistré.
    private func saveDebrief(_ runs: [DebriefRun], for item: ActivityItem) async -> String? {
        do {
            let logged = try await createDoneActivity(type: DebriefTemplate.typeName, subject: nil,
                                                      note: DebriefTemplate.html(from: runs), for: item)
            pendingReschedule = RescheduleRequest(item: item, logged: logged)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Crée dans Pipedrive une activité terminée datée de maintenant (type existant, texte par défaut = nom du type).
    private func createDoneActivity(type typeName: String, subject: String?, note: String?,
                                    for item: ActivityItem) async throws -> LoggedAlert {
        let type = try await feed.activityType(named: typeName, session: session)
        let api = try session.makeClient()
        let ownerID = try await session.ensureUserID()
        let label = subject ?? type.name
        let createdID = try await api.createDoneActivity(
            type: type, subject: label, date: Date(), ownerID: ownerID,
            dealID: item.activity.dealID, orgID: item.orgID, personID: item.person?.id ?? item.activity.personID,
            note: note
        )
        feed.invalidateTags(for: item)
        return LoggedAlert(activityID: createdID, label: label)
    }

    // MARK: Glisser le bloc vers la gauche : recharger sur place

    /// Recharge toute la liste depuis Pipedrive sans bouger (demandes d'Yves du 11/12 et du 14/12/2026 : alertes
    /// décalées ailleurs, liste pas à jour ; surtout ne pas remonter en haut). Une carte affichée qui n'a pas bougé
    /// (même date, même score), la plus proche du bloc glissé, reste au point près à la même hauteur de l'écran ; les
    /// cartes dont la date a changé partent à leur nouvelle place. Le message dit ce qui a changé.
    private func reloadInPlace(around item: ActivityItem) {
        guard !reloadingInPlace, !feed.isLoading else { return }
        reloadingInPlace = true
        let before = feed.items
        let positions = Dictionary(before.map { ($0.id, ListPosition($0)) }, uniquingKeysWith: { first, _ in first })
        // Cartes affichées au moment du geste, la plus proche du bloc glissé d'abord.
        let tops = listPlace.cardTops
        let origin = tops[item.id] ?? 0
        let onScreen = tops.sorted { abs($0.value - origin) < abs($1.value - origin) }
        show(Toast(message: "Rechargement de la liste…"))
        Task {
            await feed.reload(session: session, fresh: true, keepPlace: true)
            reloadingInPlace = false
            let after = Dictionary(feed.filteredItems.map { ($0.id, ListPosition($0)) },
                                   uniquingKeysWith: { first, _ in first })
            if let anchor = onScreen.first(where: { id, _ in after[id] != nil && after[id] == positions[id] }) {
                _ = feed.showPage(of: anchor.key)
                await keepPlace(of: anchor.key, at: anchor.value)
            }
            if let error = feed.errorMessage {
                show(Toast(message: "Rechargement impossible : \(error)", isError: true))
            } else {
                show(Toast(message: "✅ Liste à jour : \(FeedChanges(before: before, after: feed.items).summary)"))
            }
        }
    }

    /// Remet la carte `id` à `top` points du haut de l'écran, une fois la nouvelle liste dessinée.
    private func keepPlace(of id: Int, at top: CGFloat) async {
        try? await Task.sleep(for: .milliseconds(60))
        if listPlace.cardTops[id] == nil || listPlace.scrollView == nil {
            // Carte repoussée hors de la partie dessinée (beaucoup d'alertes arrivées au-dessus) : on l'amène d'abord
            // en haut de l'écran, puis on l'ajuste.
            keepPlaceTarget = id
            try? await Task.sleep(for: .milliseconds(120))
        }
        // Deux passes : la seconde rattrape les cartes du dessus mesurées entre-temps.
        for pause in [0, 300] {
            if pause > 0 { try? await Task.sleep(for: .milliseconds(pause)) }
            guard let current = listPlace.cardTops[id], listPlace.scroll(by: current - top) else { return }
        }
    }

    // MARK: Glisser le bloc : « Note pour Claude », « Analyse devis »

    private func swipeActions(for item: ActivityItem) -> [SwipeAction] {
        var actions = [
            SwipeAction(title: "Analyse\ndevis", icon: "doc.text.magnifyingglass", color: .signingOrange) {
                handle(.showQuotes, for: item)
            },
            SwipeAction(title: "Note pour\nClaude", icon: "bubble.left.and.text.bubble.right.fill", color: .purple) {
                handle(.noteForClaude, for: item)
            },
        ]
        // Contacts de la société, avec tous leurs boutons pour les joindre (demande d'Yves du 08/12/2026).
        if item.orgID != nil {
            actions.append(SwipeAction(title: "Autres\ncontacts", icon: "person.2.fill", color: .orange) {
                showOtherContacts(for: item)
            })
        }
        // Score de l'affaire (demande d'Yves du 25/11/2026) : saisi à la main (verrouillé), et, s'il l'est déjà,
        // retour en automatique en un clic.
        if item.deal != nil {
            actions.append(SwipeAction(title: "Modifier\nle score", icon: "slider.horizontal.3", color: .blue) {
                scoreItem = item
            })
            if item.scoreIsManual {
                actions.append(SwipeAction(title: "Score\nauto", icon: "lock.open.fill", color: .teal) {
                    Task { await unlockScore(for: item) }
                })
            }
        }
        return actions
    }

    /// « Autres contacts » : les contacts de la société de l'alerte (sans la personne de l'alerte).
    private func showOtherContacts(for item: ActivityItem) {
        guard let orgID = item.orgID else {
            explanation = "Aucune société n'est liée à cette alerte : pas d'autres contacts à proposer."
            return
        }
        let personID = item.person?.id ?? item.activity.personID
        let client = try? session.makeClient()
        otherContacts = OtherContactsRequest(organization: item.organizationName) {
            guard let client else { throw PipedriveError.validation("Connexion Pipedrive à vérifier dans Réglages") }
            return try await client.persons(organizationID: orgID, excluding: personID)
        }
    }

    /// « Modifier le score » : nouveau score de l'affaire, verrouillé à la main (« Source de la qualification » =
    /// Manuel), « Annuler » pendant 6 s. Renvoie un message d'erreur, ou nil si c'est fait.
    private func saveScore(_ value: Double, for item: ActivityItem) async -> String? {
        guard let deal = item.deal else { return "Aucune affaire liée à cette alerte : le score est un champ de l'affaire." }
        do {
            let fields = try await feed.scoreFields(session: session)
            try await session.makeClient().updateDealFields(id: deal.id, fields.manualValues(score: value))
            let locked = fields.sourceCode != nil && fields.manualOptionID != nil
            feed.replaceDeal(deal.with(score: value, manual: locked || deal.scoreIsManual))
            let text = FrenchFormat.number(value, maxDecimals: 1)
            let message = locked
                ? "🔒 Score \(text) verrouillé à la main (\(item.clientName))"
                : "✅ Score \(text) enregistré (\(item.clientName)) ; « Source de la qualification » introuvable"
            show(Toast(message: message) {
                await restoreScore(deal, fields: fields)
            })
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// « Annuler » : remet l'ancien score et l'ancienne source.
    private func restoreScore(_ old: DealSummary, fields: ScoreFields) async {
        do {
            try await session.makeClient().updateDealFields(id: old.id,
                                                           fields.restoreValues(score: old.score, manual: old.scoreIsManual))
            feed.replaceDeal(old)
            show(Toast(message: "Score remis à \(old.score.map { FrenchFormat.number($0, maxDecimals: 1) } ?? "vide")."))
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// « Score auto » : « Source de la qualification » repasse à « Extraction », le score redevient automatique.
    private func unlockScore(for item: ActivityItem) async {
        guard let deal = item.deal else { return }
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }
        do {
            let fields = try await feed.scoreFields(session: session)
            guard let values = fields.automaticValues else {
                showError("Valeur « Extraction » introuvable dans le champ « Source de la qualification ».")
                return
            }
            try await session.makeClient().updateDealFields(id: deal.id, values)
            feed.replaceDeal(deal.with(score: deal.score, manual: false))
            show(Toast(message: "🔓 Score repassé en automatique (\(item.clientName))") {
                await restoreScore(deal, fields: fields)
            })
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Un seul bloc ouvert à la fois.
    private func swipeBinding(for item: ActivityItem) -> Binding<Bool> {
        Binding(get: { swipedItemID == item.id }, set: { swipedItemID = $0 ? item.id : nil })
    }

    /// Enregistre la note sur l'affaire (sinon la personne, sinon la société), avec « Annuler » pendant 6 s.
    private func sendNoteForClaude(_ text: String, for item: ActivityItem) async {
        do {
            let api = try session.makeClient()
            let noteID = try await api.addNote(content: ClaudeNote.html(text), dealID: item.activity.dealID,
                                               personID: item.person?.id ?? item.activity.personID, orgID: item.orgID)
            // Temps réel (demande d'Yves du 08/11/2026) : Claude est prévenu une fois le délai d'annulation passé.
            let trigger = session.makeClaudeTrigger()
            let dealID = item.activity.dealID
            let fire: Task<Void, Never>? = trigger.map { trigger in
                Task {
                    do { try await Task.sleep(for: .seconds(6.5)) } catch { return }
                    do {
                        try await trigger.fire(text: ClaudeTrigger.payload(noteID: noteID, dealID: dealID))
                        // Claude traite la note en 30 s à 1 min : la carte se met à jour toute seule.
                        for delay in [40.0, 40.0, 60.0] {
                            try? await Task.sleep(for: .seconds(delay))
                            if await feed.refreshDeal(for: item, session: session) {
                                show(Toast(message: "✅ Claude a mis à jour l'analyse (\(item.clientName))."))
                                break
                            }
                        }
                    } catch {
                        showError("Note enregistrée, mais Claude n'a pas pu être prévenu : \(error.localizedDescription) Il la lira à 3h17 ou 12h17.")
                    }
                }
            }
            let when = trigger == nil ? "à sa prochaine analyse (3h17 ou 12h17)" : "dans une minute environ"
            show(Toast(message: "✅ Note pour Claude enregistrée (\(item.clientName)) : Claude la traite \(when).") {
                fire?.cancel()
                do {
                    try await session.makeClient().deleteNote(id: noteID)
                    show(Toast(message: "Note annulée."))
                } catch {
                    showError(error.localizedDescription)
                }
            })
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Bouton « Décaler » : nouvelle échéance dans Pipedrive (heure de Paris convertie en UTC), carte déplacée tout de
    /// suite dans la liste, « Annuler » 6 s remet l'ancienne date.
    /// `subject` : nouveau texte de la relance modifié dans la même fenêtre (nil = inchangé).
    private func reschedule(_ item: ActivityItem, day: String, parisTime: String?, subject: String? = nil) async {
        let old = item.activity
        let due = Reschedule.due(day: day, parisTime: parisTime, timeZone: parisTimeZone)
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }
        do {
            try await session.makeClient().rescheduleActivity(id: old.id, dueDate: due.date, dueTime: due.time,
                                                              subject: subject)
            var moved = old.withDue(date: due.date, time: due.time)
            if let subject { moved = moved.withSubject(subject) }
            feed.replaceActivity(moved)
            let textNote = subject == nil ? "" : ", texte modifié"
            show(Toast(message: "✅ Alerte décalée au \(moved.displayDate)\(textNote) (\(item.clientName))") {
                do {
                    try await session.makeClient().rescheduleActivity(id: old.id, dueDate: old.dueDate ?? due.date,
                                                                      dueTime: old.dueTime,
                                                                      subject: subject == nil ? nil : old.subject)
                    feed.replaceActivity(old)
                    show(Toast(message: subject == nil ? "Date remise au \(old.displayDate)."
                                                       : "Date et texte remis comme avant."))
                } catch {
                    showError(error.localizedDescription)
                }
            })
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// « Annuler » de la fenêtre « Décaler l'alerte » : supprime l'alerte qui vient d'être enregistrée.
    private func undoAction(for request: RescheduleRequest) -> (() async -> Bool)? {
        guard let logged = request.logged else { return nil }
        let item = request.item
        return { await undoActivity(logged.activityID, for: item) }
    }

    /// Supprime l'activité qui vient d'être enregistrée ; vrai si c'est fait.
    @discardableResult
    private func undoActivity(_ id: Int, for item: ActivityItem) async -> Bool {
        do {
            try await session.makeClient().deleteActivity(id: id)
            feed.invalidateTags(for: item)
            show(Toast(message: "Activité annulée."))
            return true
        } catch {
            showError(error.localizedDescription)
            return false
        }
    }

    /// Ouvre dans Superhuman le fil du dernier e-mail échangé avec le contact (retrouvé via Pipedrive).
    private func replyToLastMail(for item: ActivityItem) async {
        guard let personID = item.person?.id ?? item.activity.personID else {
            showError("Aucun contact lié à cette activité.")
            return
        }
        busyItemIDs.insert(item.id)
        defer { busyItemIDs.remove(item.id) }
        do {
            guard let hint = try await session.makeClient().lastMail(
                personID: personID, clientEmails: item.emailAddresses.map(\.address), myEmail: session.myEmail) else {
                explanation = ReplyMailText.noExchange
                return
            }
            // Toujours le fil existant, jamais un nouveau mail (demande d'Yves du 02/12/2026).
            guard let threadID = hint.gmailMessageID,
                  let url = ActionLinks.superhumanThread(account: session.myEmail, threadID: threadID,
                                                         template: session.superhumanTemplate) else {
                // Fil impossible à repérer depuis Pipedrive (il commence par un mail absent de Pipedrive) : rien ne
                // s'ouvre, on explique (demande d'Yves du 10/12/2026 : bouton grisé dans ce cas).
                explanation = ReplyMailText.threadUnknown
                return
            }
            open(url, failure: "Superhuman n'a pas pu s'ouvrir.")
        } catch {
            showError(error.localizedDescription)
        }
    }
}

/// Liste des numéros ou adresses, avec ceux qui ne conviennent pas grisés (ex. fixes pour WhatsApp). Pour les
/// numéros, le haut de la fenêtre montre la personne : sa fiche Pipedrive, un mail, les autres contacts de la société.
struct ChoiceSheet: View {
    let picker: ContactPicker
    @Environment(\.dismiss) private var dismiss
    @State private var showColleagues = false

    var body: some View {
        NavigationStack {
            List {
                if let card = picker.card {
                    Section {
                        ContactCardHeader(card: card, showColleagues: $showColleagues, finish: finish)
                    }
                    Section("Numéros") {
                        choiceRows
                    }
                } else {
                    choiceRows
                }
            }
            .navigationTitle(picker.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showColleagues) {
                if let card = picker.card {
                    ColleaguesView(card: card, finish: finish)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
        .presentationDetents(detents)
        .presentationBackground(.background)
    }

    private var detents: Set<PresentationDetent> {
        picker.card == nil ? [.medium, .large] : [.large]
    }

    @ViewBuilder
    private var choiceRows: some View {
        ForEach(picker.choices, id: \.self) { choice in
            Button {
                dismiss()
                picker.onPick(choice.value)
            } label: {
                ChoiceRowLabel(choice: choice)
            }
            .disabled(!choice.isEnabled)
        }
    }

    /// Ferme la fenêtre puis lance l'action (appel, fiche, mail).
    private func finish(_ action: @escaping () -> Void) {
        dismiss()
        action()
    }
}

private struct ChoiceRowLabel: View {
    let choice: ContactPicker.Choice

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(choice.display)
                .foregroundStyle(choice.isEnabled ? Color.primary : Color.secondary)
            Text([choice.label, choice.note].compactMap { $0 }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Nom de la personne en grand, puis trois boutons bien visibles : sa fiche Pipedrive, un mail, les autres contacts.
private struct ContactCardHeader: View {
    let card: ContactPicker.Card
    @Binding var showColleagues: Bool
    let finish: (@escaping () -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name)
                    .font(.title2.weight(.bold))
                if let organization = card.organization, !organization.isEmpty {
                    Text(organization)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                Button {
                    finish { card.open(card.profileURL) }
                } label: {
                    CardActionLabel(title: "Fiche Pipedrive", icon: "person.crop.circle.fill",
                                    color: ButtonRowStyle.alerts.color, enabled: card.profileURL != nil)
                }
                .buttonStyle(.borderless)
                .disabled(card.profileURL == nil)

                if card.emails.count > 1 {
                    Menu {
                        ForEach(card.emails, id: \.self) { address in
                            Button(address) {
                                finish { card.open(card.mailURL(address)) }
                            }
                        }
                    } label: {
                        CardActionLabel(title: "Envoyer un mail", icon: "envelope.fill",
                                        color: ButtonRowStyle.mails.color, enabled: true)
                    }
                    .buttonStyle(.borderless)
                } else {
                    Button {
                        if let address = card.emails.first {
                            finish { card.open(card.mailURL(address)) }
                        }
                    } label: {
                        CardActionLabel(title: "Envoyer un mail", icon: "envelope.fill",
                                        color: ButtonRowStyle.mails.color, enabled: !card.emails.isEmpty)
                    }
                    .buttonStyle(.borderless)
                    .disabled(card.emails.isEmpty)
                }

                Button {
                    showColleagues = true
                } label: {
                    CardActionLabel(title: "Autres contacts", icon: "person.2.fill",
                                    color: ButtonRowStyle.contact.color, enabled: card.colleagues != nil)
                }
                .buttonStyle(.borderless)
                .disabled(card.colleagues == nil)
            }
        }
        .padding(.vertical, 6)
    }
}

/// Bouton façon app Contacts : pastille ronde et libellé dessous.
private struct CardActionLabel: View {
    let title: String
    let icon: String
    let color: Color
    let enabled: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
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
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill((enabled ? color : Color.gray).opacity(0.1)))
    }
}

/// « Autres contacts » : les contacts de la société, avec leurs numéros (même bouton que celui touché), leurs
/// adresses et leur fiche Pipedrive.
private struct ColleaguesView: View {
    let card: ContactPicker.Card
    let finish: (@escaping () -> Void) -> Void
    @State private var people: [PersonContact]?
    @State private var error: String?

    var body: some View {
        List {
            if let people {
                if people.isEmpty {
                    Text("Aucun autre contact pour cette société dans Pipedrive.")
                        .foregroundStyle(.secondary)
                }
                ForEach(people) { person in
                    Section {
                        Button {
                            finish { card.open(card.personURL(person.id)) }
                        } label: {
                            HStack {
                                Text(person.name)
                                    .font(.headline)
                                    .foregroundStyle(Color.primary)
                                Spacer()
                                Label("Fiche", systemImage: "person.crop.circle")
                                    .font(.subheadline)
                                    .foregroundStyle(ButtonRowStyle.alerts.color)
                            }
                        }
                        ForEach(numbers(of: person), id: \.self) { choice in
                            Button {
                                finish { card.call(choice.value) }
                            } label: {
                                ChoiceRowLabel(choice: choice)
                            }
                            .disabled(!choice.isEnabled)
                        }
                        ForEach(person.emails, id: \.self) { email in
                            Button {
                                finish { card.open(card.mailURL(email.value)) }
                            } label: {
                                Label(email.value, systemImage: "envelope")
                                    .foregroundStyle(Color.primary)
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
        .navigationTitle(card.organization ?? "Autres contacts")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func numbers(of person: PersonContact) -> [ContactPicker.Choice] {
        person.callableNumbers.map { number in
            let usable = card.isUsable(number.e164)
            return ContactPicker.Choice(label: number.label, display: PhoneNumber.display(number.e164),
                                        value: number.e164, isEnabled: usable,
                                        note: usable ? nil : "pas de WhatsApp (fixe)")
        }
    }

    private func load() async {
        guard people == nil, let colleagues = card.colleagues else { return }
        do {
            people = try await colleagues()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private extension ActivityAction {
    var isLeexi: Bool {
        if case .showLeexi = self { return true }
        return false
    }
}

/// Activité terminée qui vient d'être enregistrée (« Répondeur ON/OFF », « Call effectué »…), annulable depuis la
/// fenêtre « Décaler l'alerte » qui s'ouvre ensuite.
struct LoggedAlert: Hashable {
    let activityID: Int
    let label: String
}

/// Fenêtre « Décaler l'alerte » : ouverte par le bouton « Décaler la date », ou juste après une alerte enregistrée.
struct RescheduleRequest: Identifiable {
    let item: ActivityItem
    var logged: LoggedAlert? = nil
    var id: Int { item.id }
}

/// Position du haut de la liste pendant le défilement (masquage de la barre du haut).
private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
