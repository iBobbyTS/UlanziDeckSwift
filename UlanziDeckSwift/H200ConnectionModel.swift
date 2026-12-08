import AppKit
import Combine
import Foundation

private nonisolated struct RuntimeSlotID: Hashable {
    let pageID: String
    let keyID: Int
}

private nonisolated struct RuntimeInstanceID: Hashable {
    let rawValue: Int
}

/// 统一决定 runtime 恢复时是保留快照并等待原定时间，还是立即刷新。
nonisolated enum DeckRefreshResumeDecision: Equatable {
    case refreshNow
    case wait(TimeInterval)

    static func resolve(
        lastSuccessfulRefreshAt: Date?,
        hasSnapshot: Bool,
        interval: TimeInterval,
        now: Date
    ) -> Self {
        guard hasSnapshot, let lastSuccessfulRefreshAt else {
            return .refreshNow
        }

        let remaining = interval - now.timeIntervalSince(lastSuccessfulRefreshAt)
        return remaining > 0 ? .wait(remaining) : .refreshNow
    }
}

/// New API 只追当前 Unix 时间桶；请求完成后的缺失重试至少等待 5 秒。
nonisolated enum NewAPIAggregationRefreshDecision: Equatable {
    case refreshNow
    case wait(TimeInterval)

    static func resume(
        aggregationBin: NewAPIAggregationBin,
        latestSeriesTimestamp: Int?,
        now: Date
    ) -> Self {
        let timeline = Timeline(aggregationBin: aggregationBin, now: now)
        if latestSeriesTimestamp == timeline.currentBucketStart {
            return .wait(timeline.nextBucketRelease.timeIntervalSince(now))
        }
        let remaining = timeline.currentBucketRelease.timeIntervalSince(now)
        return remaining > 0 ? .wait(remaining) : .refreshNow
    }

    static func afterRequest(
        aggregationBin: NewAPIAggregationBin,
        latestSeriesTimestamp: Int?,
        now: Date
    ) -> Self {
        let timeline = Timeline(aggregationBin: aggregationBin, now: now)
        if latestSeriesTimestamp == timeline.currentBucketStart {
            return .wait(timeline.nextBucketRelease.timeIntervalSince(now))
        }

        let retryDate = now.addingTimeInterval(5)
        let retryTimeline = Timeline(aggregationBin: aggregationBin, now: retryDate)
        let fireDate = max(retryDate, retryTimeline.currentBucketRelease)
        return .wait(fireDate.timeIntervalSince(now))
    }

    private struct Timeline {
        let aggregationBin: NewAPIAggregationBin
        let currentBucketStart: Int

        init(aggregationBin: NewAPIAggregationBin, now: Date) {
            self.aggregationBin = aggregationBin
            currentBucketStart = Int(
                floor(now.timeIntervalSince1970 / TimeInterval(aggregationBin.seconds))
            ) * aggregationBin.seconds
        }

        var currentBucketRelease: Date {
            Date(timeIntervalSince1970: TimeInterval(currentBucketStart + 5))
        }

        var nextBucketRelease: Date {
            Date(timeIntervalSince1970: TimeInterval(currentBucketStart + aggregationBin.seconds + 5))
        }
    }
}

@MainActor
final class H200ConnectionModel: ObservableObject {
    @Published private(set) var status: H200ConnectionStatus = .checking
    @Published private(set) var syncSummary: H200DeckSyncSummary?
    @Published private(set) var interactionState = DeckGridInteractionState(layout: .h200Prototype)
    @Published private(set) var brightnessPercent = DeckBrightnessConfiguration.defaultPercent
    @Published private(set) var followsBuiltInDisplayBrightness = false
    @Published private(set) var mihoyoLoginState: MihoyoLoginState = .notLoggedIn
    @Published var alert: H200ConnectionAlert?

    private let layout = DeckGridLayout.h200Prototype
    private let discovery: H200Discovering
    private let syncer: H200DeckSyncing
    private let configurationStore: DeckConfigurationStoring
    private let folderOpener: FinderFolderOpening
    private let fileOpener: FinderFileOpening
    private let webPageOpener: WebPageOpening
    private let webPageMetadataFetcher: WebPageMetadataFetching
    private let smbServerConnector: SMBServerConnecting
    private let sub2APIFetcher: Sub2APIFetching
    private let newAPIFetcher: NewAPIFetching
    private let newAPIBalanceFetcher: NewAPIBalanceFetching
    private let codexUsageFetcher: CodexUsageFetching
    private let zcodeUsageFetcher: ZcodeUsageFetching
    private let antigravityUsageFetcher: AntigravityUsageFetching
    private let mihoyoGameService: MihoyoGameServicing
    private let mihoyoSessionStore: MihoyoSessionStoring
    private let pageFolderAutoReturnTimer: PageFolderAutoReturnTimer
    private let builtInDisplayBrightnessMonitor: BuiltInDisplayBrightnessMonitor
    private let nightShiftMonitor: NightShiftMonitor
    private var isTogglingNightShift = false
    private var colorTemperatureKelvin: Double?
    private var hasPersistedBrightnessPercent: Bool
    private var mihoyoSession: MihoyoLoginSession?
    private let longPressDurationNanoseconds: UInt64
    private let mihoyoLoginPollNanoseconds: UInt64
    private let deviceCommandQueue = DispatchQueue(label: "com.iBobby.UlanziDeckSwift.H200DeviceCommands")
    private let deviceMonitor: H200DeviceMonitoring
    private let networkMonitor: DeckNetworkMonitoring
    private var pendingDeviceMatched = false
    private var longPressTasks: [Int: Task<Void, Never>] = [:]
    private var longPressResetKeyIDs: Set<Int> = []
    private var brightnessUpdateRevision = 0
    private var brightnessUpdateInProgress = false
    private var latestBrightnessUpdate: BrightnessUpdateRequest?
    private var deviceCommandGeneration = 0
    private var hasCompletedStartupSync = false
    private var displayRevision = 0
    private var needsFullDisplaySyncAfterStartup = false
    private var nextRuntimeInstanceRawValue = 0
    private var runtimeInstancesBySlot: [RuntimeSlotID: RuntimeInstanceID] = [:]
    private var runtimeSlotsByInstance: [RuntimeInstanceID: RuntimeSlotID] = [:]
    private var runtimeKindsByInstance: [RuntimeInstanceID: DeckKeyScheduledRuntime] = [:]
    private var sub2APITimers: [RuntimeInstanceID: Timer] = [:]
    private var sub2APINextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var sub2APIFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var sub2APIGroupListTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var sub2APIGroupListRefreshTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var sub2APIGroupListRefreshFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var sub2APIGroupListLastRequestNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var sub2APITokenPausedInstances: Set<RuntimeInstanceID> = []
    private var sub2APIBalanceTimers: [RuntimeInstanceID: Timer] = [:]
    private var sub2APIBalanceNextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var sub2APIBalanceFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var sub2APIBalanceTokenPausedInstances: Set<RuntimeInstanceID> = []
    private var sub2APIDailyCostTimers: [RuntimeInstanceID: Timer] = [:]
    private var sub2APIDailyCostNextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var sub2APIDailyCostFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var sub2APIDailyCostRequestIDs: [RuntimeInstanceID: UUID] = [:]
    private var sub2APIDailyCostTokenPausedInstances: Set<RuntimeInstanceID> = []
    private var newAPITimers: [RuntimeInstanceID: Timer] = [:]
    private var newAPINextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var newAPIFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var newAPIRequestIDs: [RuntimeInstanceID: UUID] = [:]
    private var newAPIGroupListTasks: [String: Task<Void, Never>] = [:]
    private var newAPIGroupListRequestIDs: [String: UUID] = [:]
    private var newAPIBalanceTimers: [RuntimeInstanceID: Timer] = [:]
    private var newAPIBalanceNextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var newAPIBalanceFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var newAPIBalanceRequestIDs: [RuntimeInstanceID: UUID] = [:]
    private var newAPIBalanceUnauthorizedPausedInstances: Set<RuntimeInstanceID> = []
    private var sub2APIAuthRefreshTasks: [String: Task<Sub2APIAuthInfo?, Never>] = [:]
    private var codexUsageTimers: [RuntimeInstanceID: Timer] = [:]
    private var codexUsageNextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var codexUsageFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var codexUsageRequestIDs: [RuntimeInstanceID: UUID] = [:]
    private var webPageMetadataTasks: [Int: Task<Void, Never>] = [:]
    private var webPageMetadataFetchedURLStrings: [Int: String] = [:]
    private var mihoyoLoginTask: Task<Void, Never>?
    private var mihoyoGameTimers: [RuntimeInstanceID: Timer] = [:]
    private var mihoyoGameNextFireNanoseconds: [RuntimeInstanceID: UInt64] = [:]
    private var mihoyoGameFetchTasks: [RuntimeInstanceID: Task<Void, Never>] = [:]
    private var dailyReminderTimer: Timer?
    private let sub2APIRefreshSecondDuration: TimeInterval

    var pendingSub2APIDailyCostRequestIDs: Set<UUID> {
        Set(sub2APIDailyCostRequestIDs.values)
    }
    private let sub2APIGroupListMinimumIntervalNanoseconds: UInt64
    private let codexUsageRefreshMinuteDuration: TimeInterval
    private let mihoyoGameRefreshMinuteDuration: TimeInterval
    private let sub2APILocalTimezoneIDResolver: () -> String

    private struct BrightnessUpdateRequest {
        let percent: Int
    }

    private struct Sub2APIDataSourceSignature: Equatable {
        let instanceID: String
        let baseURL: String
        let bearerKey: String
        let refreshInterval: Int
    }

    nonisolated static func makeDefaultDeviceMonitor() -> H200DeviceMonitoring {
        H200NoopDeviceMonitor()
    }

    nonisolated static func makeDefaultNetworkMonitor() -> DeckNetworkMonitoring {
        DeckNoopNetworkMonitor()
    }

    init(
        discovery: H200Discovering = H200HIDDiscovery(),
        deviceMonitor: H200DeviceMonitoring = makeDefaultDeviceMonitor(),
        networkMonitor: DeckNetworkMonitoring = makeDefaultNetworkMonitor(),
        syncer: H200DeckSyncing = H200HIDDeckSyncer(),
        configurationStore: DeckConfigurationStoring = UserDefaultsDeckConfigurationStore(),
        folderOpener: FinderFolderOpening? = nil,
        fileOpener: FinderFileOpening? = nil,
        webPageOpener: WebPageOpening? = nil,
        webPageMetadataFetcher: WebPageMetadataFetching = WebPageMetadataFetcher(),
        smbServerConnector: SMBServerConnecting? = nil,
        sub2APIFetcher: Sub2APIFetching = Sub2APIFetcher(),
        newAPIFetcher: NewAPIFetching = NewAPIFetcher(),
        newAPIBalanceFetcher: NewAPIBalanceFetching = NewAPIBalanceFetcher(),
        codexUsageFetcher: CodexUsageFetching = CodexUsageFetcher(),
        zcodeUsageFetcher: ZcodeUsageFetching = ZcodeUsageFetcher(),
        antigravityUsageFetcher: AntigravityUsageFetching = AntigravityUsageFetcher(),
        mihoyoGameService: MihoyoGameServicing = MihoyoGameClient(),
        mihoyoSessionStore: MihoyoSessionStoring = KeychainMihoyoSessionStore(),
        longPressDurationNanoseconds: UInt64 = 1_000_000_000,
        mihoyoLoginPollNanoseconds: UInt64 = 2_000_000_000,
        sub2APIRefreshSecondDuration: TimeInterval = 1,
        sub2APIGroupListMinimumIntervalNanoseconds: UInt64 = 2_000_000_000,
        codexUsageRefreshMinuteDuration: TimeInterval = 60,
        mihoyoGameRefreshMinuteDuration: TimeInterval = 60,
        pageFolderAutoReturnDurationNanoseconds: UInt64 = 30_000_000_000,
        builtInDisplayBrightnessMonitor: BuiltInDisplayBrightnessMonitor? = nil,
        nightShiftMonitor: NightShiftMonitor? = nil,
        sub2APILocalTimezoneIDResolver: @escaping () -> String = { TimeZone.current.identifier }
    ) {
        self.discovery = discovery
        self.deviceMonitor = deviceMonitor
        self.networkMonitor = networkMonitor
        self.syncer = syncer
        self.configurationStore = configurationStore
        self.folderOpener = folderOpener ?? FinderFolderOpener()
        self.fileOpener = fileOpener ?? FinderFileOpener()
        self.webPageOpener = webPageOpener ?? WebPageOpener()
        self.webPageMetadataFetcher = webPageMetadataFetcher
        self.smbServerConnector = smbServerConnector ?? SMBServerConnector()
        self.sub2APIFetcher = sub2APIFetcher
        self.newAPIFetcher = newAPIFetcher
        self.newAPIBalanceFetcher = newAPIBalanceFetcher
        self.codexUsageFetcher = codexUsageFetcher
        self.zcodeUsageFetcher = zcodeUsageFetcher
        self.antigravityUsageFetcher = antigravityUsageFetcher
        self.mihoyoGameService = mihoyoGameService
        self.mihoyoSessionStore = mihoyoSessionStore
        self.pageFolderAutoReturnTimer = PageFolderAutoReturnTimer(
            durationNanoseconds: pageFolderAutoReturnDurationNanoseconds
        )
        self.builtInDisplayBrightnessMonitor = builtInDisplayBrightnessMonitor
            ?? BuiltInDisplayBrightnessMonitor()
        self.nightShiftMonitor = nightShiftMonitor ?? NightShiftMonitor()
        self.longPressDurationNanoseconds = longPressDurationNanoseconds
        self.mihoyoLoginPollNanoseconds = mihoyoLoginPollNanoseconds
        self.sub2APIRefreshSecondDuration = sub2APIRefreshSecondDuration
        self.sub2APIGroupListMinimumIntervalNanoseconds = sub2APIGroupListMinimumIntervalNanoseconds
        self.codexUsageRefreshMinuteDuration = codexUsageRefreshMinuteDuration
        self.mihoyoGameRefreshMinuteDuration = mihoyoGameRefreshMinuteDuration
        self.sub2APILocalTimezoneIDResolver = sub2APILocalTimezoneIDResolver
        interactionState = configurationStore.loadInteractionState(for: layout) ?? DeckGridInteractionState(layout: layout)
        let loadedBrightnessPercent = configurationStore.loadBrightnessPercent()
        hasPersistedBrightnessPercent = loadedBrightnessPercent != nil
        brightnessPercent = loadedBrightnessPercent ?? DeckBrightnessConfiguration.defaultPercent
        followsBuiltInDisplayBrightness = configurationStore.loadFollowsBuiltInDisplayBrightness()
        if brightnessPercent == 0 {
            syncer.setInternalRefreshPaused(true)
        }
        mihoyoSession = mihoyoSessionStore.loadSession()
        if let mihoyoSession {
            mihoyoLoginState = .loggedIn(accountID: mihoyoSession.accountID)
        }
        if interactionState.resetDailyReminders() {
            _ = configurationStore.saveInteractionState(interactionState, for: layout)
        }
        pageFolderAutoReturnTimer.onTimeout = { [weak self] in
            self?.goBackPage()
        }
        self.builtInDisplayBrightnessMonitor.onBrightnessChange = { [weak self] brightness in
            self?.builtInDisplayBrightnessChanged(to: brightness)
        }
        self.nightShiftMonitor.onStateChange = { [weak self] state in
            self?.nightShiftStateChanged(to: state)
        }
        if followsBuiltInDisplayBrightness {
            self.builtInDisplayBrightnessMonitor.start()
        }
        updateNightShiftMonitoring()
        self.syncer.setInputHandler { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleInputEvent(event)
            }
        }
        self.deviceMonitor.onDeviceMatched = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.handleDeviceMatched()
            }
        }
        self.deviceMonitor.onDeviceRemoved = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.handleDeviceRemoved()
            }
        }
        self.deviceMonitor.start()
        self.networkMonitor.onPathSatisfied = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                self?.handleNetworkPathSatisfied()
            }
        }
        self.networkMonitor.start()
        dailyReminderTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.interactionState.resetDailyReminders() {
                self.persistCurrentConfiguration()
                self.syncCurrentDisplays()
            }
        }
    }

    deinit {
        dailyReminderTimer?.invalidate()
        let syncer = syncer
        let monitor = deviceMonitor
        monitor.stop()
        let networkMonitor = self.networkMonitor
        networkMonitor.stop()
        mihoyoLoginTask?.cancel()
        for timer in sub2APITimers.values {
            timer.invalidate()
        }
        for task in sub2APIFetchTasks.values {
            task.cancel()
        }
        for task in sub2APIGroupListTasks.values {
            task.cancel()
        }
        for task in sub2APIGroupListRefreshTasks.values {
            task.cancel()
        }
        for timer in sub2APIBalanceTimers.values { timer.invalidate() }
        for task in sub2APIBalanceFetchTasks.values { task.cancel() }
        for timer in sub2APIDailyCostTimers.values { timer.invalidate() }
        for task in sub2APIDailyCostFetchTasks.values { task.cancel() }
        sub2APIDailyCostRequestIDs.removeAll()
        for timer in newAPITimers.values { timer.invalidate() }
        for task in newAPIFetchTasks.values { task.cancel() }
        for task in newAPIGroupListTasks.values { task.cancel() }
        for timer in newAPIBalanceTimers.values { timer.invalidate() }
        for task in newAPIBalanceFetchTasks.values { task.cancel() }
        newAPIBalanceRequestIDs.removeAll()
        for task in sub2APIAuthRefreshTasks.values { task.cancel() }
        for timer in codexUsageTimers.values {
            timer.invalidate()
        }
        for task in codexUsageFetchTasks.values {
            task.cancel()
        }
        for task in webPageMetadataTasks.values {
            task.cancel()
        }
        for timer in mihoyoGameTimers.values {
            timer.invalidate()
        }
        for task in mihoyoGameFetchTasks.values {
            task.cancel()
        }
        syncer.setInputHandler(nil)
        deviceCommandQueue.async {
            syncer.close()
        }
    }

    var connectedDevice: H200DeviceIdentity? {
        if case let .connected(device) = status {
            return device
        }

        return nil
    }

    func checkOnLaunch() {
        guard status == .checking else {
            return
        }

        refresh()
        if canRunInternalRefresh, mihoyoSession != nil {
            refreshAssignedMihoyoGameStatuses()
        }
    }

    func retry() {
        alert = nil
        DispatchQueue.main.async { [weak self] in
            self?.refresh()
        }
    }

    func quit() {
        NSApplication.shared.terminate(nil)
    }

    func selectKey(keyID: Int) {
        interactionState.select(keyID: keyID)
    }

    func clearKeyFunction(keyID: Int) {
        guard interactionState.canDeleteFunction(keyID: keyID) else {
            return
        }

        cancelWebPageMetadataTask(for: keyID)
        webPageMetadataFetchedURLStrings[keyID] = nil
        destroyRuntimeInstance(for: keyID, clearsConfigurationRuntimeState: true)
        guard interactionState.clearFunction(keyID: keyID) else {
            return
        }

        reconcileRuntimeInstancesWithInteractionState()
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: keyID)
    }

    func swapSquareKeyConfigurations(sourceKeyID: Int, targetKeyID: Int) {
        swapSquareKeyConfigurations(
            sourcePageID: interactionState.currentPageID,
            sourceKeyID: sourceKeyID,
            targetPageID: interactionState.currentPageID,
            targetKeyID: targetKeyID
        )
    }

    func swapSquareKeyConfigurations(
        sourcePageID: String,
        sourceKeyID: Int,
        targetPageID: String,
        targetKeyID: Int
    ) {
        guard interactionState.canSwapSquareConfigurations(
            sourcePageID: sourcePageID,
            sourceKeyID: sourceKeyID,
            targetPageID: targetPageID,
            targetKeyID: targetKeyID
        ) else {
            return
        }

        if sourcePageID == interactionState.currentPageID { _ = ensureRuntimeInstance(for: sourceKeyID) }
        if targetPageID == interactionState.currentPageID { _ = ensureRuntimeInstance(for: targetKeyID) }
        let sourceInstanceID = runtimeInstanceID(for: sourceKeyID, pageID: sourcePageID)
        let targetInstanceID = runtimeInstanceID(for: targetKeyID, pageID: targetPageID)
        if sourcePageID == interactionState.currentPageID { cancelLongPressRuntime(for: sourceKeyID) }
        if targetPageID == interactionState.currentPageID { cancelLongPressRuntime(for: targetKeyID) }
        cancelWebPageMetadataTask(for: sourceKeyID)
        cancelWebPageMetadataTask(for: targetKeyID)
        cancelNewAPIGroupListTask(for: sourceKeyID)
        cancelNewAPIGroupListTask(for: targetKeyID)
        webPageMetadataFetchedURLStrings[sourceKeyID] = nil
        webPageMetadataFetchedURLStrings[targetKeyID] = nil
        guard interactionState.swapSquareConfigurations(
            sourcePageID: sourcePageID,
            sourceKeyID: sourceKeyID,
            targetPageID: targetPageID,
            targetKeyID: targetKeyID
        ) else {
            return
        }
        swapRuntimeInstances(
            sourceKeyID: sourceKeyID,
            targetKeyID: targetKeyID,
            sourcePageID: sourcePageID,
            targetPageID: targetPageID,
            sourceInstanceID: sourceInstanceID,
            targetInstanceID: targetInstanceID
        )
        reconcileRuntimeInstancesWithInteractionState()

        persistCurrentConfiguration()
        if sourcePageID == interactionState.currentPageID,
           targetPageID == interactionState.currentPageID {
            syncKeyDisplays(keyIDs: [sourceKeyID, targetKeyID])
        } else {
            if sourcePageID == interactionState.currentPageID {
                syncKeyDisplay(keyID: sourceKeyID)
            }
            if targetPageID == interactionState.currentPageID {
                syncKeyDisplay(keyID: targetKeyID)
            }
        }
    }

    func navigateKey(keyID: Int) {
        switch interactionState.configuration(for: keyID)?.function {
        case .pageFolder:
            enterPageFolder(for: keyID)
        case .pageBack:
            goBackPage()
        case .previousPage, .nextPage:
            return
        default:
            return
        }
    }

    func setKeyDisplayMode(_ displayMode: DeckKeyDisplayMode, for keyID: Int) {
        guard interactionState.setDisplayMode(displayMode, for: keyID) else {
            return
        }

        if displayMode != .function {
            if let instanceID = runtimeInstanceID(for: keyID) {
                pauseRuntimeInstance(instanceID)
            }
        } else {
            resumeCurrentPageRuntime()
        }
        reconcileRuntimeInstancesWithInteractionState()
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: keyID)
    }

    private func enterPageFolder(for keyID: Int) {
        guard interactionState.pageID(for: keyID) != nil else {
            return
        }

        cancelCurrentPageRuntime()
        cancelAllWebPageMetadataTasks()
        webPageMetadataFetchedURLStrings.removeAll()
        guard interactionState.enterPageFolder(keyID: keyID) else {
            startCurrentPageRuntime()
            return
        }

        syncCurrentDisplays()
        startCurrentPageRuntime()
        updatePageFolderAutoReturnTimer()
    }

    private func goBackPage() {
        guard !interactionState.isOnRootPage else {
            return
        }

        cancelCurrentPageRuntime()
        cancelAllWebPageMetadataTasks()
        webPageMetadataFetchedURLStrings.removeAll()
        guard interactionState.goBackPage() else {
            startCurrentPageRuntime()
            return
        }

        syncCurrentDisplays()
        startCurrentPageRuntime()
        updatePageFolderAutoReturnTimer()
    }

    func addRootPageAfterCurrent() {
        guard interactionState.canAddRootPage else {
            return
        }

        cancelCurrentPageRuntime()
        cancelAllWebPageMetadataTasks()
        webPageMetadataFetchedURLStrings.removeAll()
        guard interactionState.addRootPageAfterCurrent() else {
            startCurrentPageRuntime()
            return
        }

        reconcileRuntimeInstancesWithInteractionState()
        persistCurrentConfiguration()
        syncCurrentDisplays()
        startCurrentPageRuntime()
    }

    func deleteCurrentRootPage() {
        guard interactionState.canDeleteCurrentRootPage else {
            return
        }

        cancelCurrentPageRuntime()
        cancelAllWebPageMetadataTasks()
        webPageMetadataFetchedURLStrings.removeAll()
        guard interactionState.deleteCurrentRootPage() else {
            startCurrentPageRuntime()
            return
        }

        reconcileRuntimeInstancesWithInteractionState()
        persistCurrentConfiguration()
        syncCurrentDisplays()
        startCurrentPageRuntime()
    }

    func selectRootPage(pageID: String) {
        guard interactionState.canGoToRootPage(id: pageID) else {
            return
        }

        navigateRootPage {
            $0.goToRootPage(id: pageID)
        }
    }

    private func goToPreviousRootPage() {
        guard interactionState.canGoToPreviousRootPage else {
            return
        }

        navigateRootPage {
            $0.goToPreviousRootPage()
        }
    }

    private func goToNextRootPage() {
        guard interactionState.canGoToNextRootPage else {
            return
        }

        navigateRootPage {
            $0.goToNextRootPage()
        }
    }

    private func navigateRootPage(_ navigate: (inout DeckGridInteractionState) -> Bool) {
        guard interactionState.isOnRootPage else {
            return
        }

        cancelCurrentPageRuntime()
        cancelAllWebPageMetadataTasks()
        webPageMetadataFetchedURLStrings.removeAll()
        guard navigate(&interactionState) else {
            startCurrentPageRuntime()
            return
        }

        syncCurrentDisplays()
        startCurrentPageRuntime()
    }

    private func beginKeyPress(keyID: Int) {
        guard interactionState.beginPress(keyID: keyID) else {
            return
        }

        longPressResetKeyIDs.remove(keyID)
        longPressTasks[keyID]?.cancel()
        let longPressDurationNanoseconds = longPressDurationNanoseconds
        longPressTasks[keyID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: longPressDurationNanoseconds)
            guard !Task.isCancelled else {
                return
            }

            self?.completeLongPress(keyID: keyID)
        }
    }

    private func endKeyPress(keyID: Int) {
        guard interactionState.isPressed(keyID: keyID) else {
            return
        }

        longPressTasks[keyID]?.cancel()
        longPressTasks[keyID] = nil
        let didResetByLongPress = longPressResetKeyIDs.remove(keyID) != nil
        interactionState.endPress(keyID: keyID)

        guard !didResetByLongPress else {
            return
        }

        let runtimeAction = interactionState.configuration(for: keyID)?.function.pressRuntimeAction ?? .none
        switch runtimeAction {
        case .incrementTally:
            if interactionState.triggerShortPress(keyID: keyID) {
                persistCurrentConfiguration()
                syncKeyDisplay(keyID: keyID)
            }
        case .incrementDailyReminder:
            if interactionState.triggerShortPress(keyID: keyID) {
                persistCurrentConfiguration()
                syncKeyDisplay(keyID: keyID)
            }
        case .openFolder:
            openFolder(for: keyID)
        case .openFile:
            openFile(for: keyID)
        case .openWebPage:
            openWebPage(for: keyID)
        case .connectSMBServer:
            connectSMBServer(for: keyID)
        case .refreshSub2API:
            fetchSub2API(for: keyID)
        case .refreshSub2APIBalance:
            fetchSub2APIBalance(for: keyID)
        case .refreshSub2APIDailyCost:
            fetchSub2APIDailyCost(for: keyID)
        case .refreshNewAPIModelAvailability:
            fetchNewAPIModelAvailability(for: keyID)
        case .refreshNewAPIBalance:
            fetchNewAPIBalance(for: keyID)
        case .refreshCodexUsage:
            fetchCodexUsage(for: keyID)
        case .refreshMihoyoGame:
            fetchMihoyoGameStatus(for: keyID)
        case .enterPage:
            enterPageFolder(for: keyID)
        case .goBackPage:
            goBackPage()
        case .previousRootPage:
            goToPreviousRootPage()
        case .nextRootPage:
            goToNextRootPage()
        case .toggleNightShift:
            toggleNightShift()
        case .shellCommand:
            if let configuration = interactionState.configuration(for: keyID)?.shellCommand {
                ShellCommandExecutor.shared.execute(shell: configuration.normalizedShell, command: configuration.normalizedCommand)
            }
        case .none:
            return
        }
    }

    func assignSelectedFunction(_ function: DeckKeyFunction) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.configuration(for: selectedKeyID)?.function == function {
            clearKeyFunction(keyID: selectedKeyID)
            return
        }

        let previousInstanceID = runtimeInstanceID(for: selectedKeyID)
        cancelNewAPIGroupListTask(for: selectedKeyID)
        cancelWebPageMetadataTask(for: selectedKeyID)
        webPageMetadataFetchedURLStrings[selectedKeyID] = nil
        if interactionState.assign(function, to: selectedKeyID) {
            if let previousInstanceID {
                destroyRuntimeInstance(previousInstanceID, clearsConfigurationRuntimeState: true)
            }
            clearConfigurationRuntimeState(
                for: runtimeSlotID(for: selectedKeyID),
                kind: function.scheduledRuntime
            )
            reconcileRuntimeInstancesWithInteractionState()
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
            if function == .sub2API {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                fetchSub2API(for: selectedKeyID)
                scheduleSub2APIGroupListRefresh(for: selectedKeyID)
            }
            if function == .sub2APIBalance {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                fetchSub2APIBalance(for: selectedKeyID)
            }
            if function == .sub2APIDailyCost {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                fetchSub2APIDailyCost(for: selectedKeyID)
            }
            if function == .newAPIModelAvailability {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                fetchNewAPIModelAvailability(for: selectedKeyID)
            }
            if function == .newAPIBalance {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                fetchNewAPIBalance(for: selectedKeyID)
            }
            if function.isUsage {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                let configuration = interactionState.codexUsageConfiguration(for: selectedKeyID)
                if Self.canRefreshUsage(configuration) {
                    fetchCodexUsage(for: selectedKeyID)
                }
            }
            if function.game != nil {
                _ = ensureRuntimeInstance(for: selectedKeyID)
                startMihoyoGameTimer(for: selectedKeyID)
                fetchMihoyoGameStatus(for: selectedKeyID)
            }
        }
    }

    func setSelectedTallyDefaultValue(_ value: Int) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.setTallyDefaultValue(value, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func updateSelectedDailyReminder(text: String? = nil, isCountUp: Bool? = nil, count: Int? = nil, resetMinutes: Int? = nil) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.updateDailyReminder(for: selectedKeyID, text: text, isCountUp: isCountUp, count: count, resetMinutes: resetMinutes)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedFolderConfiguration(_ configuration: DeckKeyOpenFolderConfiguration) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.setFolderConfiguration(configuration, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedFolderName(_ name: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        setFolderName(name, for: selectedKeyID)
    }

    func previewButtonVisualName(_ name: String, for keyID: Int) {
        previewButtonVisualName(name, for: keyID, pageID: interactionState.currentPageID)
    }

    func previewButtonVisualName(_ name: String, for keyID: Int, pageID: String) {
        if interactionState.setButtonVisualName(name, for: keyID, pageID: pageID, selectsKey: false) {
            syncButtonVisualNameDisplayIfVisible(keyID: keyID, pageID: pageID)
        }
    }

    func setButtonVisualName(_ name: String, for keyID: Int) {
        setButtonVisualName(name, for: keyID, pageID: interactionState.currentPageID)
    }

    func setButtonVisualName(_ name: String, for keyID: Int, pageID: String) {
        if interactionState.setButtonVisualName(name, for: keyID, pageID: pageID, selectsKey: false) {
            persistCurrentConfiguration()
            syncButtonVisualNameDisplayIfVisible(keyID: keyID, pageID: pageID)
        }
    }

    /// 隐藏页面上的名称变化不应触发设备局部位图更新；设备当前只显示 currentPageID。
    private func syncButtonVisualNameDisplayIfVisible(keyID: Int, pageID: String) {
        guard pageID == interactionState.currentPageID else {
            return
        }

        syncKeyDisplay(keyID: keyID)
    }

    func setButtonVisualConfiguration(_ visual: DeckKeyVisualConfiguration, for keyID: Int) {
        if interactionState.setButtonVisualConfiguration(visual, for: keyID, selectsKey: false) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
        }
    }

    func setButtonVisualBlurEnabled(_ enabled: Bool, for keyID: Int) {
        if interactionState.setButtonVisualBlurEnabled(enabled, for: keyID, selectsKey: false) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
        }
    }

    func setButtonVisualDimmingEnabled(_ enabled: Bool, for keyID: Int) {
        if interactionState.setButtonVisualDimmingEnabled(enabled, for: keyID, selectsKey: false) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
        }
    }

    func previewFolderName(_ name: String, for keyID: Int) {
        previewButtonVisualName(name, for: keyID)
    }

    func setFolderName(_ name: String, for keyID: Int) {
        setButtonVisualName(name, for: keyID)
    }

    func setFolderBackgroundPNGData(_ backgroundPNGData: Data?, for keyID: Int) {
        guard var visual = interactionState.buttonVisualConfiguration(for: keyID) else {
            return
        }

        visual.backgroundPNGData = backgroundPNGData
        if backgroundPNGData == nil {
            visual.blurredBackgroundPNGData = nil
            visual.usesBlurredBackground = false
        }
        setButtonVisualConfiguration(visual, for: keyID)
    }

    func setSelectedFileConfiguration(_ configuration: DeckKeyOpenFileConfiguration) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.setFileConfiguration(configuration, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedCodexUsageConfiguration(_ configuration: DeckKeyCodexUsageConfiguration) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        var updatedConfiguration = configuration
        updatedConfiguration.visual = interactionState
            .codexUsageConfiguration(for: selectedKeyID)
            .visual
        guard interactionState.setCodexUsageConfiguration(
            updatedConfiguration,
            for: selectedKeyID
        )
        else {
            return
        }

        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
        if let instanceID = ensureRuntimeInstance(for: selectedKeyID) {
            stopCodexUsageTimer(for: instanceID, preservesNextFire: false)
            codexUsageFetchTasks[instanceID]?.cancel()
            codexUsageFetchTasks[instanceID] = nil
            codexUsageRequestIDs[instanceID] = nil
        }
        fetchCodexUsage(for: selectedKeyID)
    }

    func setSelectedCodexUsageRefreshIntervalMinutes(_ minutes: Int) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let normalizedMinutes = DeckKeyCodexUsageConfiguration.normalizedRefreshIntervalMinutes(minutes)
        guard interactionState.codexUsageConfiguration(for: selectedKeyID).refreshIntervalMinutes != normalizedMinutes,
              interactionState.setCodexUsageRefreshIntervalMinutes(normalizedMinutes, for: selectedKeyID)
        else {
            return
        }

        persistCurrentConfiguration()
        guard let instanceID = ensureRuntimeInstance(for: selectedKeyID) else {
            return
        }
        stopCodexUsageTimer(for: instanceID, preservesNextFire: false)
        scheduleNextCodexUsageRefresh(for: instanceID)
    }

    func setSelectedCodexUsageColorMode(_ colorMode: CodexUsageColorMode) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.codexUsageConfiguration(for: selectedKeyID).colorMode != colorMode,
              interactionState.setCodexUsageColorMode(colorMode, for: selectedKeyID)
        else {
            return
        }

        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedCodexUsageAccountNickname(_ accountNickname: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.codexUsageConfiguration(for: selectedKeyID).accountNickname
                != accountNickname,
              interactionState.setCodexUsageAccountNickname(accountNickname, for: selectedKeyID)
        else {
            return
        }

        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedCodexUsageAuthSource(_ authSource: CodexAuthSource) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.codexUsageConfiguration(for: selectedKeyID).authSource
                != authSource,
              interactionState.setCodexUsageAuthSource(authSource, for: selectedKeyID)
        else {
            return
        }

        persistCurrentConfiguration()
        fetchCodexUsage(for: selectedKeyID)
    }

    func setSelectedCodexUsageAntigravityModelFamily(_ family: AntigravityModelFamily) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.codexUsageConfiguration(for: selectedKeyID).antigravityModelFamily
                != family,
              interactionState.setCodexUsageAntigravityModelFamily(family, for: selectedKeyID)
        else {
            return
        }

        persistCurrentConfiguration()
        fetchCodexUsage(for: selectedKeyID)
    }

    func setSelectedCodexUsageManualAuthData(_ manualAuthData: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.codexUsageConfiguration(for: selectedKeyID).manualAuthData
                != manualAuthData,
              interactionState.setCodexUsageManualAuthData(manualAuthData, for: selectedKeyID)
        else {
            return
        }

        persistCurrentConfiguration()
        fetchCodexUsage(for: selectedKeyID)
    }

    func setSelectedCodexUsageResetDisplayMode(
        _ resetDisplayMode: CodexUsageResetDisplayMode
    ) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.codexUsageConfiguration(for: selectedKeyID).resetDisplayMode
                != resetDisplayMode,
              interactionState.setCodexUsageResetDisplayMode(
                resetDisplayMode,
                for: selectedKeyID
              )
        else {
            return
        }

        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedFileName(_ name: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        setFileName(name, for: selectedKeyID)
    }

    func previewFileName(_ name: String, for keyID: Int) {
        previewButtonVisualName(name, for: keyID)
    }

    func setFileName(_ name: String, for keyID: Int) {
        setButtonVisualName(name, for: keyID)
    }

    func setFileIconBlurEnabled(_ enabled: Bool, for keyID: Int) {
        setButtonVisualBlurEnabled(enabled, for: keyID)
    }

    func setSelectedWebPageURLString(_ urlString: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let normalizedURLString = DeckKeyOpenWebPageConfiguration.normalizedURLString(urlString)
        guard interactionState.openWebPageConfiguration(for: selectedKeyID).urlString != normalizedURLString else {
            return
        }

        if interactionState.setWebPageURLString(urlString, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
            cancelWebPageMetadataTask(for: selectedKeyID)
            webPageMetadataFetchedURLStrings[selectedKeyID] = nil
        }
    }

    func submitSelectedWebPageURLString() {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let urlString = interactionState.openWebPageConfiguration(for: selectedKeyID).urlString
        fetchWebPageMetadata(for: selectedKeyID, urlString: urlString)
    }

    func previewWebPageTitle(_ title: String, for keyID: Int) {
        previewButtonVisualName(title, for: keyID)
    }

    func setWebPageTitle(_ title: String, for keyID: Int) {
        setButtonVisualName(title, for: keyID)
    }

    func setSelectedSMBServerAddress(_ address: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.setSMBServerAddress(address, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedShellConfiguration(shell: String?, command: String?) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              var configuration = interactionState.configuration(for: selectedKeyID)?.shellCommand else { return }
        if let shell { configuration.shell = shell }
        if let command { configuration.command = command }
        if interactionState.setShellCommandConfiguration(configuration, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedSMBServerName(_ name: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        setSMBServerName(name, for: selectedKeyID)
    }

    func previewSMBServerName(_ name: String, for keyID: Int) {
        previewButtonVisualName(name, for: keyID)
    }

    func setSMBServerName(_ name: String, for keyID: Int) {
        setButtonVisualName(name, for: keyID)
    }

    func setSelectedSub2APIBaseURL(_ baseURL: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let normalizedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard interactionState.configuration(for: selectedKeyID)?
            .sub2APIDataSourceConfiguration.baseURL != normalizedBaseURL else {
            return
        }
        let previousDataSourceSignatures = currentSub2APIDataSourceSignaturesByKeyID()

        if interactionState.setSub2APIBaseURL(baseURL, for: selectedKeyID) {
            persistCurrentConfiguration()
            restartSub2APIRuntimesAfterDataSourceResolutionChange(
                previousSignatures: previousDataSourceSignatures,
                forcedKeyIDs: [selectedKeyID]
            )
        }
    }

    func setSelectedSub2APITargetGroupID(_ groupID: Int) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        guard interactionState.sub2APIConfiguration(for: selectedKeyID).targetGroupID != groupID else {
            return
        }

        if interactionState.setSub2APITargetGroupID(groupID, for: selectedKeyID) {
            let instanceID = ensureRuntimeInstance(for: selectedKeyID)
            persistCurrentConfiguration()
            if let instanceID {
                stopSub2APITimer(for: instanceID, preservesNextFire: false)
                sub2APIFetchTasks[instanceID]?.cancel()
                sub2APIFetchTasks[instanceID] = nil
            }
            if groupID > 0,
               case let .success(items) = interactionState
                .sub2APIConfiguration(for: selectedKeyID)
                .groupListState,
               sharedSub2APILeaderInstanceID(
                for: interactionState.resolvedSub2APIDataSourceInstanceID(for: selectedKeyID)
               ) != nil {
                applySub2APIGroupListResult(.success(items: items), to: selectedKeyID)
                syncKeyDisplay(keyID: selectedKeyID)
            } else if groupID > 0 {
                fetchSub2API(for: selectedKeyID)
            } else {
                syncKeyDisplay(keyID: selectedKeyID)
            }
        }
    }

    func setSelectedSub2APIPoolSelectionMode(_ mode: DeckKeySub2APIConfiguration.PoolSelectionMode) {
        guard let keyID = interactionState.selectedKeyID else { return }
        if interactionState.setSub2APIPoolSelectionMode(mode, for: keyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
            fetchSub2API(for: keyID)
        }
    }

    func setSelectedSub2APIPoolRank(_ rank: Int) {
        guard let keyID = interactionState.selectedKeyID else { return }
        if interactionState.setSub2APIPoolRank(rank, for: keyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
            fetchSub2API(for: keyID)
        }
    }

    func setSelectedSub2APIRefreshInterval(_ interval: Int) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let clampedInterval = max(5, interval)
        guard interactionState.configuration(for: selectedKeyID)?
            .sub2APIDataSourceConfiguration.refreshInterval != clampedInterval else {
            return
        }

        if interactionState.setSub2APIRefreshInterval(interval, for: selectedKeyID) {
            persistCurrentConfiguration()
            if interactionState.configuration(for: selectedKeyID)?.function == .sub2API {
                restartSub2APITimerForDataSource(containing: selectedKeyID)
            } else if interactionState.configuration(for: selectedKeyID)?.function == .sub2APIBalance {
                restartSub2APIBalanceTimerForDataSource(containing: selectedKeyID)
            } else {
                restartSub2APIDailyCostTimerForDataSource(containing: selectedKeyID)
            }
        }
    }

    func setSelectedSub2APIBearerKey(_ bearerKey: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        guard let previousCredential = interactionState.configuration(for: selectedKeyID)?
            .sub2APIDataSourceConfiguration,
              previousCredential.bearerKey != bearerKey else {
            return
        }
        let previousDataSourceSignatures = currentSub2APIDataSourceSignaturesByKeyID()

        if interactionState.setSub2APIBearerKey(bearerKey, for: selectedKeyID) {
            let saveResult = persistCurrentConfiguration()
            if case let .credentialFailure(message) = saveResult {
                _ = interactionState.restoreSub2APICredential(
                    bearerKey: previousCredential.bearerKey,
                    credentialID: previousCredential.credentialID,
                    for: selectedKeyID
                )
                _ = persistCurrentConfiguration()
                if interactionState.configuration(for: selectedKeyID)?.function == .sub2API {
                    interactionState.setSub2APIGroupListState(.networkError(message), for: selectedKeyID)
                } else if interactionState.configuration(for: selectedKeyID)?.function == .sub2APIBalance {
                    interactionState.setSub2APIBalanceLastResult(.networkError(message), for: selectedKeyID)
                } else {
                    interactionState.setSub2APIDailyCostLastResult(.networkError(message), for: selectedKeyID)
                }
                return
            }
            restartSub2APIRuntimesAfterDataSourceResolutionChange(
                previousSignatures: previousDataSourceSignatures
            )
        }
    }

    func setSelectedSub2APIDataSourceInstanceID(_ sourceInstanceID: String?) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let previousSourceInstanceID = interactionState.configuration(for: selectedKeyID)?
            .sub2APIDataSourceConfiguration.dataSourceInstanceID
        guard previousSourceInstanceID != sourceInstanceID else {
            return
        }
        let previousDataSourceSignatures = currentSub2APIDataSourceSignaturesByKeyID()

        if interactionState.setSub2APIDataSourceInstanceID(sourceInstanceID, for: selectedKeyID) {
            persistCurrentConfiguration()
            restartSub2APIRuntimesAfterDataSourceResolutionChange(
                previousSignatures: previousDataSourceSignatures,
                forcedKeyIDs: [selectedKeyID]
            )
        }
    }

    func setSelectedSub2APIServiceName(_ serviceName: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.setSub2APIServiceName(serviceName, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedSub2APIGroupName(_ groupName: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        if interactionState.setSub2APIGroupName(groupName, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedSub2APIBalanceUnit(_ unit: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else { return }
        if interactionState.setSub2APIBalanceUnit(unit, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedSub2APIDailyCostUnit(_ unit: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else { return }
        if interactionState.setSub2APIDailyCostUnit(unit, for: selectedKeyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: selectedKeyID)
        }
    }

    func setSelectedSub2APIDailyCostTimezone(_ timezone: Sub2APIDailyCostTimezone) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              let instanceID = ensureRuntimeInstance(for: selectedKeyID),
              let previous = resolveCurrentSub2APIDailyCostSlot(for: instanceID)
        else { return }
        let previousLeader = sharedSub2APIDailyCostLeaderInstanceID(
            for: previous.dataSourceInstanceID,
            timezoneID: previous.timezoneID
        ) ?? instanceID
        guard interactionState.setSub2APIDailyCostTimezone(timezone, for: selectedKeyID) else {
            return
        }
        persistCurrentConfiguration()
        stopSub2APIDailyCostTimer(for: instanceID, preservesNextFire: false)
        if previousLeader == instanceID {
            cancelSub2APIDailyCostFetch(for: previousLeader)
            if let remaining = sub2APIDailyCostConsumerInstanceIDs(
                for: previous.dataSourceInstanceID,
                timezoneID: previous.timezoneID
            ).first {
                fetchSub2APIDailyCost(for: remaining)
            }
        }
        syncKeyDisplay(keyID: selectedKeyID)
        fetchSub2APIDailyCost(for: instanceID)
    }

    func setSelectedNewAPIBaseURL(_ baseURL: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIBaseURL(baseURL, for: selectedKeyID)
        else { return }
        cancelNewAPIGroupListTask(for: selectedKeyID)
        persistCurrentConfiguration()
        restartNewAPIRuntime(for: selectedKeyID)
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedNewAPIAggregationBin(_ aggregationBin: NewAPIAggregationBin) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIAggregationBin(aggregationBin, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
        restartNewAPIRuntime(for: selectedKeyID)
    }

    func setSelectedNewAPIModelName(_ modelName: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIModelName(modelName, for: selectedKeyID)
        else { return }
        cancelNewAPIGroupListTask(for: selectedKeyID)
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
        restartNewAPIRuntime(for: selectedKeyID)
    }

    func setSelectedNewAPISelectedGroup(_ group: String?) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPISelectedGroup(group, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
        restartNewAPIRuntime(for: selectedKeyID)
    }

    func setSelectedNewAPIServiceName(_ serviceName: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIServiceName(serviceName, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedNewAPIGroupName(_ groupName: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIGroupName(groupName, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedNewAPIBalanceBaseURL(_ baseURL: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIBalanceBaseURL(baseURL, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        restartNewAPIBalanceRuntime(for: selectedKeyID)
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedNewAPIBalanceAPIKey(_ apiKey: String) {
        guard let selectedKeyID = interactionState.selectedKeyID else { return }
        let previousCredential = interactionState.newAPIBalanceConfiguration(for: selectedKeyID)
        guard previousCredential.apiKey != apiKey,
              interactionState.setNewAPIBalanceAPIKey(apiKey, for: selectedKeyID)
        else { return }

        let saveResult = persistCurrentConfiguration()
        if case let .credentialFailure(message) = saveResult {
            _ = interactionState.restoreNewAPIBalanceCredential(
                apiKey: previousCredential.apiKey,
                credentialID: previousCredential.credentialID,
                for: selectedKeyID
            )
            _ = persistCurrentConfiguration()
            _ = interactionState.setNewAPIBalanceLastResult(.networkError(message), for: selectedKeyID)
            syncKeyDisplay(keyID: selectedKeyID)
            return
        }
        restartNewAPIBalanceRuntime(for: selectedKeyID)
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedNewAPIBalanceRefreshInterval(_ interval: Int) {
        guard let selectedKeyID = interactionState.selectedKeyID else { return }
        let clampedInterval = max(5, interval)
        guard interactionState.newAPIBalanceConfiguration(for: selectedKeyID).refreshInterval != clampedInterval,
              interactionState.setNewAPIBalanceRefreshInterval(clampedInterval, for: selectedKeyID)
        else { return }

        persistCurrentConfiguration()
        guard let instanceID = ensureRuntimeInstance(for: selectedKeyID) else { return }
        stopNewAPIBalanceTimer(for: instanceID, preservesNextFire: false)
        scheduleNextNewAPIBalanceRefresh(for: instanceID)
    }

    func setSelectedNewAPIBalanceServiceName(_ serviceName: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIBalanceServiceName(serviceName, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func setSelectedNewAPIBalanceUnit(_ unit: String) {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.setNewAPIBalanceUnit(unit, for: selectedKeyID)
        else { return }
        persistCurrentConfiguration()
        syncKeyDisplay(keyID: selectedKeyID)
    }

    func refreshSelectedNewAPIGroupList() {
        guard let selectedKeyID = interactionState.selectedKeyID,
              interactionState.configuration(for: selectedKeyID)?.function == .newAPIModelAvailability
        else { return }
        let configuration = interactionState.newAPIModelAvailabilityConfiguration(for: selectedKeyID)
        guard !configuration.baseURL.isEmpty, !configuration.normalizedModelName.isEmpty else { return }
        _ = interactionState.setNewAPIGroupListState(.loading, for: selectedKeyID)
        let configurationInstanceID = configuration.instanceID
        let requestID = UUID()
        newAPIGroupListTasks[configurationInstanceID]?.cancel()
        newAPIGroupListRequestIDs[configurationInstanceID] = requestID
        newAPIGroupListTasks[configurationInstanceID] = Task { [weak self] in
            guard let self else { return }
            let result = await self.newAPIFetcher.fetchModelAvailability(
                baseURL: configuration.baseURL,
                modelName: configuration.normalizedModelName
            )
            guard !Task.isCancelled,
                  self.newAPIGroupListRequestIDs[configurationInstanceID] == requestID
            else { return }
            self.newAPIGroupListTasks[configurationInstanceID] = nil
            self.newAPIGroupListRequestIDs[configurationInstanceID] = nil
            guard
                  self.interactionState.newAPIModelAvailabilityConfiguration(for: selectedKeyID).instanceID == configurationInstanceID,
                  self.interactionState.newAPIModelAvailabilityConfiguration(for: selectedKeyID).baseURL == configuration.baseURL,
                  self.interactionState.newAPIModelAvailabilityConfiguration(for: selectedKeyID).normalizedModelName == configuration.normalizedModelName
            else { return }
            switch result {
            case let .success(data):
                _ = self.interactionState.setNewAPIGroupListState(
                    .success(items: data.groups.map(\.group)),
                    for: selectedKeyID
                )
            case let .networkError(message):
                _ = self.interactionState.setNewAPIGroupListState(.networkError(message), for: selectedKeyID)
            }
        }
    }

    private func cancelNewAPIGroupListTask(for keyID: Int) {
        let instanceID = interactionState.newAPIModelAvailabilityConfiguration(for: keyID).instanceID
        newAPIGroupListTasks[instanceID]?.cancel()
        newAPIGroupListTasks[instanceID] = nil
        newAPIGroupListRequestIDs[instanceID] = nil
    }

    private func restartNewAPIRuntime(for keyID: Int) {
        guard interactionState.configuration(for: keyID)?.function == .newAPIModelAvailability else { return }
        guard let instanceID = ensureRuntimeInstance(for: keyID) else { return }
        stopNewAPITimer(for: instanceID, preservesNextFire: false)
        newAPIFetchTasks[instanceID]?.cancel()
        newAPIFetchTasks[instanceID] = nil
        newAPIRequestIDs[instanceID] = nil
        fetchNewAPIModelAvailability(for: keyID)
    }

    /// 用户点击“从服务器获取号池”。只有这个入口在成功时解锁号池选择按钮。
    func refreshSelectedSub2APIGroupList() {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        fetchSub2APIGroupList(for: selectedKeyID, manualUnlock: true)
    }

    /// 提交号池选择弹窗的“确定”结果：至少选一个，提交后立即按新集合重查。
    func setSelectedSub2APIPoolSelection(_ poolIDs: Set<Int>) {
        guard let keyID = interactionState.selectedKeyID else {
            return
        }

        guard interactionState.sub2APIConfiguration(for: keyID).selectedPoolIDs != poolIDs else {
            return
        }

        if interactionState.setSub2APISelectedPoolIDs(poolIDs, for: keyID) {
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
            fetchSub2API(for: keyID)
        }
    }

    func setSelectedMihoyoGameRefreshIntervalMinutes(_ minutes: Int) {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        let clampedMinutes = DeckKeyMihoyoGameRefreshConfiguration.clamped(minutes)
        guard interactionState.mihoyoGameConfiguration(for: selectedKeyID).refreshIntervalMinutes != clampedMinutes else {
            return
        }

        if interactionState.setMihoyoGameRefreshIntervalMinutes(minutes, for: selectedKeyID) {
            persistCurrentConfiguration()
            restartMihoyoGameTimer(for: selectedKeyID)
        }
    }

    func beginMihoyoQRCodeLogin() {
        mihoyoLoginTask?.cancel()
        mihoyoSession = nil
        mihoyoSessionStore.clearSession()
        mihoyoLoginState = .creatingQRCode
        cancelAllMihoyoGameTimers(preservesNextFire: false)
        cancelAllMihoyoGameFetchTasks()
        markAllMihoyoKeys(result: .loginRequired)

        let service = mihoyoGameService
        let pollNanoseconds = mihoyoLoginPollNanoseconds
        mihoyoLoginTask = Task { @MainActor [weak self] in
            do {
                let qrSession = try await service.createQRCodeLogin()
                guard !Task.isCancelled else { return }

                self?.mihoyoLoginState = .waitingForScan(qrSession)
                let deadline = Date().addingTimeInterval(120)
                while Date() < deadline {
                    try await Task.sleep(nanoseconds: pollNanoseconds)
                    guard !Task.isCancelled else { return }

                    let result = try await service.queryQRCodeLogin(qrSession)
                    guard !Task.isCancelled else { return }

                    switch result {
                    case .waitingForScan:
                        self?.mihoyoLoginState = .waitingForScan(qrSession)
                    case .scanned:
                        self?.mihoyoLoginState = .scanned(qrSession)
                    case let .confirmed(session):
                        self?.finishMihoyoLogin(session)
                        return
                    case let .expired(message):
                        self?.expireMihoyoLogin(message)
                        return
                    case let .failed(message):
                        self?.failMihoyoLogin(message)
                        return
                    }
                }

                self?.expireMihoyoLogin("二维码已超时")
            } catch is CancellationError {
                return
            } catch {
                self?.failMihoyoLogin(error.localizedDescription)
            }
        }
    }

    func refreshSelectedMihoyoGameStatus() {
        guard let selectedKeyID = interactionState.selectedKeyID else {
            return
        }

        fetchMihoyoGameStatus(for: selectedKeyID)
    }

    func previewBrightnessPercent(_ percent: Int) {
        updateBrightnessPercent(percent, persist: false)
    }

    func commitBrightnessPercent(_ percent: Int) {
        updateBrightnessPercent(percent, persist: true, forceSend: true)
    }

    func setFollowsBuiltInDisplayBrightness(_ follows: Bool) {
        guard followsBuiltInDisplayBrightness != follows else {
            return
        }

        followsBuiltInDisplayBrightness = follows
        configurationStore.saveFollowsBuiltInDisplayBrightness(follows)
        if follows {
            builtInDisplayBrightnessMonitor.start()
            if let state = nightShiftMonitor.lastState {
                updateColorTemperature(kelvin: NightShiftColorTemperatureMapping.kelvin(for: state))
            }
        } else {
            builtInDisplayBrightnessMonitor.stop()
            updateColorTemperature(kelvin: nil)
        }
        updateNightShiftMonitoring()
    }

    func setBrightnessPercent(_ percent: Int, forceSend: Bool = false) {
        updateBrightnessPercent(percent, persist: true, forceSend: forceSend)
    }

    private func updateBrightnessPercent(
        _ percent: Int,
        persist: Bool,
        forceSend: Bool = false,
        sendToDevice: Bool = true
    ) {
        let clampedPercent = DeckBrightnessConfiguration.clamped(percent)
        let wasInternalRefreshPaused = isInternalRefreshPaused
        let didChange = brightnessPercent != clampedPercent

        brightnessPercent = clampedPercent
        if persist {
            hasPersistedBrightnessPercent = true
            configurationStore.saveBrightnessPercent(clampedPercent)
        }
        handleInternalRefreshPauseChange(wasPaused: wasInternalRefreshPaused)
        guard sendToDevice, didChange || forceSend else {
            return
        }

        requestBrightnessUpdate(percent: clampedPercent)
    }

    private func builtInDisplayBrightnessChanged(to normalizedBrightness: Double) {
        guard followsBuiltInDisplayBrightness else {
            return
        }

        updateBrightnessPercent(
            BuiltInDisplayBrightnessMapping.deckPercent(for: normalizedBrightness),
            persist: true,
            sendToDevice: canAdjustBrightness
        )
    }

    private func updateNightShiftMonitoring() {
        let shouldMonitor = followsBuiltInDisplayBrightness || interactionState.hasNightShiftButton
        guard shouldMonitor != nightShiftMonitor.isMonitoring else { return }

        if shouldMonitor {
            nightShiftMonitor.start()
        } else {
            nightShiftMonitor.stop()
            interactionState.isNightShiftEnabled = nil
        }
    }

    private func nightShiftStateChanged(to state: NightShiftState) {
        let didChange = interactionState.isNightShiftEnabled != state.isEnabled
        if didChange {
            interactionState.isNightShiftEnabled = state.isEnabled
        }

        let kelvin = followsBuiltInDisplayBrightness ? NightShiftColorTemperatureMapping.kelvin(for: state) : nil
        if kelvin != colorTemperatureKelvin {
            updateColorTemperature(kelvin: kelvin)
        } else if didChange {
            let keyIDs = interactionState.configurations.compactMap { keyID, configuration in
                configuration.function == .nightShift && configuration.displayMode == .function ? keyID : nil
            }
            if !keyIDs.isEmpty {
                syncKeyDisplays(keyIDs: Set(keyIDs))
            }
        }
    }

    private func toggleNightShift() {
        guard !isTogglingNightShift else { return }
        guard let executable = NightlightCommand.executableURL() else {
            alert = H200ConnectionAlert(title: "无法切换夜览", message: "找不到可执行的 nightlight 命令。请安装 nightlight 后重试。")
            return
        }

        isTogglingNightShift = true
        do {
            try NightlightCommand.toggle(at: executable) { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isTogglingNightShift = false
                    self.nightShiftMonitor.refresh()
                    if status != 0 {
                        self.alert = H200ConnectionAlert(title: "无法切换夜览", message: "nightlight toggle 执行失败（退出码：\(status)）。")
                    }
                }
            }
        } catch {
            isTogglingNightShift = false
            alert = H200ConnectionAlert(title: "无法切换夜览", message: "无法启动 nightlight：\(error.localizedDescription)")
        }
    }

    private func updateColorTemperature(kelvin: Double?) {
        guard colorTemperatureKelvin != kelvin else {
            return
        }

        colorTemperatureKelvin = kelvin
        displayRevision += 1
        if syncSummary == nil {
            needsFullDisplaySyncAfterStartup = true
        }
        syncer.setColorTemperature(kelvin: kelvin)
        syncCurrentDisplays()
    }

    private var isInternalRefreshPaused: Bool {
        brightnessPercent == 0
    }

    private var canRunInternalRefresh: Bool {
        !isInternalRefreshPaused && hasCompletedStartupSync
    }

    private func handleInternalRefreshPauseChange(wasPaused: Bool) {
        let isPaused = isInternalRefreshPaused
        guard wasPaused != isPaused else {
            return
        }

        if isPaused {
            pauseInternalRefresh()
        } else {
            resumeInternalRefresh()
        }
    }

    private func pauseInternalRefresh() {
        pauseAllRuntimeInstances()
        syncer.setInternalRefreshPaused(true)
    }

    private func resumeInternalRefresh() {
        syncer.setInternalRefreshPaused(false)
        startCurrentPageRuntime()
    }

    private func refresh() {
        pauseAllRuntimeInstances()
        reconcileRuntimeInstancesWithInteractionState()
        deviceCommandGeneration += 1
        let generation = deviceCommandGeneration
        status = .checking
        syncSummary = nil
        alert = nil
        needsFullDisplaySyncAfterStartup = false
        if canRunInternalRefresh, mihoyoSession != nil {
            startAssignedMihoyoGameTimers()
        }

        let discovery = discovery
        let syncer = syncer
        let initialDisplays = interactionState.displays(for: layout)
        let startupDisplayRevision = displayRevision
        deviceCommandQueue.async { [weak self] in
            syncer.close()

            let discoveryResult = discovery.discoverH200()
            DispatchQueue.main.async { [weak self] in
                self?.finishDiscovery(discoveryResult, generation: generation)
            }

            guard case .connected = discoveryResult else {
                return
            }

            let syncResult = syncer.sendStartupPackage(displays: initialDisplays)
            DispatchQueue.main.async { [weak self] in
                self?.finishStartupSync(
                    syncResult,
                    generation: generation,
                    startupDisplayRevision: startupDisplayRevision
                )
            }
        }
    }

    private func finishDiscovery(_ result: H200DiscoveryResult, generation: Int) {
        guard generation == deviceCommandGeneration else {
            return
        }

        status = H200ConnectionStatus(result: result)
        alert = H200ConnectionAlert(result: result)

        if case .connected = result {
            pendingDeviceMatched = false
        } else {
            if hasCompletedStartupSync {
                resumeCurrentPageRuntime()
            }
            if pendingDeviceMatched {
                pendingDeviceMatched = false
                refresh()
            }
        }
    }

    private func handleDeviceMatched() {
        switch status {
        case .notConnected, .occupied, .communicationPortOccupied, .permissionDenied, .openFailed, .managerOpenFailed:
            pendingDeviceMatched = false
            refresh()
        case .checking:
            pendingDeviceMatched = true
        case .connected:
            break
        }
    }

    private func handleDeviceRemoved() {
        switch status {
        case .checking, .connected, .occupied, .communicationPortOccupied, .permissionDenied, .openFailed:
            deviceCommandGeneration += 1
            brightnessUpdateRevision += 1
            latestBrightnessUpdate = nil
            brightnessUpdateInProgress = false
            pendingDeviceMatched = false

            let syncer = syncer
            deviceCommandQueue.async {
                syncer.close()
            }

            status = .notConnected
            syncSummary = nil
            alert = .disconnected
            if hasCompletedStartupSync {
                resumeCurrentPageRuntime()
            }
        case .notConnected, .managerOpenFailed:
            break
        }
    }

    /// 网络从不可用恢复为可用：复用当前页 runtime 恢复入口，让因断网
    /// 错过刷新周期的联网按键立即补抓；仍在周期内的按键按原节奏继续。
    /// 设备离线期间同样生效（离线网络刷新不受影响）。
    private func handleNetworkPathSatisfied() {
        resumeCurrentPageRuntime()
    }

    private func finishStartupSync(
        _ result: H200DeckSyncResult,
        generation: Int,
        startupDisplayRevision: Int
    ) {
        guard generation == deviceCommandGeneration else {
            return
        }

        switch result {
        case let .success(summary):
            syncSummary = summary
            hasCompletedStartupSync = true
            if hasPersistedBrightnessPercent {
                requestBrightnessUpdate(percent: brightnessPercent)
            }
            if needsFullDisplaySyncAfterStartup || displayRevision != startupDisplayRevision {
                needsFullDisplaySyncAfterStartup = false
                syncCurrentDisplays()
            }
            if canRunInternalRefresh {
                // 所有 runtime 统一经 freshness gate 恢复，包含 New API。
                resumeCurrentPageRuntime()
            }
        case let .failure(error, _):
            alert = H200ConnectionAlert(syncFailure: error)
            if hasCompletedStartupSync {
                resumeCurrentPageRuntime()
            }
        }
    }

    private func handleInputEvent(_ event: H200InputEvent) {
        guard let keyID = H200DeckInputMapper.keyID(for: event, layout: layout) else {
            return
        }

        switch event.action {
        case .press:
            if !interactionState.isOnRootPage {
                pageFolderAutoReturnTimer.restart()
            }
            beginKeyPress(keyID: keyID)
        case .release:
            endKeyPress(keyID: keyID)
        }
    }

    private func updatePageFolderAutoReturnTimer() {
        if interactionState.isOnRootPage {
            pageFolderAutoReturnTimer.cancel()
        } else {
            pageFolderAutoReturnTimer.restart()
        }
    }

    private func completeLongPress(keyID: Int) {
        guard interactionState.isPressed(keyID: keyID) else {
            return
        }

        if interactionState.resetTally(keyID: keyID) || interactionState.resetDailyReminder(keyID: keyID) {
            longPressResetKeyIDs.insert(keyID)
            persistCurrentConfiguration()
            syncKeyDisplay(keyID: keyID)
        }
    }

    private func openFolder(for keyID: Int) {
        let configuration = interactionState.openFolderConfiguration(for: keyID)
        guard configuration.canOpen else {
            return
        }

        let result = folderOpener.openFolder(configuration)
        guard case let .opened(refreshedConfiguration) = result,
              var refreshedConfiguration
        else {
            return
        }

        refreshedConfiguration.visual = configuration.visual
        if interactionState.setFolderConfiguration(refreshedConfiguration, for: keyID, selectsKey: false) {
            persistCurrentConfiguration()
        }
    }

    private func openFile(for keyID: Int) {
        let configuration = interactionState.openFileConfiguration(for: keyID)
        guard configuration.canOpen else {
            return
        }

        let result = fileOpener.openFile(configuration)
        guard case let .opened(refreshedConfiguration) = result,
              var refreshedConfiguration
        else {
            return
        }

        refreshedConfiguration.visual = configuration.visual
        if interactionState.setFileConfiguration(refreshedConfiguration, for: keyID, selectsKey: false) {
            persistCurrentConfiguration()
        }
    }

    private func openWebPage(for keyID: Int) {
        let configuration = interactionState.openWebPageConfiguration(for: keyID)
        guard configuration.canOpen else {
            return
        }

        _ = webPageOpener.openWebPage(configuration)
    }

    private func connectSMBServer(for keyID: Int) {
        let address = interactionState.smbServerAddress(for: keyID)
        guard !address.isEmpty else {
            return
        }

        _ = smbServerConnector.connect(to: address)
    }

    private func fetchWebPageMetadata(for keyID: Int, urlString: String) {
        cancelWebPageMetadataTask(for: keyID)
        guard !urlString.isEmpty,
              (try? WebPageURL(urlString)) != nil,
              webPageMetadataFetchedURLStrings[keyID] != urlString,
              interactionState.configuration(for: keyID)?.function == .openWebPage
        else {
            return
        }

        let fetcher = webPageMetadataFetcher
        webPageMetadataTasks[keyID] = Task { @MainActor [weak self] in
            let metadata = await fetcher.fetchMetadata(for: urlString)
            guard !Task.isCancelled,
                  let self
            else {
                return
            }

            self.webPageMetadataTasks[keyID] = nil
            guard let metadata,
                  self.interactionState.setWebPageMetadata(metadata, for: keyID, matchingURLString: urlString)
            else {
                return
            }

            self.persistCurrentConfiguration()
            self.syncKeyDisplay(keyID: keyID)
            self.webPageMetadataFetchedURLStrings[keyID] = urlString
        }
    }

    private func cancelWebPageMetadataTask(for keyID: Int) {
        webPageMetadataTasks[keyID]?.cancel()
        webPageMetadataTasks[keyID] = nil
    }

    private func cancelAllWebPageMetadataTasks() {
        for task in webPageMetadataTasks.values {
            task.cancel()
        }
        webPageMetadataTasks.removeAll()
    }

    private var nowNanoseconds: UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    private func runtimeSlotID(for keyID: Int, pageID: String? = nil) -> RuntimeSlotID {
        RuntimeSlotID(pageID: pageID ?? interactionState.currentPageID, keyID: keyID)
    }

    private func runtimeConfiguration(for slot: RuntimeSlotID) -> DeckKeyConfiguration? {
        if slot.pageID == interactionState.currentPageID {
            return interactionState.configuration(for: slot.keyID)
        }

        return interactionState.persistedPages
            .first { $0.id == slot.pageID }?
            .configurations[slot.keyID]
    }

    private func runtimeInstanceID(for keyID: Int, pageID: String? = nil) -> RuntimeInstanceID? {
        runtimeInstancesBySlot[runtimeSlotID(for: keyID, pageID: pageID)]
    }

    private func ensureRuntimeInstance(for keyID: Int) -> RuntimeInstanceID? {
        guard let kind = interactionState.configuration(for: keyID)?.function.scheduledRuntime else {
            return nil
        }

        let slot = runtimeSlotID(for: keyID)
        if let existingInstanceID = runtimeInstancesBySlot[slot] {
            if runtimeKindsByInstance[existingInstanceID] == kind {
                return existingInstanceID
            }
            destroyRuntimeInstance(existingInstanceID, clearsConfigurationRuntimeState: true)
        }

        nextRuntimeInstanceRawValue += 1
        let instanceID = RuntimeInstanceID(rawValue: nextRuntimeInstanceRawValue)
        runtimeInstancesBySlot[slot] = instanceID
        runtimeSlotsByInstance[instanceID] = slot
        runtimeKindsByInstance[instanceID] = kind
        return instanceID
    }

    private func ensureCurrentPageRuntimeInstances() {
        for key in layout.keys where interactionState.configuration(for: key.id)?.function.scheduledRuntime != nil {
            _ = ensureRuntimeInstance(for: key.id)
        }
    }

    private func reconcileRuntimeInstancesWithInteractionState() {
        let pageIDs = Set(interactionState.persistedPages.map(\.id))
        for (slot, instanceID) in Array(runtimeInstancesBySlot) {
            let expectedKind = pageIDs.contains(slot.pageID)
                ? runtimeConfiguration(for: slot)?.function.scheduledRuntime
                : nil
            guard expectedKind == runtimeKindsByInstance[instanceID] else {
                destroyRuntimeInstance(
                    instanceID,
                    clearsConfigurationRuntimeState: slot.pageID == interactionState.currentPageID
                )
                continue
            }
        }
    }

    private func clearConfigurationRuntimeState(for slot: RuntimeSlotID, kind: DeckKeyScheduledRuntime?) {
        guard slot.pageID == interactionState.currentPageID else {
            return
        }

        switch kind {
        case .sub2API:
            _ = interactionState.clearSub2APIRuntimeState(for: slot.keyID)
        case .sub2APIBalance:
            _ = interactionState.clearSub2APIBalanceRuntimeState(for: slot.keyID)
        case .sub2APIDailyCost:
            _ = interactionState.clearSub2APIDailyCostRuntimeState(for: slot.keyID)
        case .newAPIModelAvailability:
            _ = interactionState.clearNewAPIRuntimeState(for: slot.keyID)
        case .newAPIBalance:
            _ = interactionState.clearNewAPIBalanceRuntimeState(for: slot.keyID)
        case .codexUsage:
            _ = interactionState.clearCodexUsageRuntimeState(for: slot.keyID)
        case .mihoyoGame:
            _ = interactionState.clearMihoyoGameRuntimeState(for: slot.keyID)
        case nil:
            return
        }
    }

    private func destroyRuntimeInstance(
        _ instanceID: RuntimeInstanceID,
        clearsConfigurationRuntimeState: Bool
    ) {
        let slot = runtimeSlotsByInstance[instanceID]
        let kind = runtimeKindsByInstance[instanceID]
        if kind == .newAPIModelAvailability, let slot {
            cancelNewAPIGroupListTask(for: slot.keyID)
        }

        sub2APITimers[instanceID]?.invalidate()
        sub2APITimers[instanceID] = nil
        sub2APINextFireNanoseconds[instanceID] = nil
        sub2APIFetchTasks[instanceID]?.cancel()
        sub2APIFetchTasks[instanceID] = nil
        sub2APIGroupListTasks[instanceID]?.cancel()
        sub2APIGroupListTasks[instanceID] = nil
        sub2APIGroupListRefreshTasks[instanceID]?.cancel()
        sub2APIGroupListRefreshTasks[instanceID] = nil
        sub2APIGroupListRefreshFireNanoseconds[instanceID] = nil
        sub2APIGroupListLastRequestNanoseconds[instanceID] = nil
        sub2APITokenPausedInstances.remove(instanceID)

        sub2APIBalanceTimers[instanceID]?.invalidate()
        sub2APIBalanceTimers[instanceID] = nil
        sub2APIBalanceNextFireNanoseconds[instanceID] = nil
        sub2APIBalanceFetchTasks[instanceID]?.cancel()
        sub2APIBalanceFetchTasks[instanceID] = nil
        sub2APIBalanceTokenPausedInstances.remove(instanceID)

        sub2APIDailyCostTimers[instanceID]?.invalidate()
        sub2APIDailyCostTimers[instanceID] = nil
        sub2APIDailyCostNextFireNanoseconds[instanceID] = nil
        cancelSub2APIDailyCostFetch(for: instanceID)
        sub2APIDailyCostTokenPausedInstances.remove(instanceID)

        newAPITimers[instanceID]?.invalidate()
        newAPINextFireNanoseconds[instanceID] = nil
        newAPITimers[instanceID] = nil
        newAPIFetchTasks[instanceID]?.cancel()
        newAPIFetchTasks[instanceID] = nil
        newAPIRequestIDs[instanceID] = nil

        newAPIBalanceTimers[instanceID]?.invalidate()
        newAPIBalanceTimers[instanceID] = nil
        newAPIBalanceNextFireNanoseconds[instanceID] = nil
        newAPIBalanceFetchTasks[instanceID]?.cancel()
        newAPIBalanceFetchTasks[instanceID] = nil
        newAPIBalanceRequestIDs[instanceID] = nil
        newAPIBalanceUnauthorizedPausedInstances.remove(instanceID)

        codexUsageTimers[instanceID]?.invalidate()
        codexUsageTimers[instanceID] = nil
        codexUsageNextFireNanoseconds[instanceID] = nil
        codexUsageFetchTasks[instanceID]?.cancel()
        codexUsageFetchTasks[instanceID] = nil
        codexUsageRequestIDs[instanceID] = nil

        mihoyoGameTimers[instanceID]?.invalidate()
        mihoyoGameTimers[instanceID] = nil
        mihoyoGameNextFireNanoseconds[instanceID] = nil
        mihoyoGameFetchTasks[instanceID]?.cancel()
        mihoyoGameFetchTasks[instanceID] = nil

        if let slot {
            runtimeInstancesBySlot[slot] = nil
            runtimeSlotsByInstance[instanceID] = nil
            if clearsConfigurationRuntimeState {
                clearConfigurationRuntimeState(for: slot, kind: kind)
            }
        }
        runtimeKindsByInstance[instanceID] = nil
    }

    private func destroyRuntimeInstance(for keyID: Int, clearsConfigurationRuntimeState: Bool) {
        guard let instanceID = runtimeInstanceID(for: keyID) else {
            return
        }

        destroyRuntimeInstance(
            instanceID,
            clearsConfigurationRuntimeState: clearsConfigurationRuntimeState
        )
    }

    private func swapRuntimeInstances(
        sourceKeyID: Int,
        targetKeyID: Int,
        sourcePageID: String,
        targetPageID: String,
        sourceInstanceID: RuntimeInstanceID?,
        targetInstanceID: RuntimeInstanceID?
    ) {
        let sourceSlot = RuntimeSlotID(pageID: sourcePageID, keyID: sourceKeyID)
        let targetSlot = RuntimeSlotID(pageID: targetPageID, keyID: targetKeyID)

        runtimeInstancesBySlot[sourceSlot] = targetInstanceID
        runtimeInstancesBySlot[targetSlot] = sourceInstanceID
        if let sourceInstanceID {
            runtimeSlotsByInstance[sourceInstanceID] = targetSlot
        }
        if let targetInstanceID {
            runtimeSlotsByInstance[targetInstanceID] = sourceSlot
        }
    }

    private func cancelLongPressRuntime(for keyID: Int) {
        longPressTasks[keyID]?.cancel()
        longPressTasks[keyID] = nil
        longPressResetKeyIDs.remove(keyID)
    }

    private func pauseRuntimeInstance(_ instanceID: RuntimeInstanceID) {
        if runtimeKindsByInstance[instanceID] == .newAPIModelAvailability,
           let slot = runtimeSlotsByInstance[instanceID] {
            cancelNewAPIGroupListTask(for: slot.keyID)
        }
        sub2APITimers[instanceID]?.invalidate()
        sub2APITimers[instanceID] = nil
        sub2APIFetchTasks[instanceID]?.cancel()
        sub2APIFetchTasks[instanceID] = nil
        sub2APIGroupListTasks[instanceID]?.cancel()
        sub2APIGroupListTasks[instanceID] = nil
        sub2APIGroupListRefreshTasks[instanceID]?.cancel()
        sub2APIGroupListRefreshTasks[instanceID] = nil

        sub2APIBalanceTimers[instanceID]?.invalidate()
        sub2APIBalanceTimers[instanceID] = nil
        sub2APIBalanceFetchTasks[instanceID]?.cancel()
        sub2APIBalanceFetchTasks[instanceID] = nil

        sub2APIDailyCostTimers[instanceID]?.invalidate()
        sub2APIDailyCostTimers[instanceID] = nil
        cancelSub2APIDailyCostFetch(for: instanceID)

        newAPITimers[instanceID]?.invalidate()
        newAPITimers[instanceID] = nil
        newAPINextFireNanoseconds[instanceID] = nil
        newAPIFetchTasks[instanceID]?.cancel()
        newAPIFetchTasks[instanceID] = nil
        newAPIRequestIDs[instanceID] = nil

        newAPIBalanceTimers[instanceID]?.invalidate()
        newAPIBalanceTimers[instanceID] = nil
        newAPIBalanceFetchTasks[instanceID]?.cancel()
        newAPIBalanceFetchTasks[instanceID] = nil

        codexUsageTimers[instanceID]?.invalidate()
        codexUsageTimers[instanceID] = nil
        codexUsageFetchTasks[instanceID]?.cancel()
        codexUsageFetchTasks[instanceID] = nil
        codexUsageRequestIDs[instanceID] = nil

        mihoyoGameTimers[instanceID]?.invalidate()
        mihoyoGameTimers[instanceID] = nil
        mihoyoGameFetchTasks[instanceID]?.cancel()
        mihoyoGameFetchTasks[instanceID] = nil
    }

    private func pauseCurrentPageRuntime() {
        cancelAllLongPressTasks()
        for (slot, instanceID) in runtimeInstancesBySlot where slot.pageID == interactionState.currentPageID {
            pauseRuntimeInstance(instanceID)
        }
    }

    private func pauseAllRuntimeInstances() {
        cancelAllLongPressTasks()
        for instanceID in runtimeSlotsByInstance.keys {
            pauseRuntimeInstance(instanceID)
        }
    }

    private func resumeCurrentPageRuntime() {
        guard canRunInternalRefresh else {
            return
        }

        reconcileRuntimeInstancesWithInteractionState()
        ensureCurrentPageRuntimeInstances()
        for (slot, instanceID) in runtimeInstancesBySlot where slot.pageID == interactionState.currentPageID {
            resumeRuntimeInstance(instanceID)
        }
    }

    private func resumeRuntimeInstance(_ instanceID: RuntimeInstanceID) {
        switch runtimeKindsByInstance[instanceID] {
        case .sub2API:
            resumeSub2APIRuntime(instanceID)
        case .sub2APIBalance:
            resumeSub2APIBalanceRuntime(instanceID)
        case .sub2APIDailyCost:
            resumeSub2APIDailyCostRuntime(instanceID)
        case .newAPIModelAvailability:
            resumeNewAPIRuntime(instanceID)
        case .newAPIBalance:
            resumeNewAPIBalanceRuntime(instanceID)
        case .codexUsage:
            resumeCodexUsageRuntime(instanceID)
        case .mihoyoGame:
            resumeMihoyoGameRuntime(instanceID)
        case nil:
            return
        }
    }

    private func resumeNewAPIRuntime(_ instanceID: RuntimeInstanceID) {
        guard let slot = runtimeSlotsByInstance[instanceID],
              let configuration = interactionState.configuration(for: slot.keyID),
              configuration.function == .newAPIModelAvailability,
              canRunInternalRefresh
        else { return }

        let newAPI = configuration.newAPIModelAvailability
        guard newAPI.isConfigurationComplete else { return }
        let decision = NewAPIAggregationRefreshDecision.resume(
            aggregationBin: newAPI.aggregationBin,
            latestSeriesTimestamp: newAPI.latestSelectedGroupSeriesTimestamp,
            now: Date()
        )
        applyNewAPIRefreshDecision(decision, for: slot.keyID)
    }

    private func applyNewAPIRefreshDecision(
        _ decision: NewAPIAggregationRefreshDecision,
        for keyID: Int
    ) {
        switch decision {
        case .refreshNow:
            fetchNewAPIModelAvailability(for: keyID)
        case let .wait(delay):
            scheduleNewAPITimer(for: keyID, after: delay)
        }
    }

    private func scheduleNewAPITimer(for keyID: Int, after delay: TimeInterval) {
        guard let instanceID = runtimeInstanceID(for: keyID),
              let configuration = interactionState.configuration(for: keyID),
              configuration.function == .newAPIModelAvailability,
              configuration.newAPIModelAvailability.isConfigurationComplete,
              canRunInternalRefresh
        else { return }
        newAPITimers[instanceID]?.invalidate()
        let fireAt = nowNanoseconds + UInt64(max(0, delay) * 1_000_000_000)
        newAPINextFireNanoseconds[instanceID] = fireAt
        newAPITimers[instanceID] = Timer.scheduledTimer(
            withTimeInterval: max(0, delay),
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.newAPITimers[instanceID] = nil
                self.newAPINextFireNanoseconds[instanceID] = nil
                self.fetchNewAPIModelAvailability(for: instanceID)
            }
        }
    }

    private func stopNewAPITimer(
        for instanceID: RuntimeInstanceID,
        preservesNextFire: Bool
    ) {
        newAPITimers[instanceID]?.invalidate()
        newAPITimers[instanceID] = nil
        if !preservesNextFire {
            newAPINextFireNanoseconds[instanceID] = nil
        }
    }

    private func fetchNewAPIModelAvailability(for keyID: Int) {
        guard let instanceID = runtimeInstanceID(for: keyID) else { return }
        fetchNewAPIModelAvailability(for: instanceID)
    }

    private func fetchNewAPIModelAvailability(for instanceID: RuntimeInstanceID) {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              let configuration = interactionState.configuration(for: slot.keyID),
              configuration.function == .newAPIModelAvailability,
              canRunInternalRefresh
        else { return }
        let newAPI = configuration.newAPIModelAvailability
        guard newAPI.isConfigurationComplete else { return }
        stopNewAPITimer(for: instanceID, preservesNextFire: false)
        newAPIFetchTasks[instanceID]?.cancel()
        let requestID = UUID()
        newAPIRequestIDs[instanceID] = requestID
        let baseURL = newAPI.baseURL
        let modelName = newAPI.normalizedModelName
        let selectedGroup = newAPI.selectedGroup
        let aggregationBin = newAPI.aggregationBin
        newAPIFetchTasks[instanceID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.newAPIFetcher.fetchModelAvailability(
                baseURL: baseURL,
                modelName: modelName
            )
            guard !Task.isCancelled,
                  self.newAPIRequestIDs[instanceID] == requestID,
                  let latestSlot = self.runtimeSlotsByInstance[instanceID],
                  let latest = self.interactionState.configuration(for: latestSlot.keyID),
                  latest.function == .newAPIModelAvailability,
                  latest.newAPIModelAvailability.baseURL == baseURL,
                  latest.newAPIModelAvailability.normalizedModelName == modelName,
                  latest.newAPIModelAvailability.selectedGroup == selectedGroup,
                  latest.newAPIModelAvailability.aggregationBin == aggregationBin
            else { return }
            let latestKeyID = latestSlot.keyID
            _ = self.interactionState.setNewAPILastResult(result, for: latestKeyID)
            _ = self.persistCurrentConfiguration()
            self.newAPIFetchTasks[instanceID] = nil
            self.newAPIRequestIDs[instanceID] = nil
            self.syncKeyDisplay(keyID: latestKeyID)
            let currentNewAPI = self.interactionState
                .newAPIModelAvailabilityConfiguration(for: latestKeyID)
            let decision = NewAPIAggregationRefreshDecision.afterRequest(
                aggregationBin: currentNewAPI.aggregationBin,
                latestSeriesTimestamp: currentNewAPI.latestSelectedGroupSeriesTimestamp,
                now: Date()
            )
            self.applyNewAPIRefreshDecision(decision, for: latestKeyID)
        }
    }

    private func isSub2APITokenPaused(for instanceID: RuntimeInstanceID) -> Bool {
        sub2APITokenPausedInstances.contains(instanceID)
    }

    /// 同一来源的 Sub2API 查询端点共用一次 refresh-token 轮换，避免并发刷新使
    /// 先返回的新 refresh token 被第二个旧请求立即作废。
    private func refreshSub2APIAuthentication(
        baseURL: String,
        refreshToken: String,
        dataSourceInstanceID: String
    ) async -> Sub2APIAuthInfo? {
        if let existing = sub2APIAuthRefreshTasks[dataSourceInstanceID] {
            return await existing.value
        }
        let fetcher = sub2APIFetcher
        let task = Task {
            await fetcher.refreshBearerToken(baseURL: baseURL, refreshToken: refreshToken)
        }
        sub2APIAuthRefreshTasks[dataSourceInstanceID] = task
        let result = await task.value
        sub2APIAuthRefreshTasks[dataSourceInstanceID] = nil
        return result
    }

    private func pauseSub2APIForTokenError(instanceID: RuntimeInstanceID) {
        sub2APITokenPausedInstances.insert(instanceID)
        stopSub2APITimer(for: instanceID, preservesNextFire: false)
        sub2APIGroupListRefreshTasks[instanceID]?.cancel()
        sub2APIGroupListRefreshTasks[instanceID] = nil
        sub2APIGroupListRefreshFireNanoseconds[instanceID] = nil
    }

    private func resumeSub2APIAfterBearerChange(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        sub2APITokenPausedInstances.remove(instanceID)
    }

    private func resolveCurrentSub2APISlot(
        for instanceID: RuntimeInstanceID
    ) -> (
        slot: RuntimeSlotID,
        config: DeckKeySub2APIConfiguration,
        dataSource: Sub2APIDataSourceConfiguration,
        dataSourceInstanceID: String,
        baseURL: String,
        bearerKey: String,
        refreshInterval: Int
    )? {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              interactionState.configuration(for: slot.keyID)?.displayMode == .function,
              interactionState.configuration(for: slot.keyID)?.function == .sub2API,
              let dataSourceConfiguration = interactionState
                .resolvedSub2APIDataSourceConfiguration(for: slot.keyID)
        else {
            return nil
        }

        let dataSourceConfigurationSource = Sub2APIDataSourceConfiguration(
            queryKind: Sub2APIDataSourceConfiguration.capacityPoolQueryKind,
            instanceID: dataSourceConfiguration.instanceID,
            baseURL: dataSourceConfiguration.baseURL,
            dataSourceInstanceID: dataSourceConfiguration.dataSourceInstanceID,
            refreshInterval: dataSourceConfiguration.refreshInterval,
            bearerKey: dataSourceConfiguration.bearerKey,
            credentialID: dataSourceConfiguration.credentialID
        )

        return (
            slot,
            interactionState.sub2APIConfiguration(for: slot.keyID),
            dataSourceConfigurationSource,
            interactionState.resolvedSub2APIDataSourceInstanceID(for: slot.keyID),
            dataSourceConfiguration.baseURL,
            interactionState.resolvedSub2APIBearerKey(for: slot.keyID),
            dataSourceConfiguration.refreshInterval
        )
    }

    private func sub2APIConsumerInstanceIDs(for dataSourceInstanceID: String) -> [RuntimeInstanceID] {
        runtimeInstancesBySlot.compactMap { slot, instanceID in
            guard slot.pageID == interactionState.currentPageID,
                  interactionState.configuration(for: slot.keyID)?.displayMode == .function,
                  interactionState.configuration(for: slot.keyID)?.function == .sub2API,
                  interactionState.resolvedSub2APIDataSourceInstanceID(for: slot.keyID)
                    == dataSourceInstanceID
            else {
                return nil
            }
            return instanceID
        }
        .sorted { first, second in
            let firstKeyID = runtimeSlotsByInstance[first]?.keyID ?? Int.max
            let secondKeyID = runtimeSlotsByInstance[second]?.keyID ?? Int.max
            return firstKeyID < secondKeyID
        }
    }

    private func sharedSub2APILeaderInstanceID(for dataSourceInstanceID: String) -> RuntimeInstanceID? {
        let consumerInstanceIDs = sub2APIConsumerInstanceIDs(for: dataSourceInstanceID)
        guard let firstInstanceID = consumerInstanceIDs.first else {
            return nil
        }

        let sourceIsShared = consumerInstanceIDs.count > 1
            || resolveCurrentSub2APISlot(for: firstInstanceID)?.config.dataSourceInstanceID != nil
        return sourceIsShared ? firstInstanceID : nil
    }

    private func fetchSub2API(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        fetchSub2API(for: instanceID)
    }

    private func fetchSub2API(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
        let resolved = resolveCurrentSub2APISlot(for: instanceID),
              !isSub2APITokenPaused(for: instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty
        else {
            return
        }

        if let leaderInstanceID = sharedSub2APILeaderInstanceID(
            for: resolved.dataSourceInstanceID
        ) {
            fetchSharedSub2API(for: leaderInstanceID)
            return
        }

        if resolved.config.poolSelectionMode == .availableConcurrency {
            guard resolved.config.isPoolSelectionConfirmed else {
                interactionState.setSub2APILastResult(
                    .networkError("请先选择并确定参与排序的号池"),
                    for: resolved.slot.keyID
                )
                return
            }
            fetchSub2APIRankedPools(for: instanceID)
            return
        }

        guard let selectedTargetGroupID = resolved.config.effectiveTargetGroupID else {
            return
        }

        stopSub2APITimer(for: instanceID, preservesNextFire: false)
        sub2APIFetchTasks[instanceID]?.cancel()
        let pageID = resolved.slot.pageID
        let fetcher = sub2APIFetcher
        let baseURL = resolved.baseURL
        let targetGroupID = selectedTargetGroupID
        let bearerKey = resolved.bearerKey
        let authInfo = resolved.dataSource.authInfo
        let keyID = resolved.slot.keyID

        sub2APIFetchTasks[instanceID] = Task { @MainActor [weak self] in
            var effectiveBearerKey = resolved.dataSource.effectiveAccessToken
            var expectedBearerKey = bearerKey
            if effectiveBearerKey.isEmpty {
                self?.sub2APIFetchTasks[instanceID] = nil
                self?.interactionState.setSub2APILastResult(
                    resolved.dataSource.isInvalidJSON
                        ? .invalidToken : .networkError("认证信息为空"),
                    for: keyID
                )
                return
            }

            // 如果需要刷新 token，先尝试刷新
            if let authInfo, authInfo.isExpiringSoon {
                if let newAuthInfo = await self?.refreshSub2APIAuthentication(
                    baseURL: baseURL,
                    refreshToken: authInfo.refreshToken,
                    dataSourceInstanceID: resolved.dataSourceInstanceID
                ) {
                    effectiveBearerKey = newAuthInfo.accessToken
                    // 更新存储的认证信息
                    if let jsonString = newAuthInfo.jsonString() {
                        self?.interactionState.setSub2APIBearerKey(
                            jsonString,
                            forDataSourceInstanceID: resolved.dataSourceInstanceID
                        )
                        expectedBearerKey = jsonString
                        _ = self?.persistCurrentConfiguration()
                    }
                }
            }

            let result = await fetcher.fetchCapacitySummary(
                baseURL: baseURL,
                targetGroupID: targetGroupID,
                bearerKey: effectiveBearerKey
            )
            guard !Task.isCancelled else { return }

            guard let self,
                  let latest = self.resolveCurrentSub2APISlot(for: instanceID),
                  latest.slot.pageID == pageID,
                  latest.baseURL == baseURL,
                  latest.config.effectiveTargetGroupID == targetGroupID
            else {
                return
            }

            self.sub2APIFetchTasks[instanceID] = nil
            self.interactionState.setSub2APILastResult(result, for: latest.slot.keyID)
            _ = self.persistCurrentConfiguration()
            if result.isTokenUnavailable {
                self.pauseSub2APIForTokenError(instanceID: instanceID)
            }
            let scheduleNext = { [weak self] in
                guard let self,
                      self.canRunInternalRefresh,
                      let latest = self.resolveCurrentSub2APISlot(for: instanceID),
                      latest.baseURL == baseURL,
                      latest.config.effectiveTargetGroupID == targetGroupID,
                      latest.bearerKey == expectedBearerKey,
                      !self.isSub2APITokenPaused(for: instanceID)
                else {
                    return
                }
                self.scheduleNextSub2APIRefresh(for: instanceID)
            }
            if case .connected = self.status, self.syncSummary != nil {
                self.syncKeyDisplay(keyID: latest.slot.keyID) { _ in
                    scheduleNext()
                }
            } else {
                self.syncKeyDisplay(keyID: latest.slot.keyID)
                scheduleNext()
            }
        }
    }

    /// 排序模式的 standalone 容量查询：始终拉取本次完整号池响应，
    /// 以响应与已提交集合的交集排序并校验排名；越界只报错，不再发单池摘要查询。
    private func fetchSub2APIRankedPools(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APISlot(for: instanceID),
              resolved.config.poolSelectionMode == .availableConcurrency,
              resolved.config.isPoolSelectionConfirmed,
              !isSub2APITokenPaused(for: instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty
        else {
            return
        }

        stopSub2APITimer(for: instanceID, preservesNextFire: false)
        sub2APIFetchTasks[instanceID]?.cancel()
        let pageID = resolved.slot.pageID
        let fetcher = sub2APIFetcher
        let baseURL = resolved.baseURL
        let bearerKey = resolved.bearerKey
        let authInfo = resolved.dataSource.authInfo
        let keyID = resolved.slot.keyID
        let poolRank = resolved.config.poolRank
        let selectedPoolIDs = resolved.config.selectedPoolIDs

        sub2APIFetchTasks[instanceID] = Task { @MainActor [weak self] in
            var effectiveBearerKey = resolved.dataSource.effectiveAccessToken
            var expectedBearerKey = bearerKey
            if effectiveBearerKey.isEmpty {
                self?.sub2APIFetchTasks[instanceID] = nil
                self?.interactionState.setSub2APILastResult(
                    resolved.dataSource.isInvalidJSON
                        ? .invalidToken : .networkError("认证信息为空"),
                    for: keyID
                )
                return
            }

            if let authInfo, authInfo.isExpiringSoon {
                if let newAuthInfo = await self?.refreshSub2APIAuthentication(
                    baseURL: baseURL,
                    refreshToken: authInfo.refreshToken,
                    dataSourceInstanceID: resolved.dataSourceInstanceID
                ) {
                    effectiveBearerKey = newAuthInfo.accessToken
                    if let jsonString = newAuthInfo.jsonString() {
                        self?.interactionState.setSub2APIBearerKey(
                            jsonString,
                            forDataSourceInstanceID: resolved.dataSourceInstanceID
                        )
                        expectedBearerKey = jsonString
                        _ = self?.persistCurrentConfiguration()
                    }
                }
            }

            let result = await fetcher.fetchCapacityGroups(baseURL: baseURL, bearerKey: effectiveBearerKey)
            guard !Task.isCancelled else { return }

            guard let self,
                  let latest = self.resolveCurrentSub2APISlot(for: instanceID),
                  latest.slot.pageID == pageID,
                  latest.baseURL == baseURL,
                  latest.config.poolSelectionMode == .availableConcurrency,
                  latest.config.poolRank == poolRank,
                  latest.config.selectedPoolIDs == selectedPoolIDs
            else {
                return
            }

            self.sub2APIFetchTasks[instanceID] = nil
            self.applySub2APIGroupListResult(result, to: latest.slot.keyID)
            if result.isTokenUnavailable {
                self.pauseSub2APIForTokenError(instanceID: instanceID)
            }
            let scheduleNext = { [weak self] in
                guard let self,
                      self.canRunInternalRefresh,
                      let latest = self.resolveCurrentSub2APISlot(for: instanceID),
                      latest.slot.pageID == pageID,
                      latest.baseURL == baseURL,
                      latest.bearerKey == expectedBearerKey,
                      !self.isSub2APITokenPaused(for: instanceID)
                else {
                    return
                }
                self.scheduleNextSub2APIRefresh(for: instanceID)
            }
            if case .connected = self.status, self.syncSummary != nil {
                self.syncKeyDisplay(keyID: latest.slot.keyID) { _ in
                    scheduleNext()
                }
            } else {
                self.syncKeyDisplay(keyID: latest.slot.keyID)
                scheduleNext()
            }
        }
    }

    private func fetchSharedSub2API(
        for leaderInstanceID: RuntimeInstanceID,
        manualUnlockKeyID: Int? = nil
    ) {
        guard canRunInternalRefresh,
              sub2APIFetchTasks[leaderInstanceID] == nil,
              let resolved = resolveCurrentSub2APISlot(for: leaderInstanceID),
              !isSub2APITokenPaused(for: leaderInstanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty
        else {
            return
        }

        let consumerInstanceIDs = sub2APIConsumerInstanceIDs(
            for: resolved.dataSourceInstanceID
        )
        guard consumerInstanceIDs.contains(where: { instanceID in
            guard let consumer = resolveCurrentSub2APISlot(for: instanceID) else {
                return false
            }
            return consumer.config.effectiveTargetGroupID != nil
                || consumer.config.poolSelectionMode == .availableConcurrency
        }) else {
            return
        }

        for consumerInstanceID in consumerInstanceIDs {
            stopSub2APITimer(for: consumerInstanceID, preservesNextFire: false)
            if consumerInstanceID != leaderInstanceID {
                sub2APIFetchTasks[consumerInstanceID]?.cancel()
                sub2APIFetchTasks[consumerInstanceID] = nil
            }
        }
        let pageID = resolved.slot.pageID
        let dataSourceInstanceID = resolved.dataSourceInstanceID
        let baseURL = resolved.baseURL
        let bearerKey = resolved.bearerKey
        let authInfo = resolved.dataSource.authInfo
        let fetcher = sub2APIFetcher
        sub2APIFetchTasks[leaderInstanceID] = Task { @MainActor [weak self] in
            var effectiveBearerKey = resolved.dataSource.effectiveAccessToken
            var expectedBearerKey = bearerKey
            if effectiveBearerKey.isEmpty {
                self?.sub2APIFetchTasks[leaderInstanceID] = nil
                return
            }

            if let authInfo, authInfo.isExpiringSoon {
                if let newAuthInfo = await self?.refreshSub2APIAuthentication(
                    baseURL: baseURL,
                    refreshToken: authInfo.refreshToken,
                    dataSourceInstanceID: dataSourceInstanceID
                ) {
                    effectiveBearerKey = newAuthInfo.accessToken
                    if let jsonString = newAuthInfo.jsonString() {
                        self?.interactionState.setSub2APIBearerKey(
                            jsonString,
                            forDataSourceInstanceID: dataSourceInstanceID
                        )
                        expectedBearerKey = jsonString
                        _ = self?.persistCurrentConfiguration()
                    }
                }
            }

            let result = await fetcher.fetchCapacityGroups(
                baseURL: baseURL,
                bearerKey: effectiveBearerKey
            )
            guard !Task.isCancelled,
                  let self,
                  let latestLeader = self.resolveCurrentSub2APISlot(for: leaderInstanceID),
                  latestLeader.slot.pageID == pageID,
                      latestLeader.dataSourceInstanceID == dataSourceInstanceID,
                      latestLeader.baseURL == baseURL,
                      latestLeader.bearerKey == expectedBearerKey
            else {
                return
            }

            self.sub2APIFetchTasks[leaderInstanceID] = nil
            let latestConsumerInstanceIDs = self.sub2APIConsumerInstanceIDs(
                for: dataSourceInstanceID
            )
            guard let currentLeaderInstanceID = self.sharedSub2APILeaderInstanceID(
                for: dataSourceInstanceID
            ),
                  let currentLeader = self.resolveCurrentSub2APISlot(
                    for: currentLeaderInstanceID
                  )
            else {
                return
            }
            var keyIDs: Set<Int> = []
            for consumerInstanceID in latestConsumerInstanceIDs {
                guard let consumer = self.resolveCurrentSub2APISlot(for: consumerInstanceID),
                      consumer.slot.pageID == pageID
                else {
                    continue
                }
                keyIDs.insert(consumer.slot.keyID)
                var isSuccessfulGroupList = false
                if case .success = result {
                    isSuccessfulGroupList = true
                }
                let manualFetchUnlocked: Bool?
                if consumer.slot.keyID == manualUnlockKeyID {
                    // 只有手动触发获取的按键改变解锁资格，其余共享消费者不参与。
                    manualFetchUnlocked = isSuccessfulGroupList
                } else {
                    manualFetchUnlocked = nil
                }
                self.applySub2APIGroupListResult(
                    result,
                    to: consumer.slot.keyID,
                    manualFetchUnlocked: manualFetchUnlocked
                )
                if result.isTokenUnavailable {
                    self.pauseSub2APIForTokenError(instanceID: consumerInstanceID)
                }
            }

            let followerKeyIDs = keyIDs.subtracting([currentLeader.slot.keyID])
            if !followerKeyIDs.isEmpty {
                self.syncKeyDisplays(keyIDs: followerKeyIDs)
            }
            let scheduleNext = { [weak self] in
                guard let self,
                      self.canRunInternalRefresh,
                      let latestLeader = self.resolveCurrentSub2APISlot(for: currentLeaderInstanceID),
                      latestLeader.dataSourceInstanceID == dataSourceInstanceID,
                      latestLeader.baseURL == baseURL,
                      latestLeader.bearerKey == expectedBearerKey,
                      !self.isSub2APITokenPaused(for: currentLeaderInstanceID)
                else {
                    return
                }
                self.scheduleNextSub2APIRefresh(for: currentLeaderInstanceID)
            }
            if case .connected = self.status, self.syncSummary != nil {
                self.syncKeyDisplay(keyID: currentLeader.slot.keyID) { _ in
                    scheduleNext()
                }
            } else {
                self.syncKeyDisplay(keyID: currentLeader.slot.keyID)
                scheduleNext()
            }
        }
    }

    /// 将完整号池响应应用到某个按键：更新号池列表状态、按交集选出容量结果并持久化。
    /// `manualFetchUnlocked` 仅在手动“从服务器获取号池”的请求结果时传入，用于解锁选择按钮。
    private func applySub2APIGroupListResult(
        _ result: Sub2APIGroupListResult,
        to keyID: Int,
        manualFetchUnlocked: Bool? = nil
    ) {
        let groupListState: DeckKeySub2APIGroupListState
        let capacityResult: Sub2APICapacityResult
        switch result {
        case let .success(items):
            groupListState = .success(items: items)
            let configuration = interactionState.sub2APIConfiguration(for: keyID)
            if configuration.poolSelectionMode == .availableConcurrency {
                let rankedPools = DeckKeySub2APIConfiguration.rankedPools(
                    inItems: items,
                    selectedPoolIDs: configuration.selectedPoolIDs
                )
                if !configuration.isPoolSelectionConfirmed {
                    capacityResult = .networkError("请先选择并确定参与排序的号池")
                } else if let item = DeckKeySub2APIConfiguration.rankedItem(
                    inItems: items,
                    selectedPoolIDs: configuration.selectedPoolIDs,
                    rank: configuration.poolRank
                ) {
                    capacityResult = .success(item: item)
                } else {
                    capacityResult = .networkError(
                        "排名 \(configuration.poolRank) 超出已选号池数 \(rankedPools.count)"
                    )
                }
            } else {
                capacityResult = items.first { $0.groupID == configuration.targetGroupID }
                    .map { .success(item: $0) } ?? .notFound
            }
        case .invalidToken:
            groupListState = .invalidToken
            capacityResult = .invalidToken
        case .tokenExpired:
            groupListState = .tokenExpired
            capacityResult = .tokenExpired
        case let .networkError(message):
            groupListState = .networkError(message)
            capacityResult = .networkError(message)
        }
        interactionState.setSub2APIGroupListState(
            groupListState,
            for: keyID,
            manualFetchUnlocked: manualFetchUnlocked
        )
        interactionState.setSub2APILastResult(capacityResult, for: keyID)
        _ = persistCurrentConfiguration()
    }

    private func fetchSub2APIGroupList(for keyID: Int, manualUnlock: Bool = false) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        fetchSub2APIGroupList(for: instanceID, manualUnlock: manualUnlock)
    }

    private func fetchSub2APIGroupList(for instanceID: RuntimeInstanceID, manualUnlock: Bool = false) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APISlot(for: instanceID),
              !isSub2APITokenPaused(for: instanceID)
        else {
            return
        }

        if let leaderInstanceID = sharedSub2APILeaderInstanceID(
            for: resolved.dataSourceInstanceID
        ) {
            fetchSharedSub2API(
                for: leaderInstanceID,
                manualUnlockKeyID: manualUnlock ? resolved.slot.keyID : nil
            )
            return
        }

        guard !resolved.baseURL.isEmpty, !resolved.bearerKey.isEmpty else {
            interactionState.setSub2APIGroupListState(
                .networkError("请先填写 Base URL 和 Bearer Key"),
                for: resolved.slot.keyID,
                manualFetchUnlocked: manualUnlock ? false : nil
            )
            return
        }

        stopSub2APIGroupListRefresh(for: instanceID, preservesNextFire: false)
        sub2APIGroupListTasks[instanceID]?.cancel()
        interactionState.setSub2APIGroupListState(.loading, for: resolved.slot.keyID)
        sub2APIGroupListLastRequestNanoseconds[instanceID] = nowNanoseconds
        let pageID = resolved.slot.pageID
        let fetcher = sub2APIFetcher
        let baseURL = resolved.baseURL
        let authInfo = resolved.dataSource.authInfo
        let keyID = resolved.slot.keyID

        sub2APIGroupListTasks[instanceID] = Task { @MainActor [weak self] in
            var effectiveBearerKey = resolved.dataSource.effectiveAccessToken
            if effectiveBearerKey.isEmpty {
                self?.sub2APIGroupListTasks[instanceID] = nil
                self?.interactionState.setSub2APIGroupListState(
                    resolved.dataSource.isInvalidJSON
                        ? .invalidToken : .networkError("认证信息为空"),
                    for: keyID,
                    manualFetchUnlocked: manualUnlock ? false : nil
                )
                return
            }

            if let authInfo, authInfo.isExpiringSoon {
                if let newAuthInfo = await self?.refreshSub2APIAuthentication(
                    baseURL: baseURL,
                    refreshToken: authInfo.refreshToken,
                    dataSourceInstanceID: resolved.dataSourceInstanceID
                ) {
                    effectiveBearerKey = newAuthInfo.accessToken
                    if let jsonString = newAuthInfo.jsonString() {
                        self?.interactionState.setSub2APIBearerKey(
                            jsonString,
                            forDataSourceInstanceID: resolved.dataSourceInstanceID
                        )
                        _ = self?.persistCurrentConfiguration()
                    }
                }
            }

            let result = await fetcher.fetchCapacityGroups(baseURL: baseURL, bearerKey: effectiveBearerKey)
            guard !Task.isCancelled else { return }

            guard let self,
                  let latest = self.resolveCurrentSub2APISlot(for: instanceID),
                  latest.slot.pageID == pageID,
                  latest.baseURL == baseURL
            else {
                return
            }

            self.sub2APIGroupListTasks[instanceID] = nil
            let groupListState: DeckKeySub2APIGroupListState
            var isSuccessfulGroupList = false
            switch result {
            case let .success(items):
                groupListState = .success(items: items)
                isSuccessfulGroupList = true
            case .invalidToken:
                groupListState = .invalidToken
            case .tokenExpired:
                groupListState = .tokenExpired
            case let .networkError(message):
                groupListState = .networkError(message)
            }

            if result.isTokenUnavailable {
                self.pauseSub2APIForTokenError(instanceID: instanceID)
            }
            self.interactionState.setSub2APIGroupListState(
                groupListState,
                for: latest.slot.keyID,
                manualFetchUnlocked: manualUnlock ? isSuccessfulGroupList : nil
            )
        }
    }

    private func scheduleSub2APIGroupListRefresh(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        scheduleSub2APIGroupListRefresh(for: instanceID)
    }

    private func scheduleSub2APIGroupListRefresh(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APISlot(for: instanceID),
              !isSub2APITokenPaused(for: instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty
        else {
            stopSub2APIGroupListRefresh(for: instanceID, preservesNextFire: false)
            return
        }

        let now = nowNanoseconds
        let minimumInterval = sub2APIGroupListMinimumIntervalNanoseconds
        guard let lastRequest = sub2APIGroupListLastRequestNanoseconds[instanceID],
              now < lastRequest + minimumInterval
        else {
            stopSub2APIGroupListRefresh(for: instanceID, preservesNextFire: false)
            fetchSub2APIGroupList(for: instanceID)
            return
        }

        scheduleSub2APIGroupListRefresh(for: instanceID, fireAt: lastRequest + minimumInterval)
    }

    private func scheduleSub2APIGroupListRefresh(
        for instanceID: RuntimeInstanceID,
        fireAt fireNanoseconds: UInt64
    ) {
        guard canRunInternalRefresh,
              resolveCurrentSub2APISlot(for: instanceID) != nil,
              !isSub2APITokenPaused(for: instanceID)
        else {
            return
        }

        stopSub2APIGroupListRefresh(for: instanceID, preservesNextFire: true)
        sub2APIGroupListRefreshFireNanoseconds[instanceID] = fireNanoseconds
        let now = nowNanoseconds
        guard fireNanoseconds > now else {
            sub2APIGroupListRefreshFireNanoseconds[instanceID] = nil
            fetchSub2APIGroupList(for: instanceID)
            return
        }

        let delayNanoseconds = fireNanoseconds - now
        sub2APIGroupListRefreshTasks[instanceID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else {
                return
            }

            self?.sub2APIGroupListRefreshTasks[instanceID] = nil
            self?.sub2APIGroupListRefreshFireNanoseconds[instanceID] = nil
            self?.fetchSub2APIGroupList(for: instanceID)
        }
    }

    private func stopSub2APIGroupListRefresh(
        for instanceID: RuntimeInstanceID,
        preservesNextFire: Bool
    ) {
        sub2APIGroupListRefreshTasks[instanceID]?.cancel()
        sub2APIGroupListRefreshTasks[instanceID] = nil
        if !preservesNextFire {
            sub2APIGroupListRefreshFireNanoseconds[instanceID] = nil
        }
    }

    private func resumeSub2APIRuntime(_ instanceID: RuntimeInstanceID) {
        guard let resolved = resolveCurrentSub2APISlot(for: instanceID),
              !isSub2APITokenPaused(for: instanceID)
        else {
            return
        }
        if let groupListFireNanoseconds = sub2APIGroupListRefreshFireNanoseconds[instanceID] {
            scheduleSub2APIGroupListRefresh(for: instanceID, fireAt: groupListFireNanoseconds)
        }

        let interval = TimeInterval(resolved.refreshInterval) * sub2APIRefreshSecondDuration
        switch DeckRefreshResumeDecision.resolve(
            lastSuccessfulRefreshAt: resolved.config.lastSuccessfulRefreshAt,
            hasSnapshot: resolved.config.lastSuccessfulSnapshot != nil,
            interval: interval,
            now: Date()
        ) {
        case .refreshNow:
            fetchSub2API(for: instanceID)
        case let .wait(remaining):
            let fireAt = sub2APINextFireNanoseconds[instanceID]
                ?? nowNanoseconds + UInt64(remaining * 1_000_000_000)
            scheduleSub2APIRefresh(for: instanceID, fireAt: fireAt)
        }
    }

    private func resolveCurrentCodexUsageSlot(
        for instanceID: RuntimeInstanceID
    ) -> (slot: RuntimeSlotID, config: DeckKeyCodexUsageConfiguration)? {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              let keyConfiguration = interactionState.configuration(for: slot.keyID),
              keyConfiguration.displayMode == .function,
              let dataSource = keyConfiguration.function.usageDataSource
        else {
            return nil
        }

        var configuration = keyConfiguration.codexUsage
        configuration.dataSource = dataSource
        return (slot, configuration)
    }

    private func fetchCodexUsage(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        fetchCodexUsage(for: instanceID)
    }

    private static func canRefreshUsage(_ configuration: DeckKeyCodexUsageConfiguration) -> Bool {
        switch configuration.dataSource {
        case .zcode:
            return configuration.zcodeBookmarkData != nil
        case .antigravity:
            return true
        case .codex:
            switch configuration.authSource {
            case .authFile:
                return configuration.bookmarkData != nil
            case .manualJSON:
                return !configuration.manualAuthData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    private func fetchCodexUsage(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentCodexUsageSlot(for: instanceID)
        else {
            return
        }

        stopCodexUsageTimer(for: instanceID, preservesNextFire: false)
        codexUsageFetchTasks[instanceID]?.cancel()
        let requestID = UUID()
        codexUsageRequestIDs[instanceID] = requestID
        let pageID = resolved.slot.pageID
        let authFilePath = resolved.config.authFilePath
        let bookmarkData = resolved.config.bookmarkData
        let manualAuthData = resolved.config.manualAuthData
        let authSource = resolved.config.authSource
        let dataSource = resolved.config.dataSource
        let zcodeConfigFilePath = resolved.config.zcodeConfigFilePath
        let zcodeBookmarkData = resolved.config.zcodeBookmarkData
        let antigravityModelFamily = resolved.config.antigravityModelFamily
        let codexFetcher = codexUsageFetcher
        let zcodeFetcher = zcodeUsageFetcher
        let antigravityFetcher = antigravityUsageFetcher
        codexUsageFetchTasks[instanceID] = Task { @MainActor [weak self] in
            let result: CodexUsageResult
            switch dataSource {
            case .codex:
                result = await codexFetcher.fetchUsage(configuration: resolved.config)
            case .zcode:
                result = await zcodeFetcher.fetchUsage(configuration: resolved.config)
            case .antigravity:
                result = await antigravityFetcher.fetchUsage(configuration: resolved.config)
            }
            guard !Task.isCancelled,
                  let self,
                  self.codexUsageRequestIDs[instanceID] == requestID,
                  let latest = self.resolveCurrentCodexUsageSlot(for: instanceID),
                  latest.slot.pageID == pageID,
                  latest.config.dataSource == dataSource,
                  latest.config.authSource == authSource,
                  latest.config.authFilePath == authFilePath,
                  latest.config.bookmarkData == bookmarkData,
                  latest.config.manualAuthData == manualAuthData,
                  latest.config.zcodeConfigFilePath == zcodeConfigFilePath,
                  latest.config.zcodeBookmarkData == zcodeBookmarkData,
                  latest.config.antigravityModelFamily == antigravityModelFamily
            else {
                return
            }

            self.codexUsageFetchTasks[instanceID] = nil
            self.codexUsageRequestIDs[instanceID] = nil
            self.interactionState.setCodexUsageLastResult(result, for: latest.slot.keyID)
            _ = self.persistCurrentConfiguration()
            self.syncKeyDisplay(keyID: latest.slot.keyID)
            self.scheduleNextCodexUsageRefresh(for: instanceID)
        }
    }

    private func scheduleNextCodexUsageRefresh(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentCodexUsageSlot(for: instanceID),
              Self.canRefreshUsage(resolved.config)
        else {
            return
        }

        let intervalNanoseconds = UInt64(
            TimeInterval(resolved.config.refreshIntervalMinutes)
                * codexUsageRefreshMinuteDuration
                * 1_000_000_000
        )
        scheduleCodexUsageRefresh(
            for: instanceID,
            fireAt: nowNanoseconds + intervalNanoseconds
        )
    }

    private func scheduleCodexUsageRefresh(
        for instanceID: RuntimeInstanceID,
        fireAt fireNanoseconds: UInt64
    ) {
        stopCodexUsageTimer(for: instanceID, preservesNextFire: true)
        guard canRunInternalRefresh,
              resolveCurrentCodexUsageSlot(for: instanceID) != nil
        else {
            return
        }

        codexUsageNextFireNanoseconds[instanceID] = fireNanoseconds
        let now = nowNanoseconds
        guard fireNanoseconds > now else {
            codexUsageNextFireNanoseconds[instanceID] = nil
            fetchCodexUsage(for: instanceID)
            return
        }

        let interval = TimeInterval(fireNanoseconds - now) / 1_000_000_000
        codexUsageTimers[instanceID] = Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.codexUsageTimers[instanceID] = nil
                self?.codexUsageNextFireNanoseconds[instanceID] = nil
                self?.fetchCodexUsage(for: instanceID)
            }
        }
    }

    private func stopCodexUsageTimer(
        for instanceID: RuntimeInstanceID,
        preservesNextFire: Bool
    ) {
        codexUsageTimers[instanceID]?.invalidate()
        codexUsageTimers[instanceID] = nil
        if !preservesNextFire {
            codexUsageNextFireNanoseconds[instanceID] = nil
        }
    }

    private func resumeCodexUsageRuntime(_ instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentCodexUsageSlot(for: instanceID)
        else {
            return
        }

        let interval = TimeInterval(resolved.config.refreshIntervalMinutes) * codexUsageRefreshMinuteDuration
        switch DeckRefreshResumeDecision.resolve(
            lastSuccessfulRefreshAt: resolved.config.lastSuccessfulRefreshAt,
            hasSnapshot: resolved.config.lastSuccessfulSnapshot != nil,
            interval: interval,
            now: Date()
        ) {
        case .refreshNow:
            fetchCodexUsage(for: instanceID)
        case let .wait(remaining):
            let fireAt = codexUsageNextFireNanoseconds[instanceID]
                ?? nowNanoseconds + UInt64(remaining * 1_000_000_000)
            scheduleCodexUsageRefresh(for: instanceID, fireAt: fireAt)
        }
    }

    private func fetchMihoyoGameStatus(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        fetchMihoyoGameStatus(for: instanceID)
    }

    private func resolveCurrentMihoyoGameSlot(
        for instanceID: RuntimeInstanceID
    ) -> (slot: RuntimeSlotID, game: MihoyoGame, config: DeckKeyMihoyoGameConfiguration)? {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              interactionState.configuration(for: slot.keyID)?.displayMode == .function,
              let game = interactionState.mihoyoGame(for: slot.keyID)
        else {
            return nil
        }

        return (slot, game, interactionState.mihoyoGameConfiguration(for: slot.keyID))
    }

    private func fetchMihoyoGameStatus(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentMihoyoGameSlot(for: instanceID)
        else {
            return
        }

        guard let session = mihoyoSession else {
            if interactionState.setMihoyoGameLastResult(.loginRequired, for: resolved.slot.keyID) {
                syncKeyDisplay(keyID: resolved.slot.keyID)
            }
            return
        }

        mihoyoGameFetchTasks[instanceID]?.cancel()
        let pageID = resolved.slot.pageID
        let service = mihoyoGameService
        let game = resolved.game
        mihoyoGameFetchTasks[instanceID] = Task { @MainActor [weak self] in
            let result = await service.fetchDailyStatus(game: game, session: session)
            guard !Task.isCancelled else { return }

            guard let self,
                  let latest = self.resolveCurrentMihoyoGameSlot(for: instanceID),
                  latest.slot.pageID == pageID,
                  self.mihoyoSession == session,
                  latest.game == game
            else {
                return
            }

            self.mihoyoGameFetchTasks[instanceID] = nil
            self.interactionState.setMihoyoGameLastResult(result, for: latest.slot.keyID)
            _ = self.persistCurrentConfiguration()
            switch result {
            case let .loginExpired(message):
                self.invalidateMihoyoSession(
                    loginState: .expired(message),
                    keyResult: .loginExpired(message)
                )
                return
            case .loginRequired:
                self.invalidateMihoyoSession(
                    loginState: .notLoggedIn,
                    keyResult: .loginRequired
                )
                return
            case .success, .noBoundRole, .networkError:
                break
            }
            self.syncKeyDisplay(keyID: latest.slot.keyID)
            // 以请求完成时刻作为下一周期起点，保持成功时间与 Timer 对齐。
            self.scheduleNextMihoyoGameRefresh(for: instanceID)
        }
    }

    private func invalidateMihoyoSession(
        loginState: MihoyoLoginState,
        keyResult: MihoyoGameStatusResult
    ) {
        mihoyoSession = nil
        mihoyoSessionStore.clearSession()
        mihoyoLoginState = loginState
        cancelAllMihoyoGameTimers(preservesNextFire: false)
        cancelAllMihoyoGameFetchTasks()
        markAllMihoyoKeys(result: keyResult)
    }

    private func finishMihoyoLogin(_ session: MihoyoLoginSession) {
        guard mihoyoSessionStore.saveSession(session) else {
            mihoyoSession = nil
            mihoyoLoginState = .failed("无法安全保存登录会话，请检查 Keychain 权限后重试")
            cancelAllMihoyoGameTimers(preservesNextFire: false)
            cancelAllMihoyoGameFetchTasks()
            markAllMihoyoKeys(result: .loginRequired)
            return
        }

        mihoyoSession = session
        mihoyoLoginState = .loggedIn(accountID: session.accountID)
        guard canRunInternalRefresh else {
            return
        }

        startAssignedMihoyoGameTimers()
        refreshAssignedMihoyoGameStatuses()
    }

    private func failMihoyoLogin(_ message: String) {
        mihoyoSession = nil
        mihoyoSessionStore.clearSession()
        mihoyoLoginState = .failed(message)
        cancelAllMihoyoGameTimers(preservesNextFire: false)
        cancelAllMihoyoGameFetchTasks()
        markAllMihoyoKeys(result: .loginRequired)
    }

    private func expireMihoyoLogin(_ message: String) {
        mihoyoSession = nil
        mihoyoSessionStore.clearSession()
        mihoyoLoginState = .expired(message)
        cancelAllMihoyoGameTimers(preservesNextFire: false)
        cancelAllMihoyoGameFetchTasks()
        markAllMihoyoKeys(result: .loginRequired)
    }

    private func refreshAssignedMihoyoGameStatuses() {
        guard canRunInternalRefresh else {
            return
        }

        for key in layout.keys where interactionState.mihoyoGame(for: key.id) != nil {
            fetchMihoyoGameStatus(for: key.id)
        }
    }

    private func markAllMihoyoKeys(result: MihoyoGameStatusResult) {
        for key in layout.keys where interactionState.mihoyoGame(for: key.id) != nil {
            if interactionState.setMihoyoGameLastResult(result, for: key.id) {
                syncKeyDisplay(keyID: key.id)
            }
        }
    }

    private func resolveCurrentSub2APIBalanceSlot(
        for instanceID: RuntimeInstanceID
    ) -> (
        slot: RuntimeSlotID,
        config: DeckKeySub2APIBalanceConfiguration,
        dataSource: Sub2APIDataSourceConfiguration,
        dataSourceInstanceID: String,
        baseURL: String,
        bearerKey: String,
        refreshInterval: Int
    )? {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              interactionState.configuration(for: slot.keyID)?.displayMode == .function,
              interactionState.configuration(for: slot.keyID)?.function == .sub2APIBalance,
              let dataSource = interactionState.resolvedSub2APIDataSourceValue(for: slot.keyID)
        else { return nil }

        return (
            slot,
            interactionState.sub2APIBalanceConfiguration(for: slot.keyID),
            dataSource,
            interactionState.resolvedSub2APIDataSourceInstanceID(for: slot.keyID),
            dataSource.baseURL,
            dataSource.bearerKey,
            dataSource.refreshInterval
        )
    }

    private func sub2APIBalanceConsumerInstanceIDs(
        for dataSourceInstanceID: String
    ) -> [RuntimeInstanceID] {
        runtimeInstancesBySlot.compactMap { slot, instanceID in
            guard slot.pageID == interactionState.currentPageID,
                  interactionState.configuration(for: slot.keyID)?.displayMode == .function,
                  interactionState.configuration(for: slot.keyID)?.function == .sub2APIBalance,
                  interactionState.resolvedSub2APIDataSourceInstanceID(for: slot.keyID)
                    == dataSourceInstanceID
            else { return nil }
            return instanceID
        }
        .sorted { (runtimeSlotsByInstance[$0]?.keyID ?? .max) < (runtimeSlotsByInstance[$1]?.keyID ?? .max) }
    }

    private func sharedSub2APIBalanceLeaderInstanceID(
        for dataSourceInstanceID: String
    ) -> RuntimeInstanceID? {
        let consumers = sub2APIBalanceConsumerInstanceIDs(for: dataSourceInstanceID)
        guard let first = consumers.first else { return nil }
        let isShared = consumers.count > 1
            || resolveCurrentSub2APIBalanceSlot(for: first)?.config.dataSourceInstanceID != nil
        return isShared ? first : nil
    }

    private func fetchSub2APIBalance(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else { return }
        fetchSub2APIBalance(for: instanceID)
    }

    private func fetchSub2APIBalance(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APIBalanceSlot(for: instanceID),
              !sub2APIBalanceTokenPausedInstances.contains(instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty
        else { return }

        let leaderInstanceID = sharedSub2APIBalanceLeaderInstanceID(
            for: resolved.dataSourceInstanceID
        ) ?? instanceID
        if leaderInstanceID != instanceID {
            fetchSub2APIBalance(for: leaderInstanceID)
            return
        }
        guard sub2APIBalanceFetchTasks[leaderInstanceID] == nil else { return }

        let consumerInstanceIDs = sub2APIBalanceConsumerInstanceIDs(
            for: resolved.dataSourceInstanceID
        )
        let consumers = consumerInstanceIDs.isEmpty ? [instanceID] : consumerInstanceIDs
        for consumer in consumers {
            stopSub2APIBalanceTimer(for: consumer, preservesNextFire: false)
            if consumer != leaderInstanceID {
                sub2APIBalanceFetchTasks[consumer]?.cancel()
                sub2APIBalanceFetchTasks[consumer] = nil
            }
        }

        let pageID = resolved.slot.pageID
        let dataSourceInstanceID = resolved.dataSourceInstanceID
        let baseURL = resolved.baseURL
        let bearerKey = resolved.bearerKey
        let fetcher = sub2APIFetcher
        sub2APIBalanceFetchTasks[leaderInstanceID] = Task { @MainActor [weak self] in
            var effectiveToken = resolved.dataSource.effectiveAccessToken
            var expectedBearerKey = bearerKey
            if effectiveToken.isEmpty {
                let result: Sub2APIBalanceResult = resolved.dataSource.isInvalidJSON
                    ? .invalidToken : .networkError("认证信息为空")
                self?.finishSub2APIBalanceFetch(
                    result,
                    leaderInstanceID: leaderInstanceID,
                    pageID: pageID,
                    dataSourceInstanceID: dataSourceInstanceID,
                    baseURL: baseURL,
                    expectedBearerKey: expectedBearerKey
                )
                return
            }

            if let authInfo = resolved.dataSource.authInfo, authInfo.isExpiringSoon,
               let refreshed = await self?.refreshSub2APIAuthentication(
                baseURL: baseURL,
                refreshToken: authInfo.refreshToken,
                dataSourceInstanceID: dataSourceInstanceID
               ) {
                effectiveToken = refreshed.accessToken
                if let json = refreshed.jsonString() {
                    self?.interactionState.setSub2APIBearerKey(
                        json,
                        forDataSourceInstanceID: dataSourceInstanceID
                    )
                    expectedBearerKey = json
                    _ = self?.persistCurrentConfiguration()
                }
            }

            let result = await fetcher.fetchBalance(baseURL: baseURL, bearerKey: effectiveToken)
            guard !Task.isCancelled else { return }
            self?.finishSub2APIBalanceFetch(
                result,
                leaderInstanceID: leaderInstanceID,
                pageID: pageID,
                dataSourceInstanceID: dataSourceInstanceID,
                baseURL: baseURL,
                expectedBearerKey: expectedBearerKey
            )
        }
    }

    private func finishSub2APIBalanceFetch(
        _ result: Sub2APIBalanceResult,
        leaderInstanceID: RuntimeInstanceID,
        pageID: String,
        dataSourceInstanceID: String,
        baseURL: String,
        expectedBearerKey: String
    ) {
        guard let latestLeader = resolveCurrentSub2APIBalanceSlot(for: leaderInstanceID),
              latestLeader.slot.pageID == pageID,
              latestLeader.dataSourceInstanceID == dataSourceInstanceID,
              latestLeader.baseURL == baseURL,
              latestLeader.bearerKey == expectedBearerKey
        else { return }

        sub2APIBalanceFetchTasks[leaderInstanceID] = nil
        var keyIDs: Set<Int> = []
        let consumers = sub2APIBalanceConsumerInstanceIDs(for: dataSourceInstanceID)
        for consumerInstanceID in consumers.isEmpty ? [leaderInstanceID] : consumers {
            guard let consumer = resolveCurrentSub2APIBalanceSlot(for: consumerInstanceID) else { continue }
            keyIDs.insert(consumer.slot.keyID)
            interactionState.setSub2APIBalanceLastResult(result, for: consumer.slot.keyID)
            _ = persistCurrentConfiguration()
            if result.isTokenUnavailable {
                sub2APIBalanceTokenPausedInstances.insert(consumerInstanceID)
                stopSub2APIBalanceTimer(for: consumerInstanceID, preservesNextFire: false)
            }
        }
        syncKeyDisplays(keyIDs: keyIDs)
        if !result.isTokenUnavailable {
            scheduleNextSub2APIBalanceRefresh(for: leaderInstanceID)
        }
    }

    private func resumeSub2APIBalanceRuntime(_ instanceID: RuntimeInstanceID) {
        guard let resolved = resolveCurrentSub2APIBalanceSlot(for: instanceID),
              !sub2APIBalanceTokenPausedInstances.contains(instanceID)
        else { return }
        let interval = TimeInterval(resolved.refreshInterval) * sub2APIRefreshSecondDuration
        switch DeckRefreshResumeDecision.resolve(
            lastSuccessfulRefreshAt: resolved.config.lastSuccessfulRefreshAt,
            hasSnapshot: resolved.config.lastSuccessfulSnapshot != nil,
            interval: interval,
            now: Date()
        ) {
        case .refreshNow:
            fetchSub2APIBalance(for: instanceID)
        case let .wait(remaining):
            let fireAt = sub2APIBalanceNextFireNanoseconds[instanceID]
                ?? nowNanoseconds + UInt64(remaining * 1_000_000_000)
            scheduleSub2APIBalanceRefresh(for: instanceID, fireAt: fireAt)
        }
    }

    private func scheduleNextSub2APIBalanceRefresh(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APIBalanceSlot(for: instanceID),
              !sub2APIBalanceTokenPausedInstances.contains(instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty,
              resolved.refreshInterval >= 5
        else { return }
        if let leader = sharedSub2APIBalanceLeaderInstanceID(for: resolved.dataSourceInstanceID),
           leader != instanceID { return }
        let interval = UInt64(
            TimeInterval(resolved.refreshInterval) * sub2APIRefreshSecondDuration * 1_000_000_000
        )
        scheduleSub2APIBalanceRefresh(for: instanceID, fireAt: nowNanoseconds + interval)
    }

    private func scheduleSub2APIBalanceRefresh(
        for instanceID: RuntimeInstanceID,
        fireAt fireNanoseconds: UInt64
    ) {
        stopSub2APIBalanceTimer(for: instanceID, preservesNextFire: true)
        guard canRunInternalRefresh,
              resolveCurrentSub2APIBalanceSlot(for: instanceID) != nil,
              !sub2APIBalanceTokenPausedInstances.contains(instanceID)
        else { return }
        sub2APIBalanceNextFireNanoseconds[instanceID] = fireNanoseconds
        guard fireNanoseconds > nowNanoseconds else {
            sub2APIBalanceNextFireNanoseconds[instanceID] = nil
            fetchSub2APIBalance(for: instanceID)
            return
        }
        let interval = TimeInterval(fireNanoseconds - nowNanoseconds) / 1_000_000_000
        sub2APIBalanceTimers[instanceID] = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sub2APIBalanceTimers[instanceID] = nil
                self?.sub2APIBalanceNextFireNanoseconds[instanceID] = nil
                self?.fetchSub2APIBalance(for: instanceID)
            }
        }
    }

    private func stopSub2APIBalanceTimer(
        for instanceID: RuntimeInstanceID,
        preservesNextFire: Bool
    ) {
        sub2APIBalanceTimers[instanceID]?.invalidate()
        sub2APIBalanceTimers[instanceID] = nil
        if !preservesNextFire { sub2APIBalanceNextFireNanoseconds[instanceID] = nil }
    }

    private func restartSub2APIBalanceTimerForDataSource(containing keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID),
              let resolved = resolveCurrentSub2APIBalanceSlot(for: instanceID)
        else { return }
        let leader = sharedSub2APIBalanceLeaderInstanceID(for: resolved.dataSourceInstanceID)
            ?? instanceID
        for consumer in sub2APIBalanceConsumerInstanceIDs(for: resolved.dataSourceInstanceID) {
            stopSub2APIBalanceTimer(for: consumer, preservesNextFire: false)
        }
        scheduleNextSub2APIBalanceRefresh(for: leader)
    }

    // MARK: - New API 余额运行时

    /// 每个 New API 余额按键独立请求；请求以 UUID generation 隔离，
    /// 配置变更或手动刷新后到达的 late result 不得覆盖最新状态。
    private func resolveCurrentNewAPIBalanceSlot(
        for instanceID: RuntimeInstanceID
    ) -> (slot: RuntimeSlotID, config: DeckKeyNewAPIBalanceConfiguration)? {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              interactionState.configuration(for: slot.keyID)?.displayMode == .function,
              interactionState.configuration(for: slot.keyID)?.function == .newAPIBalance
        else { return nil }

        return (slot, interactionState.newAPIBalanceConfiguration(for: slot.keyID))
    }

    private func fetchNewAPIBalance(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else { return }
        fetchNewAPIBalance(for: instanceID)
    }

    private func fetchNewAPIBalance(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentNewAPIBalanceSlot(for: instanceID),
              !newAPIBalanceUnauthorizedPausedInstances.contains(instanceID),
              resolved.config.isConfigurationComplete
        else { return }

        stopNewAPIBalanceTimer(for: instanceID, preservesNextFire: false)
        newAPIBalanceFetchTasks[instanceID]?.cancel()
        let requestID = UUID()
        newAPIBalanceRequestIDs[instanceID] = requestID
        let baseURL = resolved.config.normalizedBaseURL
        let apiKey = resolved.config.normalizedAPIKey
        let fetcher = newAPIBalanceFetcher
        newAPIBalanceFetchTasks[instanceID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await fetcher.fetchBalance(baseURL: baseURL, apiKey: apiKey)
            guard !Task.isCancelled,
                  self.newAPIBalanceRequestIDs[instanceID] == requestID,
                  let latest = self.resolveCurrentNewAPIBalanceSlot(for: instanceID),
                  latest.config.normalizedBaseURL == baseURL,
                  latest.config.normalizedAPIKey == apiKey
            else { return }

            let latestKeyID = latest.slot.keyID
            _ = self.interactionState.setNewAPIBalanceLastResult(result, for: latestKeyID)
            _ = self.persistCurrentConfiguration()
            self.newAPIBalanceFetchTasks[instanceID] = nil
            self.newAPIBalanceRequestIDs[instanceID] = nil
            self.syncKeyDisplay(keyID: latestKeyID)
            if result.isCredentialUnavailable {
                self.newAPIBalanceUnauthorizedPausedInstances.insert(instanceID)
            } else {
                self.scheduleNextNewAPIBalanceRefresh(for: instanceID)
            }
        }
    }

    /// 配置（Base URL / API Key）变更后的重启入口；凭据变化会解除未授权暂停。
    private func restartNewAPIBalanceRuntime(for keyID: Int) {
        guard interactionState.configuration(for: keyID)?.function == .newAPIBalance else { return }
        guard let instanceID = ensureRuntimeInstance(for: keyID) else { return }
        newAPIBalanceUnauthorizedPausedInstances.remove(instanceID)
        stopNewAPIBalanceTimer(for: instanceID, preservesNextFire: false)
        newAPIBalanceFetchTasks[instanceID]?.cancel()
        newAPIBalanceFetchTasks[instanceID] = nil
        newAPIBalanceRequestIDs[instanceID] = nil
        fetchNewAPIBalance(for: keyID)
    }

    private func resumeNewAPIBalanceRuntime(_ instanceID: RuntimeInstanceID) {
        guard let resolved = resolveCurrentNewAPIBalanceSlot(for: instanceID),
              !newAPIBalanceUnauthorizedPausedInstances.contains(instanceID),
              resolved.config.isConfigurationComplete
        else { return }
        let interval = TimeInterval(resolved.config.refreshInterval) * sub2APIRefreshSecondDuration
        switch DeckRefreshResumeDecision.resolve(
            lastSuccessfulRefreshAt: resolved.config.lastSuccessfulRefreshAt,
            hasSnapshot: resolved.config.lastSuccessfulSnapshot != nil,
            interval: interval,
            now: Date()
        ) {
        case .refreshNow:
            fetchNewAPIBalance(for: instanceID)
        case let .wait(remaining):
            let fireAt = newAPIBalanceNextFireNanoseconds[instanceID]
                ?? nowNanoseconds + UInt64(remaining * 1_000_000_000)
            scheduleNewAPIBalanceRefresh(for: instanceID, fireAt: fireAt)
        }
    }

    private func scheduleNextNewAPIBalanceRefresh(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentNewAPIBalanceSlot(for: instanceID),
              !newAPIBalanceUnauthorizedPausedInstances.contains(instanceID),
              resolved.config.isConfigurationComplete,
              resolved.config.refreshInterval >= 5
        else { return }
        let interval = UInt64(
            TimeInterval(resolved.config.refreshInterval) * sub2APIRefreshSecondDuration * 1_000_000_000
        )
        scheduleNewAPIBalanceRefresh(for: instanceID, fireAt: nowNanoseconds + interval)
    }

    private func scheduleNewAPIBalanceRefresh(
        for instanceID: RuntimeInstanceID,
        fireAt fireNanoseconds: UInt64
    ) {
        stopNewAPIBalanceTimer(for: instanceID, preservesNextFire: true)
        guard canRunInternalRefresh,
              resolveCurrentNewAPIBalanceSlot(for: instanceID) != nil,
              !newAPIBalanceUnauthorizedPausedInstances.contains(instanceID)
        else { return }
        newAPIBalanceNextFireNanoseconds[instanceID] = fireNanoseconds
        guard fireNanoseconds > nowNanoseconds else {
            newAPIBalanceNextFireNanoseconds[instanceID] = nil
            fetchNewAPIBalance(for: instanceID)
            return
        }
        let interval = TimeInterval(fireNanoseconds - nowNanoseconds) / 1_000_000_000
        newAPIBalanceTimers[instanceID] = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.newAPIBalanceTimers[instanceID] = nil
                self?.newAPIBalanceNextFireNanoseconds[instanceID] = nil
                self?.fetchNewAPIBalance(for: instanceID)
            }
        }
    }

    private func stopNewAPIBalanceTimer(
        for instanceID: RuntimeInstanceID,
        preservesNextFire: Bool
    ) {
        newAPIBalanceTimers[instanceID]?.invalidate()
        newAPIBalanceTimers[instanceID] = nil
        if !preservesNextFire { newAPIBalanceNextFireNanoseconds[instanceID] = nil }
    }

    private func resolveCurrentSub2APIDailyCostSlot(
        for instanceID: RuntimeInstanceID
    ) -> (
        slot: RuntimeSlotID,
        config: DeckKeySub2APIDailyCostConfiguration,
        dataSource: Sub2APIDataSourceConfiguration,
        dataSourceInstanceID: String,
        baseURL: String,
        bearerKey: String,
        refreshInterval: Int,
        timezoneID: String
    )? {
        guard let slot = runtimeSlotsByInstance[instanceID],
              slot.pageID == interactionState.currentPageID,
              interactionState.configuration(for: slot.keyID)?.displayMode == .function,
              interactionState.configuration(for: slot.keyID)?.function == .sub2APIDailyCost,
              let dataSource = interactionState.resolvedSub2APIDataSourceValue(for: slot.keyID)
        else { return nil }

        return (
            slot,
            interactionState.sub2APIDailyCostConfiguration(for: slot.keyID),
            dataSource,
            interactionState.resolvedSub2APIDataSourceInstanceID(for: slot.keyID),
            dataSource.baseURL,
            dataSource.bearerKey,
            dataSource.refreshInterval,
            resolveSub2APIDailyCostTimezoneID(
                interactionState.sub2APIDailyCostConfiguration(for: slot.keyID).timezone
            )
        )
    }

    private func resolveSub2APIDailyCostTimezoneID(
        _ timezone: Sub2APIDailyCostTimezone
    ) -> String {
        timezone == .local ? sub2APILocalTimezoneIDResolver() : timezone.effectiveTimezoneID
    }

    private func sub2APIDailyCostConsumerInstanceIDs(
        for dataSourceInstanceID: String,
        timezoneID: String
    ) -> [RuntimeInstanceID] {
        runtimeInstancesBySlot.compactMap { slot, instanceID in
            guard slot.pageID == interactionState.currentPageID,
                  interactionState.configuration(for: slot.keyID)?.displayMode == .function,
                  interactionState.configuration(for: slot.keyID)?.function == .sub2APIDailyCost,
                  interactionState.resolvedSub2APIDataSourceInstanceID(for: slot.keyID)
                    == dataSourceInstanceID,
                  resolveSub2APIDailyCostTimezoneID(
                    interactionState.sub2APIDailyCostConfiguration(for: slot.keyID).timezone
                  ) == timezoneID
            else { return nil }
            return instanceID
        }
        .sorted { (runtimeSlotsByInstance[$0]?.keyID ?? .max) < (runtimeSlotsByInstance[$1]?.keyID ?? .max) }
    }

    private func sharedSub2APIDailyCostLeaderInstanceID(
        for dataSourceInstanceID: String,
        timezoneID: String
    ) -> RuntimeInstanceID? {
        let consumers = sub2APIDailyCostConsumerInstanceIDs(
            for: dataSourceInstanceID,
            timezoneID: timezoneID
        )
        guard let first = consumers.first else { return nil }
        let isShared = consumers.count > 1
            || resolveCurrentSub2APIDailyCostSlot(for: first)?.config.dataSourceInstanceID != nil
        return isShared ? first : nil
    }

    private func fetchSub2APIDailyCost(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else { return }
        fetchSub2APIDailyCost(for: instanceID)
    }

    private func fetchSub2APIDailyCost(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APIDailyCostSlot(for: instanceID),
              !sub2APIDailyCostTokenPausedInstances.contains(instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty
        else { return }

        let leaderInstanceID = sharedSub2APIDailyCostLeaderInstanceID(
            for: resolved.dataSourceInstanceID,
            timezoneID: resolved.timezoneID
        ) ?? instanceID
        if leaderInstanceID != instanceID {
            fetchSub2APIDailyCost(for: leaderInstanceID)
            return
        }
        guard sub2APIDailyCostFetchTasks[leaderInstanceID] == nil else { return }

        let consumerInstanceIDs = sub2APIDailyCostConsumerInstanceIDs(
            for: resolved.dataSourceInstanceID,
            timezoneID: resolved.timezoneID
        )
        let consumers = consumerInstanceIDs.isEmpty ? [instanceID] : consumerInstanceIDs
        for consumer in consumers {
            stopSub2APIDailyCostTimer(for: consumer, preservesNextFire: false)
            if consumer != leaderInstanceID {
                cancelSub2APIDailyCostFetch(for: consumer)
            }
        }

        let pageID = resolved.slot.pageID
        let dataSourceInstanceID = resolved.dataSourceInstanceID
        let baseURL = resolved.baseURL
        let bearerKey = resolved.bearerKey
        let timezoneID = resolved.timezoneID
        let requestID = UUID()
        let fetcher = sub2APIFetcher
        sub2APIDailyCostRequestIDs[leaderInstanceID] = requestID
        sub2APIDailyCostFetchTasks[leaderInstanceID] = Task { @MainActor [weak self] in
            var effectiveToken = resolved.dataSource.effectiveAccessToken
            var expectedBearerKey = bearerKey
            if effectiveToken.isEmpty {
                let result: Sub2APIDailyCostResult = resolved.dataSource.isInvalidJSON
                    ? .invalidToken : .networkError("认证信息为空")
                self?.finishSub2APIDailyCostFetch(
                    result,
                    leaderInstanceID: leaderInstanceID,
                    pageID: pageID,
                    dataSourceInstanceID: dataSourceInstanceID,
                    timezoneID: timezoneID,
                    baseURL: baseURL,
                    expectedBearerKey: expectedBearerKey,
                    requestID: requestID
                )
                return
            }

            if let authInfo = resolved.dataSource.authInfo, authInfo.isExpiringSoon,
               let refreshed = await self?.refreshSub2APIAuthentication(
                baseURL: baseURL,
                refreshToken: authInfo.refreshToken,
                dataSourceInstanceID: dataSourceInstanceID
               ) {
                effectiveToken = refreshed.accessToken
                if let json = refreshed.jsonString() {
                    self?.interactionState.setSub2APIBearerKey(
                        json,
                        forDataSourceInstanceID: dataSourceInstanceID
                    )
                    expectedBearerKey = json
                    _ = self?.persistCurrentConfiguration()
                }
            }

            let result = await fetcher.fetchDailyCost(
                baseURL: baseURL,
                timezoneID: timezoneID,
                bearerKey: effectiveToken
            )
            guard !Task.isCancelled else { return }
            self?.finishSub2APIDailyCostFetch(
                result,
                leaderInstanceID: leaderInstanceID,
                pageID: pageID,
                dataSourceInstanceID: dataSourceInstanceID,
                timezoneID: timezoneID,
                baseURL: baseURL,
                expectedBearerKey: expectedBearerKey,
                requestID: requestID
            )
        }
    }

    private func cancelSub2APIDailyCostFetch(for instanceID: RuntimeInstanceID) {
        sub2APIDailyCostFetchTasks.removeValue(forKey: instanceID)?.cancel()
        sub2APIDailyCostRequestIDs.removeValue(forKey: instanceID)
    }

    private func finishSub2APIDailyCostFetch(
        _ result: Sub2APIDailyCostResult,
        leaderInstanceID: RuntimeInstanceID,
        pageID: String,
        dataSourceInstanceID: String,
        timezoneID: String,
        baseURL: String,
        expectedBearerKey: String,
        requestID: UUID
    ) {
        guard sub2APIDailyCostRequestIDs[leaderInstanceID] == requestID else { return }
        sub2APIDailyCostRequestIDs[leaderInstanceID] = nil
        sub2APIDailyCostFetchTasks[leaderInstanceID] = nil
        guard let latestLeader = resolveCurrentSub2APIDailyCostSlot(for: leaderInstanceID),
              latestLeader.slot.pageID == pageID,
              latestLeader.dataSourceInstanceID == dataSourceInstanceID,
              latestLeader.baseURL == baseURL,
              latestLeader.bearerKey == expectedBearerKey
        else { return }
        guard latestLeader.timezoneID == timezoneID else {
            var clearedKeyIDs: Set<Int> = []
            let latestConsumers = sub2APIDailyCostConsumerInstanceIDs(
                for: latestLeader.dataSourceInstanceID,
                timezoneID: latestLeader.timezoneID
            )
            for consumerInstanceID in latestConsumers.isEmpty
                ? [leaderInstanceID] : latestConsumers {
                guard let consumer = resolveCurrentSub2APIDailyCostSlot(
                    for: consumerInstanceID
                ),
                      consumer.dataSourceInstanceID == latestLeader.dataSourceInstanceID,
                      consumer.timezoneID == latestLeader.timezoneID
                else { continue }
                if interactionState.clearSub2APIDailyCostRuntimeState(
                    for: consumer.slot.keyID
                ) {
                    clearedKeyIDs.insert(consumer.slot.keyID)
                }
            }
            syncKeyDisplays(keyIDs: clearedKeyIDs)
            fetchSub2APIDailyCost(for: leaderInstanceID)
            return
        }

        var keyIDs: Set<Int> = []
        let consumers = sub2APIDailyCostConsumerInstanceIDs(
            for: dataSourceInstanceID,
            timezoneID: timezoneID
        )
        for consumerInstanceID in consumers.isEmpty ? [leaderInstanceID] : consumers {
            guard let consumer = resolveCurrentSub2APIDailyCostSlot(for: consumerInstanceID) else { continue }
            keyIDs.insert(consumer.slot.keyID)
            interactionState.setSub2APIDailyCostLastResult(result, for: consumer.slot.keyID)
            _ = persistCurrentConfiguration()
            if result.isTokenUnavailable {
                sub2APIDailyCostTokenPausedInstances.insert(consumerInstanceID)
                stopSub2APIDailyCostTimer(for: consumerInstanceID, preservesNextFire: false)
            }
        }
        syncKeyDisplays(keyIDs: keyIDs)
        if !result.isTokenUnavailable {
            scheduleNextSub2APIDailyCostRefresh(for: leaderInstanceID)
        }
    }

    private func resumeSub2APIDailyCostRuntime(_ instanceID: RuntimeInstanceID) {
        guard let resolved = resolveCurrentSub2APIDailyCostSlot(for: instanceID),
              !sub2APIDailyCostTokenPausedInstances.contains(instanceID)
        else { return }
        let interval = TimeInterval(resolved.refreshInterval) * sub2APIRefreshSecondDuration
        switch DeckRefreshResumeDecision.resolve(
            lastSuccessfulRefreshAt: resolved.config.lastSuccessfulRefreshAt,
            hasSnapshot: resolved.config.lastSuccessfulSnapshot != nil,
            interval: interval,
            now: Date()
        ) {
        case .refreshNow:
            fetchSub2APIDailyCost(for: instanceID)
        case let .wait(remaining):
            let fireAt = sub2APIDailyCostNextFireNanoseconds[instanceID]
                ?? nowNanoseconds + UInt64(remaining * 1_000_000_000)
            scheduleSub2APIDailyCostRefresh(for: instanceID, fireAt: fireAt)
        }
    }

    private func scheduleNextSub2APIDailyCostRefresh(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentSub2APIDailyCostSlot(for: instanceID),
              !sub2APIDailyCostTokenPausedInstances.contains(instanceID),
              !resolved.baseURL.isEmpty,
              !resolved.bearerKey.isEmpty,
              resolved.refreshInterval >= 5
        else { return }
        if let leader = sharedSub2APIDailyCostLeaderInstanceID(
            for: resolved.dataSourceInstanceID,
            timezoneID: resolved.timezoneID
        ),
           leader != instanceID { return }
        let interval = UInt64(
            TimeInterval(resolved.refreshInterval) * sub2APIRefreshSecondDuration * 1_000_000_000
        )
        scheduleSub2APIDailyCostRefresh(for: instanceID, fireAt: nowNanoseconds + interval)
    }

    private func scheduleSub2APIDailyCostRefresh(
        for instanceID: RuntimeInstanceID,
        fireAt fireNanoseconds: UInt64
    ) {
        stopSub2APIDailyCostTimer(for: instanceID, preservesNextFire: true)
        guard canRunInternalRefresh,
              resolveCurrentSub2APIDailyCostSlot(for: instanceID) != nil,
              !sub2APIDailyCostTokenPausedInstances.contains(instanceID)
        else { return }
        sub2APIDailyCostNextFireNanoseconds[instanceID] = fireNanoseconds
        guard fireNanoseconds > nowNanoseconds else {
            sub2APIDailyCostNextFireNanoseconds[instanceID] = nil
            fetchSub2APIDailyCost(for: instanceID)
            return
        }
        let interval = TimeInterval(fireNanoseconds - nowNanoseconds) / 1_000_000_000
        sub2APIDailyCostTimers[instanceID] = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sub2APIDailyCostTimers[instanceID] = nil
                self?.sub2APIDailyCostNextFireNanoseconds[instanceID] = nil
                self?.fetchSub2APIDailyCost(for: instanceID)
            }
        }
    }

    private func stopSub2APIDailyCostTimer(
        for instanceID: RuntimeInstanceID,
        preservesNextFire: Bool
    ) {
        sub2APIDailyCostTimers[instanceID]?.invalidate()
        sub2APIDailyCostTimers[instanceID] = nil
        if !preservesNextFire { sub2APIDailyCostNextFireNanoseconds[instanceID] = nil }
    }

    private func restartSub2APIDailyCostTimerForDataSource(containing keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID),
              let resolved = resolveCurrentSub2APIDailyCostSlot(for: instanceID)
        else { return }
        let leader = sharedSub2APIDailyCostLeaderInstanceID(
            for: resolved.dataSourceInstanceID,
            timezoneID: resolved.timezoneID
        )
            ?? instanceID
        for consumer in sub2APIDailyCostConsumerInstanceIDs(
            for: resolved.dataSourceInstanceID,
            timezoneID: resolved.timezoneID
        ) {
            stopSub2APIDailyCostTimer(for: consumer, preservesNextFire: false)
        }
        scheduleNextSub2APIDailyCostRefresh(for: leader)
    }

    private func refreshAssignedSub2APIStatuses() {
        guard canRunInternalRefresh else {
            return
        }

        ensureCurrentPageRuntimeInstances()
        for key in layout.keys {
            switch interactionState.configuration(for: key.id)?.function {
            case .sub2API:
                fetchSub2API(for: key.id)
            case .sub2APIBalance:
                fetchSub2APIBalance(for: key.id)
            case .sub2APIDailyCost:
                fetchSub2APIDailyCost(for: key.id)
            default:
                break
            }
        }
    }

    private func refreshAssignedCodexUsageStatuses() {
        guard canRunInternalRefresh else {
            return
        }

        ensureCurrentPageRuntimeInstances()
        for key in layout.keys
        where interactionState.configuration(for: key.id)?.function.isUsage == true {
            fetchCodexUsage(for: key.id)
        }
    }

    private func currentSub2APIDataSourceSignaturesByKeyID() -> [Int: Sub2APIDataSourceSignature] {
        Dictionary(uniqueKeysWithValues: layout.keys.compactMap { key in
            guard interactionState.configuration(for: key.id)?.function.isSub2APIQuery == true else {
                return nil
            }
            return (
                key.id,
                Sub2APIDataSourceSignature(
                    instanceID: interactionState.resolvedSub2APIDataSourceInstanceID(for: key.id),
                    baseURL: interactionState.resolvedSub2APIBaseURL(for: key.id),
                    bearerKey: interactionState.resolvedSub2APIBearerKey(for: key.id),
                    refreshInterval: interactionState.resolvedSub2APIRefreshInterval(for: key.id)
                )
            )
        })
    }

    private func restartSub2APIRuntimesAfterDataSourceResolutionChange(
        previousSignatures: [Int: Sub2APIDataSourceSignature],
        forcedKeyIDs: Set<Int> = [],
        resumesTokenPausedKeyIDs: Set<Int> = []
    ) {
        let currentSignatures = currentSub2APIDataSourceSignaturesByKeyID()
        let changedKeyIDs = Set(currentSignatures.compactMap { keyID, signature in
            forcedKeyIDs.contains(keyID) || previousSignatures[keyID] != signature
                ? keyID
                : nil
        })
        for keyID in changedKeyIDs {
            let function = interactionState.configuration(for: keyID)?.function
            if function == .sub2API {
                _ = interactionState.clearSub2APIRuntimeState(for: keyID)
            } else if function == .sub2APIBalance {
                _ = interactionState.clearSub2APIBalanceRuntimeState(for: keyID)
            } else {
                _ = interactionState.clearSub2APIDailyCostRuntimeState(for: keyID)
            }
            let previousSignature = previousSignatures[keyID]
            let currentSignature = currentSignatures[keyID]
            if resumesTokenPausedKeyIDs.contains(keyID)
                || previousSignature?.instanceID != currentSignature?.instanceID
                || previousSignature?.bearerKey != currentSignature?.bearerKey {
                if function == .sub2API {
                    resumeSub2APIAfterBearerChange(for: keyID)
                } else if function == .sub2APIBalance,
                          let instanceID = ensureRuntimeInstance(for: keyID) {
                    sub2APIBalanceTokenPausedInstances.remove(instanceID)
                } else if let instanceID = ensureRuntimeInstance(for: keyID) {
                    sub2APIDailyCostTokenPausedInstances.remove(instanceID)
                }
            }
            if let instanceID = ensureRuntimeInstance(for: keyID) {
                stopSub2APITimer(for: instanceID, preservesNextFire: false)
                sub2APIFetchTasks[instanceID]?.cancel()
                sub2APIFetchTasks[instanceID] = nil
                sub2APIGroupListTasks[instanceID]?.cancel()
                sub2APIGroupListTasks[instanceID] = nil
                stopSub2APIGroupListRefresh(for: instanceID, preservesNextFire: false)
                stopSub2APIBalanceTimer(for: instanceID, preservesNextFire: false)
                sub2APIBalanceFetchTasks[instanceID]?.cancel()
                sub2APIBalanceFetchTasks[instanceID] = nil
                stopSub2APIDailyCostTimer(for: instanceID, preservesNextFire: false)
                cancelSub2APIDailyCostFetch(for: instanceID)
            }
            syncKeyDisplay(keyID: keyID)
        }
        for keyID in changedKeyIDs.sorted() {
            if interactionState.configuration(for: keyID)?.function == .sub2API {
                scheduleSub2APIGroupListRefresh(for: keyID)
                if interactionState.sub2APIConfiguration(for: keyID).effectiveTargetGroupID != nil
                    || interactionState.sub2APIConfiguration(for: keyID).poolSelectionMode == .availableConcurrency {
                    fetchSub2API(for: keyID)
                }
            } else if interactionState.configuration(for: keyID)?.function == .sub2APIBalance {
                fetchSub2APIBalance(for: keyID)
            } else {
                fetchSub2APIDailyCost(for: keyID)
            }
        }
    }

    private func startAssignedMihoyoGameTimers() {
        guard canRunInternalRefresh else {
            return
        }

        for key in layout.keys where interactionState.mihoyoGame(for: key.id) != nil {
            startMihoyoGameTimer(for: key.id)
        }
    }

    private func scheduleNextSub2APIRefresh(for instanceID: RuntimeInstanceID) {
        guard let resolved = resolveCurrentSub2APISlot(for: instanceID) else {
            return
        }

        if let leaderInstanceID = sharedSub2APILeaderInstanceID(
            for: resolved.dataSourceInstanceID
        ), leaderInstanceID != instanceID {
            return
        }
        let hasConfiguredConsumer = sub2APIConsumerInstanceIDs(
            for: resolved.dataSourceInstanceID
        ).contains { consumerInstanceID in
            resolveCurrentSub2APISlot(for: consumerInstanceID)?.config.effectiveTargetGroupID != nil
                || resolveCurrentSub2APISlot(for: consumerInstanceID)?.config.poolSelectionMode == .availableConcurrency
        }
        guard canRunInternalRefresh,
              !isSub2APITokenPaused(for: instanceID),
              !resolved.baseURL.isEmpty,
              hasConfiguredConsumer,
              !resolved.bearerKey.isEmpty,
              resolved.refreshInterval >= 5
        else {
            return
        }

        let intervalNanoseconds = UInt64(
            TimeInterval(resolved.refreshInterval)
                * sub2APIRefreshSecondDuration
                * 1_000_000_000
        )
        scheduleSub2APIRefresh(for: instanceID, fireAt: nowNanoseconds + intervalNanoseconds)
    }

    private func scheduleSub2APIRefresh(for instanceID: RuntimeInstanceID, fireAt fireNanoseconds: UInt64) {
        stopSub2APITimer(for: instanceID, preservesNextFire: true)
        guard canRunInternalRefresh,
              resolveCurrentSub2APISlot(for: instanceID) != nil,
              !isSub2APITokenPaused(for: instanceID)
        else {
            return
        }

        sub2APINextFireNanoseconds[instanceID] = fireNanoseconds
        let now = nowNanoseconds
        guard fireNanoseconds > now else {
            sub2APINextFireNanoseconds[instanceID] = nil
            fetchSub2API(for: instanceID)
            return
        }

        let interval = TimeInterval(fireNanoseconds - now) / 1_000_000_000
        sub2APITimers[instanceID] = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sub2APITimers[instanceID] = nil
                self?.sub2APINextFireNanoseconds[instanceID] = nil
                self?.fetchSub2API(for: instanceID)
            }
        }
    }

    private func stopSub2APITimer(for instanceID: RuntimeInstanceID, preservesNextFire: Bool) {
        sub2APITimers[instanceID]?.invalidate()
        sub2APITimers[instanceID] = nil
        if !preservesNextFire {
            sub2APINextFireNanoseconds[instanceID] = nil
        }
    }

    private func restartSub2APITimer(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        guard canRunInternalRefresh,
              !isSub2APITokenPaused(for: instanceID),
              interactionState.sub2APIConfiguration(for: keyID).lastResult != nil
        else {
            return
        }

        scheduleNextSub2APIRefresh(for: instanceID)
    }

    private func restartSub2APITimerForDataSource(containing keyID: Int) {
        guard let selectedInstanceID = ensureRuntimeInstance(for: keyID),
              let resolved = resolveCurrentSub2APISlot(for: selectedInstanceID)
        else {
            return
        }

        let leaderInstanceID = sharedSub2APILeaderInstanceID(
            for: resolved.dataSourceInstanceID
        ) ?? selectedInstanceID
        for consumerInstanceID in sub2APIConsumerInstanceIDs(
            for: resolved.dataSourceInstanceID
        ) {
            stopSub2APITimer(for: consumerInstanceID, preservesNextFire: false)
        }
        guard let leader = resolveCurrentSub2APISlot(for: leaderInstanceID),
              leader.config.lastResult != nil
        else {
            return
        }
        scheduleNextSub2APIRefresh(for: leaderInstanceID)
    }

    private func startMihoyoGameTimer(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        scheduleNextMihoyoGameRefresh(for: instanceID)
    }

    private func scheduleNextMihoyoGameRefresh(for instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              mihoyoSession != nil,
              let resolved = resolveCurrentMihoyoGameSlot(for: instanceID)
        else {
            return
        }

        let intervalNanoseconds = UInt64(
            TimeInterval(resolved.config.refreshIntervalMinutes)
                * mihoyoGameRefreshMinuteDuration
                * 1_000_000_000
        )
        scheduleMihoyoGameRefresh(for: instanceID, fireAt: nowNanoseconds + intervalNanoseconds)
    }

    private func scheduleMihoyoGameRefresh(for instanceID: RuntimeInstanceID, fireAt fireNanoseconds: UInt64) {
        stopMihoyoGameTimer(for: instanceID, preservesNextFire: true)
        guard canRunInternalRefresh,
              mihoyoSession != nil,
              resolveCurrentMihoyoGameSlot(for: instanceID) != nil
        else {
            return
        }

        mihoyoGameNextFireNanoseconds[instanceID] = fireNanoseconds
        let now = nowNanoseconds
        guard fireNanoseconds > now else {
            mihoyoGameNextFireNanoseconds[instanceID] = nil
            fetchMihoyoGameStatus(for: instanceID)
            scheduleNextMihoyoGameRefresh(for: instanceID)
            return
        }

        let interval = TimeInterval(fireNanoseconds - now) / 1_000_000_000
        mihoyoGameTimers[instanceID] = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.mihoyoGameTimers[instanceID] = nil
                self?.mihoyoGameNextFireNanoseconds[instanceID] = nil
                self?.fetchMihoyoGameStatus(for: instanceID)
                self?.scheduleNextMihoyoGameRefresh(for: instanceID)
            }
        }
    }

    private func stopMihoyoGameTimer(for instanceID: RuntimeInstanceID, preservesNextFire: Bool) {
        mihoyoGameTimers[instanceID]?.invalidate()
        mihoyoGameTimers[instanceID] = nil
        if !preservesNextFire {
            mihoyoGameNextFireNanoseconds[instanceID] = nil
        }
    }

    private func restartMihoyoGameTimer(for keyID: Int) {
        guard let instanceID = ensureRuntimeInstance(for: keyID) else {
            return
        }

        stopMihoyoGameTimer(for: instanceID, preservesNextFire: false)
        scheduleNextMihoyoGameRefresh(for: instanceID)
    }

    private func resumeMihoyoGameRuntime(_ instanceID: RuntimeInstanceID) {
        guard canRunInternalRefresh,
              let resolved = resolveCurrentMihoyoGameSlot(for: instanceID)
        else {
            return
        }

        guard mihoyoSession != nil else {
            if interactionState.setMihoyoGameLastResult(.loginRequired, for: resolved.slot.keyID) {
                syncKeyDisplay(keyID: resolved.slot.keyID)
            }
            return
        }

        let interval = TimeInterval(resolved.config.refreshIntervalMinutes) * mihoyoGameRefreshMinuteDuration
        switch DeckRefreshResumeDecision.resolve(
            lastSuccessfulRefreshAt: resolved.config.lastSuccessfulRefreshAt,
            hasSnapshot: resolved.config.lastSuccessfulSnapshot != nil,
            interval: interval,
            now: Date()
        ) {
        case .refreshNow:
            fetchMihoyoGameStatus(for: instanceID)
            scheduleNextMihoyoGameRefresh(for: instanceID)
        case let .wait(remaining):
            let fireAt = mihoyoGameNextFireNanoseconds[instanceID]
                ?? nowNanoseconds + UInt64(remaining * 1_000_000_000)
            scheduleMihoyoGameRefresh(for: instanceID, fireAt: fireAt)
        }
    }

    private func requestBrightnessUpdate(percent: Int) {
        guard case .connected = status else {
            return
        }

        let request = BrightnessUpdateRequest(percent: DeckBrightnessConfiguration.clamped(percent))
        latestBrightnessUpdate = request
        brightnessUpdateRevision += 1

        guard !brightnessUpdateInProgress else {
            return
        }

        startBrightnessCommand(request: request, revision: brightnessUpdateRevision)
    }

    private func startBrightnessCommand(request: BrightnessUpdateRequest, revision: Int) {
        brightnessUpdateInProgress = true
        let syncer = syncer
        deviceCommandQueue.async { [weak self] in
            let result = syncer.setBrightness(percent: request.percent)
            DispatchQueue.main.async { [weak self] in
                self?.finishBrightnessCommand(request: request, revision: revision, result: result)
            }
        }
    }

    private func finishBrightnessCommand(
        request: BrightnessUpdateRequest,
        revision: Int,
        result: H200DeckCommandResult
    ) {
        guard brightnessUpdateInProgress else {
            return
        }

        if brightnessUpdateRevision != revision, let latestBrightnessUpdate {
            startBrightnessCommand(request: latestBrightnessUpdate, revision: brightnessUpdateRevision)
            return
        }

        if case let .failure(error, _) = result {
            brightnessUpdateInProgress = false
            alert = H200ConnectionAlert(syncFailure: error)
            return
        }

        brightnessUpdateInProgress = false
    }

    @discardableResult
    private func persistCurrentConfiguration() -> DeckConfigurationSaveResult {
        updateNightShiftMonitoring()
        return configurationStore.saveInteractionState(interactionState, for: layout)
    }

    private func syncCurrentDisplays() {
        guard case .connected = status, syncSummary != nil else {
            return
        }

        let displays = interactionState.displays(for: layout)
        let generation = deviceCommandGeneration
        let syncer = syncer
        deviceCommandQueue.async { [weak self] in
            let result = syncer.sendStartupPackage(displays: displays)
            DispatchQueue.main.async { [weak self] in
                self?.finishDisplaySync(result, generation: generation)
            }
        }
    }

    private func syncKeyDisplays(keyIDs: Set<Int>) {
        displayRevision += 1
        if syncSummary == nil {
            needsFullDisplaySyncAfterStartup = true
        }
        guard case .connected = status, syncSummary != nil else {
            return
        }

        let displays = layout.keys
            .filter { keyIDs.contains($0.id) }
            .map { interactionState.display(for: $0) }
        guard !displays.isEmpty else {
            return
        }

        let generation = deviceCommandGeneration
        let syncer = syncer
        deviceCommandQueue.async { [weak self] in
            let result = syncer.sendPartialPackage(displays: displays)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.deviceCommandGeneration else {
                    return
                }

                self.finishDisplaySync(result, generation: generation)
            }
        }
    }

    private func syncKeyDisplay(
        keyID: Int,
        completion: ((H200DeckSyncResult) -> Void)? = nil
    ) {
        displayRevision += 1
        if syncSummary == nil {
            needsFullDisplaySyncAfterStartup = true
        }
        guard case .connected = status, syncSummary != nil,
              let key = layout.keys.first(where: { $0.id == keyID })
        else {
            return
        }

        let display = interactionState.display(for: key)
        let generation = deviceCommandGeneration
        let syncer = syncer
        deviceCommandQueue.async { [weak self] in
            let result = syncer.sendPartialPackage(displays: [display])
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.deviceCommandGeneration else {
                    return
                }

                self.finishDisplaySync(result, generation: generation)
                completion?(result)
            }
        }
    }

    private func cancelCurrentPageRuntime() {
        pauseCurrentPageRuntime()
    }

    private func startCurrentPageRuntime() {
        if interactionState.resetDailyReminders() {
            persistCurrentConfiguration()
            syncCurrentDisplays()
        }
        resumeCurrentPageRuntime()
    }

    private func finishDisplaySync(_ result: H200DeckSyncResult, generation: Int) {
        guard generation == deviceCommandGeneration else {
            return
        }

        switch result {
        case let .success(summary):
            syncSummary = summary
        case let .failure(error, _):
            alert = H200ConnectionAlert(syncFailure: error)
        }
    }

    private func cancelAllLongPressTasks() {
        for task in longPressTasks.values {
            task.cancel()
        }

        longPressTasks.removeAll()
        longPressResetKeyIDs.removeAll()
    }

    private func cancelAllMihoyoGameTimers(preservesNextFire: Bool = false) {
        for timer in mihoyoGameTimers.values {
            timer.invalidate()
        }

        mihoyoGameTimers.removeAll()
        if !preservesNextFire {
            mihoyoGameNextFireNanoseconds.removeAll()
        }
    }

    private func cancelAllMihoyoGameFetchTasks() {
        for task in mihoyoGameFetchTasks.values {
            task.cancel()
        }

        mihoyoGameFetchTasks.removeAll()
    }
}

private extension Sub2APICapacityResult {
    var isTokenUnavailable: Bool {
        switch self {
        case .invalidToken, .tokenExpired:
            return true
        case .success, .notFound, .networkError:
            return false
        }
    }
}

private extension Sub2APIGroupListResult {
    var isTokenUnavailable: Bool {
        switch self {
        case .invalidToken, .tokenExpired:
            return true
        case .success, .networkError:
            return false
        }
    }
}

private extension Sub2APIBalanceResult {
    var isTokenUnavailable: Bool {
        switch self {
        case .invalidToken, .tokenExpired:
            return true
        case .success, .networkError:
            return false
        }
    }
}

private extension Sub2APIDailyCostResult {
    var isTokenUnavailable: Bool {
        switch self {
        case .invalidToken, .tokenExpired:
            return true
        case .success, .networkError:
            return false
        }
    }
}

private extension NewAPIBalanceResult {
    var isCredentialUnavailable: Bool {
        switch self {
        case .unauthorized:
            return true
        case .success, .networkError:
            return false
        }
    }
}

enum H200ConnectionStatus: Equatable {
    case checking
    case connected(H200DeviceIdentity)
    case notConnected
    case communicationPortOccupied(HIDReturnCode)
    case occupied(H200DeviceIdentity, HIDReturnCode)
    case permissionDenied(H200DeviceIdentity, HIDReturnCode)
    case openFailed(H200DeviceIdentity, HIDReturnCode)
    case managerOpenFailed(HIDReturnCode)

    init(result: H200DiscoveryResult) {
        switch result {
        case let .connected(device):
            self = .connected(device)
        case .notConnected:
            self = .notConnected
        case let .communicationPortOccupied(code):
            self = .communicationPortOccupied(code)
        case let .occupied(device, code):
            self = .occupied(device, code)
        case let .permissionDenied(device, code):
            self = .permissionDenied(device, code)
        case let .openFailed(device, code):
            self = .openFailed(device, code)
        case let .managerOpenFailed(code):
            self = .managerOpenFailed(code)
        }
    }
}

struct H200ConnectionAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String

    init?(result: H200DiscoveryResult) {
        switch result {
        case .connected:
            return nil
        case .notConnected:
            title = "未检测到 H200"
            message = "请确认 Ulanzi Deck H200 已通过 USB-C 连接并处于开机状态，然后重试。"
        case let .communicationPortOccupied(code):
            title = "H200 通信端口被占用"
            message = "有其他应用正在占用 H200 通信端口。请关闭 Ulanzi Studio 或其他控制软件后重试。返回码：\(code.name)。"
        case let .occupied(device, code):
            title = "H200 通信端口被占用"
            message = "检测到 H200 通信接口 \(device.shortIdentifier)，但有其他应用正在占用 H200 通信端口。请关闭 Ulanzi Studio 或其他控制软件后重试。返回码：\(code.name)。"
        case let .permissionDenied(device, code):
            title = "没有权限访问 H200"
            message = "检测到 H200 通信接口 \(device.shortIdentifier)，但 macOS 拒绝访问。返回码：\(code.name)。"
        case let .openFailed(device, code):
            title = "无法打开 H200"
            message = "检测到 H200 通信接口 \(device.shortIdentifier)，但打开失败。返回码：\(code.name)。"
        case let .managerOpenFailed(code):
            title = "无法扫描 HID 设备"
            message = "macOS HID 管理器初始化失败。返回码：\(code.name)。"
        }
    }

    init(syncFailure: H200DeckSyncFailure) {
        title = syncFailure.alertTitle
        message = syncFailure.alertMessage
    }

    init(title: String, message: String) {
        self.title = title
        self.message = message
    }

    static var disconnected: H200ConnectionAlert {
        H200ConnectionAlert(
            title: "H200 已断开",
            message: "Ulanzi Deck H200 已断开连接。重新连接设备后将自动恢复；也可以点击重试立即重新检测。"
        )
    }
}

extension H200DeviceIdentity {
    var shortIdentifier: String {
        let location = String(format: "0x%08x", locationID)
        let vid = String(format: "0x%04x", vendorID)
        let pid = String(format: "0x%04x", productID)

        if serialNumber.isEmpty {
            return "\(vid):\(pid), location \(location)"
        }

        return "\(vid):\(pid), serial \(serialNumber), location \(location)"
    }
}

extension H200ConnectionModel: BrightnessAdjusting {
    var canAdjustBrightness: Bool {
        if case .connected = status, syncSummary != nil {
            return true
        }

        return false
    }

    func adjustBrightness(to percent: Int) {
        updateBrightnessPercent(percent, persist: false, forceSend: true)
    }
}
