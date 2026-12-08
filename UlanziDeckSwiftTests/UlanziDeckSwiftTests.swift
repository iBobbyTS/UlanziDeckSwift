import AppKit
import Foundation
import Darwin
import Security
import Testing
@testable import UlanziDeckSwift

@Suite(.serialized)
struct UlanziDeckSwiftTests {
    @Test("Sub2API 并发排序稳定且兼容持久化")
    func sub2APIPoolSelectionSortAndPersistence() throws {
        func item(_ id: Int, _ available: Int, _ name: String) -> Sub2APICapacityItem {
            Sub2APICapacityItem(groupID: id, groupName: name, groupPlatform: "", concurrencyUsed: 0, concurrencyMax: available, sessionsUsed: 0, sessionsMax: 0, rpmUsed: 0, rpmMax: 0)
        }
        var configuration = DeckKeySub2APIConfiguration(poolSelectionMode: .availableConcurrency, poolRank: 2)
        configuration.groupListState = .success(items: [item(1, 3, "A"), item(2, 9, "B"), item(3, 3, "C")])
        configuration.isPoolSelectionConfirmed = true
        configuration.poolRank = 1
        #expect(configuration.rankedGroupItem?.groupID == 2)
        configuration.poolRank = 3
        #expect(configuration.rankedGroupItem?.groupID == 3)
        configuration.poolRank = 4
        #expect(configuration.rankedGroupItem == nil)
        #expect(configuration.effectiveTargetGroupID == nil)
        configuration.poolRank = 1
        configuration.groupListState = .idle
        #expect(configuration.effectiveTargetGroupID == nil)
        configuration.groupListState = .success(items: [item(1, 3, "A"), item(2, 9, "B"), item(3, 3, "C")])
        #expect(configuration.displayName == "B")
        let restored = try JSONDecoder().decode(DeckKeySub2APIConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(restored.poolSelectionMode == .availableConcurrency)
        #expect(restored.poolRank == 1)
    }

    @Test("Sub2API 已选号池集合约束排序边界并随配置持久化")
    func sub2APISelectedPoolIDsConstrainRankingAndPersist() throws {
        func item(_ id: Int, _ available: Int, _ name: String) -> Sub2APICapacityItem {
            Sub2APICapacityItem(groupID: id, groupName: name, groupPlatform: "", concurrencyUsed: 0, concurrencyMax: available, sessionsUsed: 0, sessionsMax: 0, rpmUsed: 0, rpmMax: 0)
        }

        // [A(9), B(9), C(3)]，已提交 {A, B}：排名只在交集内生效，并列保持服务端顺序
        var configuration = DeckKeySub2APIConfiguration(
            poolSelectionMode: .availableConcurrency,
            poolRank: 1,
            selectedPoolIDs: [1, 2]
        )
        configuration.groupListState = .success(items: [item(1, 9, "A"), item(2, 9, "B"), item(3, 3, "C")])
        #expect(configuration.rankedPoolItemCount == 2)
        #expect(configuration.rankedGroupItem?.groupID == 1)
        configuration.poolRank = 2
        #expect(configuration.rankedGroupItem?.groupID == 2)
        configuration.poolRank = 3
        #expect(configuration.rankedGroupItem == nil)

        // C 消失后 rank=2 仍指向 B
        configuration.poolRank = 2
        configuration.groupListState = .success(items: [item(1, 9, "A"), item(2, 9, "B")])
        #expect(configuration.rankedGroupItem?.groupID == 2)

        // 缓存含 A/B/C，但本次完整响应仅 A/B 时 rank=3 越界
        #expect(DeckKeySub2APIConfiguration.rankedItem(
            inItems: [item(1, 9, "A"), item(2, 9, "B")],
            selectedPoolIDs: nil,
            rank: 3
        ) == nil)

        // 已提交集合持久化，重启后继续生效
        configuration.poolRank = 1
        let data = try JSONEncoder().encode(configuration)
        var restored = try JSONDecoder().decode(DeckKeySub2APIConfiguration.self, from: data)
        #expect(restored.selectedPoolIDs == [1, 2])
        #expect(restored.rankedPoolItemCount == 0)
        // groupListState 是瞬时态不参与持久化：重启后重新获取列表成功，已提交集合继续约束排名
        restored.groupListState = .success(items: [item(1, 9, "A"), item(2, 9, "B")])
        #expect(restored.rankedGroupItem?.groupID == 1)
        #expect(restored.isPoolSelectionUnlocked == false)

        // 旧配置缺集合字段：nil 按全选兼容
        let legacyJSON = #"{"instanceID":"legacy","baseURL":"","targetGroupID":0,"poolSelectionMode":"availableConcurrency","poolRank":2,"refreshInterval":30,"bearerKey":"","customServiceName":"","customGroupName":""}"#
        var legacy = try JSONDecoder().decode(
            DeckKeySub2APIConfiguration.self,
            from: Data(legacyJSON.utf8)
        )
        #expect(legacy.selectedPoolIDs == nil)
        #expect(legacy.isPoolSelectionConfirmed == false)
        legacy.groupListState = .success(items: [item(1, 9, "A"), item(2, 9, "B"), item(3, 3, "C")])
        #expect(legacy.rankedPoolItemCount == 3)
        #expect(legacy.rankedGroupItem?.groupID == 2)
    }

    @MainActor
    @Test func sub2APIGroupListStateMergesSelectionAndRetainsLastSuccessOnFailure() {
        let itemA = Self.sub2APICapacityItem(groupID: 1, groupName: "A", availableConcurrency: 9)
        let itemB = Self.sub2APICapacityItem(groupID: 2, groupName: "B", availableConcurrency: 9)
        let itemC = Self.sub2APICapacityItem(groupID: 3, groupName: "C", availableConcurrency: 3)
        let itemD = Self.sub2APICapacityItem(groupID: 4, groupName: "D", availableConcurrency: 5)

        var state = DeckGridInteractionState(layout: .h200Prototype)
        let assigned = state.assign(.sub2API, to: 3)
        #expect(assigned)
        let modeChanged = state.setSub2APIPoolSelectionMode(.availableConcurrency, for: 3)
        #expect(modeChanged)
        // 空集合没有合法提交入口
        let emptySelectionApplied = state.setSub2APISelectedPoolIDs([], for: 3)
        #expect(emptySelectionApplied == false)

        // 手动获取成功解锁选择按钮，但草稿全选不会自动提交，nil 保持全选兼容
        let manualSuccessApplied = state.setSub2APIGroupListState(
            .success(items: [itemA, itemB, itemC]),
            for: 3,
            manualFetchUnlocked: true
        )
        #expect(manualSuccessApplied)
        var configuration = state.sub2APIConfiguration(for: 3)
        #expect(configuration.isPoolSelectionUnlocked == true)
        #expect(configuration.selectedPoolIDs == nil)
        #expect(configuration.rankedPoolItemCount == 3)

        // 确定：提交 {A, B}
        let selectionCommitted = state.setSub2APISelectedPoolIDs([1, 2], for: 3)
        #expect(selectionCommitted)

        // 刷新成功返回 [A, B, D]：保留仍存在的已选号池，新号池 D 默认不选
        let refreshApplied = state.setSub2APIGroupListState(.success(items: [itemA, itemB, itemD]), for: 3)
        #expect(refreshApplied)
        configuration = state.sub2APIConfiguration(for: 3)
        #expect(configuration.selectedPoolIDs == [1, 2])
        #expect(configuration.rankedPoolItemCount == 2)

        // 刷新失败：保留上一次成功列表与已提交选择；自动结果不改变解锁资格
        let autoFailureApplied = state.setSub2APIGroupListState(.networkError("请求超时"), for: 3)
        #expect(autoFailureApplied)
        configuration = state.sub2APIConfiguration(for: 3)
        #expect(configuration.groupListState == .networkError("请求超时"))
        #expect(configuration.effectiveGroupListItems == [itemA, itemB, itemD])
        #expect(configuration.selectedPoolIDs == [1, 2])
        #expect(configuration.rankedGroupItem?.groupID == 1)
        #expect(configuration.isPoolSelectionUnlocked == true)

        // 手动获取失败：选择按钮重新禁用，直到再次成功
        let manualFailureApplied = state.setSub2APIGroupListState(
            .networkError("仍然超时"),
            for: 3,
            manualFetchUnlocked: false
        )
        #expect(manualFailureApplied)
        #expect(state.sub2APIConfiguration(for: 3).isPoolSelectionUnlocked == false)

        // 已选号池全部从服务器消失：交集为空，排名不再有目标
        let vanishApplied = state.setSub2APIGroupListState(.success(items: [itemD]), for: 3)
        #expect(vanishApplied)
        configuration = state.sub2APIConfiguration(for: 3)
        #expect(configuration.selectedPoolIDs == [])
        #expect(configuration.rankedPoolItemCount == 0)
        #expect(configuration.rankedGroupItem == nil)
    }

    @Test("Shell 命令配置分别保存 shell 和命令，并为空 shell 使用 zsh")
    func shellCommandConfigurationNormalizesShell() throws {
        let configuration = DeckKeyShellCommandConfiguration(shell: "  ", command: "  echo hello  ")
        #expect(configuration.normalizedShell == "zsh")
        #expect(configuration.normalizedCommand == "echo hello")

        let restored = try JSONDecoder().decode(
            DeckKeyShellCommandConfiguration.self,
            from: JSONEncoder().encode(configuration)
        )
        #expect(restored == configuration)
    }

    @Test("Shell 命令功能可分配到 H200 按键")
    func shellCommandFunctionIsAssignable() {
        #expect(DeckKeyFunction.assignableCases.contains(.shellCommand))
        #expect(DeckKeyFunction.shellCommand.pressRuntimeAction == .shellCommand)
    }

    @Test("New API 图表纵轴固定为 0% 到 100%")
    func newAPIChartScaleIsFixed() {
        #expect(NewAPIAvailabilityChartScale.minimum == 0)
        #expect(NewAPIAvailabilityChartScale.maximum == 100)
        #expect(NewAPIAvailabilityChartScale.normalized(-10) == 0)
        #expect(NewAPIAvailabilityChartScale.normalized(50) == 0.5)
        #expect(NewAPIAvailabilityChartScale.normalized(120) == 1)
    }

    @Test("右侧功能选择列覆盖所有可分配功能")
    func functionSidebarCoversEveryAssignableFunction() {
        let sidebarFunctions = ContentView.functionSections.flatMap(\.functions)

        #expect(Set(sidebarFunctions) == Set(DeckKeyFunction.assignableCases))
        #expect(sidebarFunctions.count == Set(sidebarFunctions).count)
    }

    @Test("Codex 与 Zcode 在右侧提供两个独立额度功能")
    func usageFunctionsHaveIndependentSidebarEntries() {
        let websiteFunctions = ContentView.functionSections
            .first { $0.title == "网站" }?
            .functions

        #expect(websiteFunctions?.contains(.codexUsage) == true)
        #expect(websiteFunctions?.contains(.zcodeUsage) == true)
        #expect(websiteFunctions?.contains(.antigravityUsage) == true)
        #expect(DeckKeyFunction.codexUsage.title == "Codex 剩余额度")
        #expect(DeckKeyFunction.zcodeUsage.title == "Zcode 剩余额度")
        #expect(DeckKeyFunction.antigravityUsage.title == "Antigravity 剩余额度")
        #expect(DeckKeyFunction.codexUsage.usageDataSource == .codex)
        #expect(DeckKeyFunction.zcodeUsage.usageDataSource == .zcode)
        #expect(DeckKeyFunction.antigravityUsage.usageDataSource == .antigravity)
        #expect(DeckKeyFunction.zcodeUsage.pressRuntimeAction == .refreshCodexUsage)
        #expect(DeckKeyFunction.zcodeUsage.scheduledRuntime == .codexUsage)
        #expect(DeckKeyFunction.antigravityUsage.pressRuntimeAction == .refreshCodexUsage)
        #expect(DeckKeyFunction.antigravityUsage.scheduledRuntime == .codexUsage)
    }

    @Test("Sub2API 功能独立显示在 Sub2API 卡片")
    func sub2APIFunctionsHaveDedicatedSidebarSection() {
        let section = ContentView.functionSections.first { $0.title == "Sub2API" }
        let websiteFunctions = ContentView.functionSections
            .first { $0.title == "网站" }
            .map(\.functions)

        #expect(section?.functions == [.sub2API, .sub2APIBalance, .sub2APIDailyCost])
        #expect(websiteFunctions != nil)
        #expect(websiteFunctions?.contains(where: \.isSub2APIQuery) == false)
    }

    @Test("New API 模型可用率响应解析分组和折线数据")
    func newAPIModelAvailabilityResponseDecodesGroupsAndSeries() throws {
        let data = #"{"data":{"model_name":"gpt-5.6-sol","groups":[{"group":"GM","success_rate":99.29577464788733,"series":[{"ts":1786924800,"success_rate":100}]}]},"success":true}"#.data(using: .utf8)!

        let response = try JSONDecoder().decode(NewAPIModelAvailabilityResponse.self, from: data)

        #expect(response.success == true)
        #expect(response.data?.modelName == "gpt-5.6-sol")
        #expect(response.data?.groups.map(\.group) == ["GM"])
        #expect(response.data?.groups.first?.successRate == 99.29577464788733)
        #expect(response.data?.groups.first?.series.first?.timestamp == 1786924800)
        #expect(response.data?.groups.first?.series.first?.successRate == 100)
    }

    @Test("New API 卡片包含模型可用率与余额查询")
    func newAPISidebarSectionContainsModelAvailabilityAndBalance() {
        let section = ContentView.functionSections.first { $0.title == "New API" }
        #expect(section?.functions == [.newAPIModelAvailability, .newAPIBalance])
    }

    @Test("New API 模型可用率 URL 固定请求 24 小时且编码模型名")
    func newAPIModelAvailabilityURLUsesFixedHours() throws {
        let url = try NewAPIBaseURL("https://api.mooko.ai").modelAvailabilityURL(modelName: "gpt 5.6/sol")
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        #expect(url.absoluteString == "https://api.mooko.ai/api/perf-metrics?model=gpt%205.6/sol&hours=24")
        #expect(components?.queryItems?.first(where: { $0.name == "hours" })?.value == "24")
        #expect(components?.queryItems?.first(where: { $0.name == "model" })?.value == "gpt 5.6/sol")
    }

    @Test("New API 配置无认证字段且选择分组后完成")
    func newAPIModelAvailabilityConfigurationCompletesWithBaseModelAndGroup() throws {
        var configuration = DeckKeyNewAPIModelAvailabilityConfiguration(
            baseURL: "https://api.mooko.ai",
            modelName: "gpt-5.6-sol"
        )

        #expect(!configuration.isConfigurationComplete)
        configuration.selectedGroup = "GM"
        #expect(configuration.isConfigurationComplete)

        let encoded = try JSONEncoder().encode(configuration)
        let payload = try #require(String(data: encoded, encoding: .utf8))
        #expect(!payload.contains("bearer"))
        #expect(!payload.contains("credential"))
        #expect(!payload.contains("dataSource"))
    }

    @Test("New API 聚合 Bin 只包含三种服务端粒度")
    func newAPIAggregationBinsHaveFixedDurationsAndTitles() {
        #expect(NewAPIAggregationBin.allCases == [.minute, .fiveMinutes, .hour])
        #expect(NewAPIAggregationBin.allCases.map(\.seconds) == [60, 300, 3_600])
        #expect(NewAPIAggregationBin.allCases.map(\.title) == ["1 分钟", "5 分钟", "1 小时"])
    }

    @Test("New API 聚合 Bin 默认一小时并以新字段往返")
    func newAPIAggregationBinDefaultsAndRoundTripsWithoutLegacyInterval() throws {
        #expect(DeckKeyNewAPIModelAvailabilityConfiguration().aggregationBin == .hour)

        let configuration = DeckKeyNewAPIModelAvailabilityConfiguration(
            baseURL: "https://api.example.com",
            aggregationBin: .fiveMinutes,
            modelName: "gpt-5.6-sol",
            selectedGroup: "pool-a"
        )
        let encoded = try JSONEncoder().encode(configuration)
        let payload = try #require(String(data: encoded, encoding: .utf8))
        let restored = try JSONDecoder().decode(
            DeckKeyNewAPIModelAvailabilityConfiguration.self,
            from: encoded
        )

        #expect(restored.aggregationBin == .fiveMinutes)
        #expect(payload.contains(#""aggregationBin":"5min""#))
        #expect(!payload.contains("refreshInterval"))
    }

    // MARK: - New API 余额

    @Test("New API 余额 billing 端点 URL 位于 v1/dashboard/billing 下")
    func newAPIBalanceURLsAppendBillingPaths() throws {
        let base = try NewAPIBaseURL("https://api.mooko.ai")

        #expect(base.billingSubscriptionURL.absoluteString == "https://api.mooko.ai/v1/dashboard/billing/subscription")
        #expect(base.billingUsageURL.absoluteString == "https://api.mooko.ai/v1/dashboard/billing/usage")
    }

    @Test("New API 余额请求两个 billing 端点并按 hard_limit_usd - total_usage / 100 归一化")
    func newAPIBalanceFetcherComputesRemainingFromBothBillingEndpoints() async throws {
        let subscriptionURL = try #require(URL(string: "https://api.example.com/v1/dashboard/billing/subscription"))
        let usageURL = try #require(URL(string: "https://api.example.com/v1/dashboard/billing/usage"))
        WebPageMetadataURLProtocol.setStubs([
            subscriptionURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"hard_limit_usd":10}"#.utf8)
            ),
            usageURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"total_usage":125}"#.utf8)
            ),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = NewAPIBalanceFetcher(urlSession: URLSession(configuration: configuration))

        let result = await fetcher.fetchBalance(baseURL: "api.example.com", apiKey: "sk-test")

        #expect(result == .success(remaining: 8.75))
        let requestedURLs = WebPageMetadataURLProtocol.receivedRequests.compactMap(\.url?.absoluteString)
        #expect(requestedURLs.contains("https://api.example.com/v1/dashboard/billing/subscription"))
        #expect(requestedURLs.contains("https://api.example.com/v1/dashboard/billing/usage"))
        #expect(WebPageMetadataURLProtocol.receivedRequests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test"
        })
    }

    @Test("New API 余额任一端点失败或字段无效时不产出快照")
    func newAPIBalanceFetcherFailsAtomicallyWhenEitherEndpointFails() async throws {
        let validSubscription = try #require(URL(string: "https://ok.example.com/v1/dashboard/billing/subscription"))
        let validUsage = try #require(URL(string: "https://ok.example.com/v1/dashboard/billing/usage"))
        let usageHTTPError = try #require(URL(string: "https://usage-error.example.com/v1/dashboard/billing/usage"))
        let missingField = try #require(URL(string: "https://missing.example.com/v1/dashboard/billing/usage"))
        let boolField = try #require(URL(string: "https://boolean.example.com/v1/dashboard/billing/subscription"))
        let nonFiniteField = try #require(URL(string: "https://nonfinite.example.com/v1/dashboard/billing/usage"))
        let unauthorized = try #require(URL(string: "https://unauthorized.example.com/v1/dashboard/billing/subscription"))
        WebPageMetadataURLProtocol.setStubs([
            validSubscription: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"hard_limit_usd":10}"#.utf8)
            ),
            validUsage: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"total_usage":125}"#.utf8)
            ),
            usageHTTPError: .init(
                statusCode: 500,
                mimeType: "application/json",
                data: Data()
            ),
            missingField: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"other":1}"#.utf8)
            ),
            boolField: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"hard_limit_usd":true}"#.utf8)
            ),
            nonFiniteField: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"total_usage":1e999}"#.utf8)
            ),
            unauthorized: .init(
                statusCode: 401,
                mimeType: "application/json",
                data: Data()
            ),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = NewAPIBalanceFetcher(urlSession: URLSession(configuration: configuration))

        let success = await fetcher.fetchBalance(baseURL: "ok.example.com", apiKey: "sk-test")
        let usageFailed = await fetcher.fetchBalance(baseURL: "usage-error.example.com", apiKey: "sk-test")
        let missingFailed = await fetcher.fetchBalance(baseURL: "missing.example.com", apiKey: "sk-test")
        let boolFailed = await fetcher.fetchBalance(baseURL: "boolean.example.com", apiKey: "sk-test")
        let nonFiniteFailed = await fetcher.fetchBalance(baseURL: "nonfinite.example.com", apiKey: "sk-test")
        let unauthorizedResult = await fetcher.fetchBalance(baseURL: "unauthorized.example.com", apiKey: "sk-test")
        let invalidBase = await fetcher.fetchBalance(baseURL: "http://insecure.example.com", apiKey: "sk-test")

        #expect(success == .success(remaining: 8.75))
        guard case .networkError = usageFailed else {
            Issue.record("usage HTTP 错误应返回 networkError，实际 \(usageFailed)")
            return
        }
        guard case .networkError = missingFailed else {
            Issue.record("缺失字段应返回 networkError，实际 \(missingFailed)")
            return
        }
        guard case .networkError = boolFailed else {
            Issue.record("布尔字段应返回 networkError，实际 \(boolFailed)")
            return
        }
        guard case .networkError = nonFiniteFailed else {
            Issue.record("非有限数值应返回 networkError，实际 \(nonFiniteFailed)")
            return
        }
        #expect(unauthorizedResult == .unauthorized)
        guard case .networkError = invalidBase else {
            Issue.record("无效 Base URL 应返回 networkError，实际 \(invalidBase)")
            return
        }
        #expect(!WebPageMetadataURLProtocol.receivedRequests.contains {
            $0.url?.host == "insecure.example.com"
        })
    }

    @Test("New API 余额显示格式沿用 Sub2API：整数 0 位，其他 2 位，负值不 clamp")
    func newAPIBalanceResultDisplayValueMatchesSub2APIFormatting() {
        #expect(NewAPIBalanceResult.success(remaining: 8.75).displayValue == "8.75")
        #expect(NewAPIBalanceResult.success(remaining: 8.756).displayValue == "8.76")
        #expect(NewAPIBalanceResult.success(remaining: -2.5).displayValue == "-2.50")
        #expect(NewAPIBalanceResult.success(remaining: 12).displayValue == "12")
        #expect(NewAPIBalanceResult.unauthorized.displayValue == nil)
        #expect(NewAPIBalanceResult.networkError("离线").displayValue == nil)
    }

    @Test("New API 余额配置 Codable 不输出也不接受 API Key 明文且快照可往返")
    func newAPIBalanceConfigurationEncodesWithoutPlaintextAPIKey() throws {
        var configuration = DeckKeyNewAPIBalanceConfiguration(
            baseURL: "https://api.example.com",
            apiKey: "sk-secret"
        )
        #expect(configuration.isConfigurationComplete)
        configuration.unit = "$"
        configuration.refreshInterval = 60

        let encoded = try JSONEncoder().encode(configuration)
        let payload = try #require(String(data: encoded, encoding: .utf8))
        #expect(!payload.contains("apiKey"))
        #expect(!payload.contains("sk-secret"))
        #expect(payload.contains("credentialID"))

        let restored = try JSONDecoder().decode(DeckKeyNewAPIBalanceConfiguration.self, from: encoded)
        #expect(restored.apiKey.isEmpty)
        #expect(restored.baseURL == "https://api.example.com")
        #expect(restored.unit == "$")
        #expect(restored.refreshInterval == 60)
        #expect(restored.credentialID == configuration.credentialID)

        // 正常 Codable 不接受注入的明文：payload 携带 apiKey 时解码后也不得保留。
        let legacyPayload = Data(#"{"instanceID":"legacy","baseURL":"https://api.example.com","apiKey":"sk-legacy"}"#.utf8)
        let legacy = try JSONDecoder().decode(DeckKeyNewAPIBalanceConfiguration.self, from: legacyPayload)
        #expect(legacy.apiKey.isEmpty)
        #expect(legacy.credentialID == nil)
        #expect(legacy.instanceID == "legacy")
        #expect(legacy.refreshInterval == 30)

        let snapshotPayload = try JSONEncoder().encode(DeckKeyNewAPIBalanceConfiguration(
            baseURL: "https://api.example.com",
            lastResult: .success(remaining: 8.75),
            lastSuccessfulSnapshot: .success(remaining: 8.75)
        ))
        let withSnapshot = try JSONDecoder().decode(DeckKeyNewAPIBalanceConfiguration.self, from: snapshotPayload)
        #expect(withSnapshot.lastResult == .success(remaining: 8.75))
        #expect(withSnapshot.lastSuccessfulSnapshot == .success(remaining: 8.75))

        let failureSnapshotPayload = try JSONEncoder().encode(DeckKeyNewAPIBalanceConfiguration(
            baseURL: "https://api.example.com",
            lastSuccessfulSnapshot: .networkError("离线")
        ))
        let failureSnapshot = try JSONDecoder().decode(DeckKeyNewAPIBalanceConfiguration.self, from: failureSnapshotPayload)
        #expect(failureSnapshot.lastSuccessfulSnapshot == nil)
        #expect(failureSnapshot.lastResult == nil)
    }

    @Test("New API 余额服务名回退到 Base URL 主机名")
    func newAPIBalanceServiceDisplayNameFallsBackToBaseURLHost() throws {
        var configuration = DeckKeyNewAPIBalanceConfiguration(baseURL: "https://api.mooko.ai")
        #expect(configuration.serviceDisplayName == "api.mooko.ai")

        configuration.customServiceName = "  主站  "
        #expect(configuration.serviceDisplayName == "主站")

        var empty = DeckKeyNewAPIBalanceConfiguration()
        #expect(empty.serviceDisplayName == "New API")
        #expect(empty.isConfigurationComplete == false)

        empty.baseURL = "api.mooko.ai"
        #expect(empty.isConfigurationComplete == false)
        empty.apiKey = "sk-test"
        #expect(empty.isConfigurationComplete == true)
    }

    @Test("New API 余额按键主值拼接单位且副标题为服务名加余额")
    func newAPIBalanceDisplayShowsUnitAndRemaining() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIBalance, to: 3)
        state.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        state.setNewAPIBalanceServiceName("主站", for: 3)
        state.setNewAPIBalanceUnit("$", for: 3)
        state.setNewAPIBalanceLastResult(.success(remaining: 8.756), for: 3)

        let display = try #require(state.displays(for: .h200Prototype).first(where: { $0.id == 3 }))
        #expect(display.sub2APIButtonContent?.serviceName == "主站")
        #expect(display.sub2APIButtonContent?.groupName == "余额")
        #expect(display.sub2APIButtonContent?.availableConcurrencyText == "$8.76")
        #expect(display.subtitle == "主站 余额")

        state.setNewAPIBalanceLastResult(.networkError("离线"), for: 3)
        let failedDisplay = try #require(state.displays(for: .h200Prototype).first(where: { $0.id == 3 }))
        #expect(failedDisplay.sub2APIButtonContent?.availableConcurrencyText == "失败")
        #expect(failedDisplay.subtitle == "主站 余额")
    }

    @Test("New API 切换聚合 Bin 清除旧粒度快照")
    func changingNewAPIAggregationBinClearsRuntimeSnapshot() {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIModelAvailability, to: 3)
        let result = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(
                group: "A",
                successRate: 88,
                series: [NewAPIModelAvailabilitySeriesPoint(timestamp: 3_600, successRate: 88)]
            )]
        ))
        state.setNewAPILastResult(result, for: 3)

        let didChange = state.setNewAPIAggregationBin(.minute, for: 3)
        #expect(didChange)
        let changed = state.newAPIModelAvailabilityConfiguration(for: 3)
        #expect(changed.aggregationBin == .minute)
        #expect(changed.lastResult == nil)
        #expect(changed.lastSuccessfulSnapshot == nil)
        #expect(changed.lastSuccessfulRefreshAt == nil)
    }

    @Test("New API 三种聚合 Bin 都按 Unix 桶起点后五秒恢复")
    func newAPIAggregationBinResumeUsesUnixBoundaries() {
        let cases: [(NewAPIAggregationBin, TimeInterval)] = [
            (.minute, 3_664),
            (.fiveMinutes, 3_304),
            (.hour, 7_204),
        ]

        for (aggregationBin, timestamp) in cases {
            #expect(
                NewAPIAggregationRefreshDecision.resume(
                    aggregationBin: aggregationBin,
                    latestSeriesTimestamp: nil,
                    now: Date(timeIntervalSince1970: timestamp)
                ) == .wait(1)
            )
            #expect(
                NewAPIAggregationRefreshDecision.resume(
                    aggregationBin: aggregationBin,
                    latestSeriesTimestamp: nil,
                    now: Date(timeIntervalSince1970: timestamp + 1)
                ) == .refreshNow
            )
        }
    }

    @Test("New API 当前桶精确命中后等待下一桶")
    func newAPICurrentBucketHitStopsPollingUntilNextRelease() {
        let twelveOhOneTen = Date(timeIntervalSince1970: 43_270)

        #expect(
            NewAPIAggregationRefreshDecision.afterRequest(
                aggregationBin: .minute,
                latestSeriesTimestamp: 43_260,
                now: twelveOhOneTen
            ) == .wait(55)
        )
        #expect(
            NewAPIAggregationRefreshDecision.afterRequest(
                aggregationBin: .minute,
                latestSeriesTimestamp: 43_261,
                now: twelveOhOneTen
            ) == .wait(5)
        )
    }

    @Test("New API 到桶判定只读取所选分组的最后一个序列时间戳")
    func newAPILatestTimestampUsesSelectedGroupSeriesTail() {
        let result = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [
                NewAPIModelAvailabilityGroup(
                    group: "A",
                    successRate: 99,
                    series: [
                        NewAPIModelAvailabilitySeriesPoint(timestamp: 43_200, successRate: 90),
                        NewAPIModelAvailabilitySeriesPoint(timestamp: 43_260, successRate: 100),
                    ]
                ),
                NewAPIModelAvailabilityGroup(
                    group: "B",
                    successRate: 100,
                    series: [NewAPIModelAvailabilitySeriesPoint(timestamp: 43_320, successRate: 100)]
                ),
            ]
        ))
        let configuration = DeckKeyNewAPIModelAvailabilityConfiguration(
            selectedGroup: "A",
            lastResult: result
        )

        #expect(configuration.latestSelectedGroupSeriesTimestamp == 43_260)
    }

    @Test("New API 跨桶时放弃旧桶并等待新桶发布点")
    func newAPIMissingBucketDoesNotQueueAcrossMinuteBoundary() {
        let twelveOhOneFiftyEight = Date(timeIntervalSince1970: 43_318)
        #expect(
            NewAPIAggregationRefreshDecision.afterRequest(
                aggregationBin: .minute,
                latestSeriesTimestamp: 43_260,
                now: twelveOhOneFiftyEight
            ) == .wait(7)
        )

        let twelveOhTwoOhFive = Date(timeIntervalSince1970: 43_325)
        #expect(
            NewAPIAggregationRefreshDecision.resume(
                aggregationBin: .minute,
                latestSeriesTimestamp: 43_260,
                now: twelveOhTwoOhFive
            ) == .refreshNow
        )
    }

    @MainActor
    @Test func newAPIStaleResultDoesNotReviveClearedCard() async throws {
        let result = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 88, series: [])]
        ))
        let fetcher = FakeNewAPIFetcher(results: [result], fetchDelayNanoseconds: 80_000_000)
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIModelAvailability, to: 3)
        loadedState.setNewAPIBaseURL("https://api.example.com", for: 3)
        loadedState.setNewAPIModelName("gpt-5.6-sol", for: 3)
        loadedState.setNewAPISelectedGroup("A", for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { fetcher.requests.count == 1 }
        model.clearKeyFunction(keyID: 3)
        try await Task.sleep(nanoseconds: 160_000_000)

        #expect(model.interactionState.configuration(for: 3)?.function == DeckKeyFunction.none)
        #expect(fetcher.requests.count == 1)
    }

    @MainActor
    @Test func changingNewAPIAggregationBinCancelsOldRequestAndRestartsRuntime() async throws {
        let oldResult = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 10, series: [])]
        ))
        let newResult = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 90, series: [])]
        ))
        let fetcher = FakeNewAPIFetcher(
            results: [oldResult, newResult],
            fetchDelayNanoseconds: 300_000_000
        )
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIModelAvailability, to: 3)
        loadedState.setNewAPIBaseURL("https://api.example.com", for: 3)
        loadedState.setNewAPIModelName("gpt-5.6-sol", for: 3)
        loadedState.setNewAPISelectedGroup("A", for: 3)
        let currentHour = Int(Date().timeIntervalSince1970 / 3_600) * 3_600
        loadedState.setNewAPILastResult(
            .success(data: NewAPIModelAvailabilityData(
                modelName: "gpt-5.6-sol",
                groups: [NewAPIModelAvailabilityGroup(
                    group: "A",
                    successRate: 100,
                    series: [NewAPIModelAvailabilitySeriesPoint(timestamp: currentHour, successRate: 100)]
                )]
            )),
            for: 3
        )
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        #expect(fetcher.requests.isEmpty)
        let initialDisplay = syncer.sentDisplays.last?
            .first(where: { $0.id == 3 })
        #expect(initialDisplay?.newAPIModelAvailabilityButtonContent != nil)
        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Self.waitUntil { fetcher.requests.count == 1 }
        let partialDisplayCountBeforeChange = syncer.partialDisplays.count
        model.selectKey(keyID: 3)
        model.setSelectedNewAPIAggregationBin(.minute)
        try await Self.waitUntil {
            syncer.partialDisplays.count > partialDisplayCountBeforeChange
                && model.interactionState
                    .newAPIModelAvailabilityConfiguration(for: 3).lastResult == nil
                && fetcher.requests.count == 2
        }
        let clearedDisplay = syncer.partialDisplays.last?
            .first(where: { $0.id == 3 })
        #expect(clearedDisplay?.newAPIModelAvailabilityButtonContent == nil)
        #expect(fetcher.requests.count == 2)

        try await Self.waitUntil {
            model.interactionState.newAPIModelAvailabilityConfiguration(for: 3).lastResult == newResult
        }

        #expect(fetcher.requests.count == 2)
        #expect(model.interactionState.newAPIModelAvailabilityConfiguration(for: 3).aggregationBin == .minute)
    }

    @MainActor
    @Test func swappingNewAPICardsMigratesPendingResultsWithoutImmediateRetry() async throws {
        let first = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 81, series: [])]
        ))
        let second = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "B", successRate: 62, series: [])]
        ))
        let fetcher = FakeNewAPIFetcher(
            resultsByModelName: ["model-a": first, "model-b": second],
            fetchDelayNanoseconds: 80_000_000
        )
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIModelAvailability, to: 3)
        loadedState.setNewAPIBaseURL("https://api.example.com", for: 3)
        loadedState.setNewAPIModelName("model-a", for: 3)
        loadedState.setNewAPISelectedGroup("A", for: 3)
        loadedState.assign(.newAPIModelAvailability, to: 4)
        loadedState.setNewAPIBaseURL("https://api.example.com", for: 4)
        loadedState.setNewAPIModelName("model-b", for: 4)
        loadedState.setNewAPISelectedGroup("B", for: 4)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { fetcher.requests.count == 2 }
        model.swapSquareKeyConfigurations(sourceKeyID: 3, targetKeyID: 4)
        #expect(fetcher.requests.count == 2)
        try await Self.waitUntil {
            model.interactionState.newAPIModelAvailabilityConfiguration(for: 3).lastResult == second
                && model.interactionState.newAPIModelAvailabilityConfiguration(for: 4).lastResult == first
        }
        #expect(fetcher.requests.count == 2)
    }

    @Test func clearingNewAPIRuntimeStateClearsSnapshotAndFreshness() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIModelAvailability, to: 3)
        let result = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 88, series: [])]
        ))
        state.setNewAPILastResult(result, for: 3)
        #expect(state.newAPIModelAvailabilityConfiguration(for: 3).lastSuccessfulSnapshot != nil)
        #expect(state.newAPIModelAvailabilityConfiguration(for: 3).lastSuccessfulRefreshAt != nil)

        let didClear = state.clearNewAPIRuntimeState(for: 3)
        #expect(didClear)
        let cleared = state.newAPIModelAvailabilityConfiguration(for: 3)
        #expect(cleared.lastResult == nil)
        #expect(cleared.lastSuccessfulSnapshot == nil)
        #expect(cleared.lastSuccessfulRefreshAt == nil)
    }

    @Test func swappingNewAPICardsMovesSuccessfulSnapshotAndFreshness() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIModelAvailability, to: 3)
        state.assign(.newAPIModelAvailability, to: 4)
        let first = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "model-a",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 81, series: [])]
        ))
        let second = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "model-b",
            groups: [NewAPIModelAvailabilityGroup(group: "B", successRate: 62, series: [])]
        ))
        state.setNewAPILastResult(first, for: 3)
        state.setNewAPILastResult(second, for: 4)
        let firstTimestamp = try #require(state.newAPIModelAvailabilityConfiguration(for: 3).lastSuccessfulRefreshAt)
        let secondTimestamp = try #require(state.newAPIModelAvailabilityConfiguration(for: 4).lastSuccessfulRefreshAt)

        let didSwap = state.swapSquareConfigurations(sourceKeyID: 3, targetKeyID: 4)
        #expect(didSwap)
        let swappedFirst = state.newAPIModelAvailabilityConfiguration(for: 3)
        let swappedSecond = state.newAPIModelAvailabilityConfiguration(for: 4)
        #expect(swappedFirst.lastResult == second)
        #expect(swappedSecond.lastResult == first)
        #expect(swappedFirst.lastSuccessfulRefreshAt == secondTimestamp)
        #expect(swappedSecond.lastSuccessfulRefreshAt == firstTimestamp)
    }

    @Test func swappingSquareConfigurationsAcrossRootPagesMovesBothFunctions() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        let firstPageID = state.currentPageID
        let didAddPage = state.addRootPageAfterCurrent()
        #expect(didAddPage)
        let secondPageID = state.currentPageID

        let didAssignFolder = state.assign(.openFolder, to: 3)
        #expect(didAssignFolder)
        let didReturnToFirstPage = state.goToRootPage(id: firstPageID)
        #expect(didReturnToFirstPage)
        let didAssignTally = state.assign(.tally, to: 4)
        #expect(didAssignTally)

        let didSwap = state.swapSquareConfigurations(
            sourcePageID: firstPageID,
            sourceKeyID: 4,
            targetPageID: secondPageID,
            targetKeyID: 3
        )
        #expect(didSwap)

        #expect(state.configuration(for: 4)?.function == .openFolder)
        let didGoToSecondPage = state.goToRootPage(id: secondPageID)
        #expect(didGoToSecondPage)
        #expect(state.configuration(for: 3)?.function == .tally)
    }

    @Test func newAPINetworkErrorKeepsSuccessfulSnapshotAndConfigurationInvalidationClearsIt() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIModelAvailability, to: 3)
        let success = NewAPIModelAvailabilityResult.success(data: NewAPIModelAvailabilityData(
            modelName: "gpt-5.6-sol",
            groups: [NewAPIModelAvailabilityGroup(group: "A", successRate: 91, series: [])]
        ))
        state.setNewAPILastResult(success, for: 3)
        let timestamp = try #require(state.newAPIModelAvailabilityConfiguration(for: 3).lastSuccessfulRefreshAt)

        state.setNewAPILastResult(.networkError("离线"), for: 3)
        let failed = state.newAPIModelAvailabilityConfiguration(for: 3)
        #expect(failed.lastResult == .networkError("离线"))
        #expect(failed.lastSuccessfulSnapshot == success)
        #expect(failed.lastSuccessfulRefreshAt == timestamp)

        state.setNewAPIBaseURL("https://changed.example.com", for: 3)
        let invalidated = state.newAPIModelAvailabilityConfiguration(for: 3)
        #expect(invalidated.lastResult == nil)
        #expect(invalidated.lastSuccessfulSnapshot == nil)
        #expect(invalidated.lastSuccessfulRefreshAt == nil)
    }

    @Test("New API 按钮投影服务名号池名成功率和序列")
    func newAPIModelAvailabilityDisplayProjectsSelectedGroup() {
        let series = [
            NewAPIModelAvailabilitySeriesPoint(timestamp: 1, successRate: 75),
            NewAPIModelAvailabilitySeriesPoint(timestamp: 2, successRate: 100),
        ]
        let group = NewAPIModelAvailabilityGroup(group: "GM", successRate: 99.25, series: series)
        let result = NewAPIModelAvailabilityResult.success(
            data: NewAPIModelAvailabilityData(modelName: "gpt-5.6-sol", groups: [group])
        )
        let configuration = DeckKeyConfiguration(
            function: .newAPIModelAvailability,
            newAPIModelAvailability: DeckKeyNewAPIModelAvailabilityConfiguration(
                baseURL: "https://api.mooko.ai",
                modelName: "gpt-5.6-sol",
                selectedGroup: "GM",
                customServiceName: "Mooko",
                customGroupName: "优选号池",
                lastResult: result
            )
        )
        let display = DeckKeyDisplay(
            key: DeckGridLayout.h200Prototype.keys[0],
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )

        #expect(display.newAPIModelAvailabilityButtonContent?.serviceName == "Mooko")
        #expect(display.newAPIModelAvailabilityButtonContent?.groupName == "优选号池")
        #expect(display.newAPIModelAvailabilityButtonContent?.successRateText == "100.0%")
        #expect(display.newAPIModelAvailabilityButtonContent?.series == series)
    }

    @Test("主页选择器把新增按钮放在所有页码之后")
    func rootPageSelectorPlacesAdditionAfterEveryPage() {
        let pages = [
            RootPageNavigationItem(id: "root", title: "1", isCurrent: true, canDelete: true),
            RootPageNavigationItem(id: "root-2", title: "2", isCurrent: false, canDelete: false),
            RootPageNavigationItem(id: "root-3", title: "3", isCurrent: false, canDelete: false),
        ]

        #expect(ContentView.rootPageSelectorElements(from: pages) == [
            .page(pages[0]),
            .page(pages[1]),
            .page(pages[2]),
            .addition,
        ])
    }

    @Test("跨页同编号按键拖放不会被误判为原位拖放")
    func crossPageSameNumberedKeyDropIsAccepted() {
        #expect(ContentView.shouldAcceptKeyDrop(
            sourcePageID: "root",
            sourceKeyID: 5,
            targetPageID: "root-2",
            targetKeyID: 5
        ))
        #expect(!ContentView.shouldAcceptKeyDrop(
            sourcePageID: "root",
            sourceKeyID: 5,
            targetPageID: "root",
            targetKeyID: 5
        ))
        #expect(ContentView.shouldAcceptKeyDrop(
            sourcePageID: "root",
            sourceKeyID: 5,
            targetPageID: "root",
            targetKeyID: 4
        ))
    }

    @Test func h200PrototypeLayoutContainsFourteenNumberedKeys() {
        let layout = DeckGridLayout.h200Prototype

        #expect(layout.keys.map(\.id) == Array(1...14))
        #expect(layout.rows.map(\.count) == [5, 5, 4])
        #expect(layout.columnCount == 5)
        #expect(layout.keys.last?.columnSpan == 2)
        #expect(layout.keyID(forSequentialInputIndex: 0) == 1)
        #expect(layout.keyID(forSequentialInputIndex: 13) == 14)
        #expect(layout.keyID(forSequentialInputIndex: 14) == nil)
    }

    @Test func fileSingleInstanceLockerRejectsDuplicateBundleIdentifier() throws {
        let lockDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UlanziDeckSwiftTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: lockDirectory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: lockDirectory)
        }

        let secondLocker = FileSingleInstanceLocker(lockDirectory: lockDirectory)

        do {
            let firstLocker = FileSingleInstanceLocker(lockDirectory: lockDirectory)

            #expect(firstLocker.tryAcquire(identifier: "com.iBobby.UlanziDeckSwift"))
            #expect(!secondLocker.tryAcquire(identifier: "com.iBobby.UlanziDeckSwift"))
        }

        #expect(secondLocker.tryAcquire(identifier: "com.iBobby.UlanziDeckSwift"))
    }

    @Test func singleInstanceGuardReportsExistingApplicationWhenLockIsBusy() {
        let existingApplication = ExistingApplication(
            processIdentifier: 1234,
            bundleURL: URL(filePath: "/Applications/Ulanzi Deck.app")
        )
        let locker = FakeSingleInstanceLocker(results: [false])
        let locator = FakeExistingApplicationLocator(results: [existingApplication])
        let guardInstance = SingleInstanceGuard(
            bundleIdentifier: "com.iBobby.UlanziDeckSwift",
            locker: locker,
            locator: locator
        )

        #expect(guardInstance.acquire() == .blockedByExistingApplication(existingApplication))
        #expect(locker.requestedIdentifiers == ["com.iBobby.UlanziDeckSwift"])
        #expect(locator.lookupRequests == [
            FakeExistingApplicationLocator.LookupRequest(
                bundleIdentifier: "com.iBobby.UlanziDeckSwift",
                latestLaunchDate: nil
            )
        ])
    }

    @Test func singleInstanceGuardRejectsWhenOlderApplicationAlreadyExists() {
        let existingApplication = ExistingApplication(
            processIdentifier: 5678,
            bundleURL: URL(filePath: "/Users/ibobby/Desktop/Ulanzi Deck.app")
        )
        let locker = FakeSingleInstanceLocker(results: [true])
        let locator = FakeExistingApplicationLocator(results: [existingApplication])
        let launchDate = Date(timeIntervalSince1970: 100)
        let guardInstance = SingleInstanceGuard(
            bundleIdentifier: "com.iBobby.UlanziDeckSwift",
            locker: locker,
            locator: locator,
            currentLaunchDate: launchDate,
            existingApplicationGraceInterval: 2
        )

        #expect(guardInstance.acquire() == .blockedByExistingApplication(existingApplication))
        #expect(locker.requestedIdentifiers == ["com.iBobby.UlanziDeckSwift"])
        #expect(locator.lookupRequests == [
            FakeExistingApplicationLocator.LookupRequest(
                bundleIdentifier: "com.iBobby.UlanziDeckSwift",
                latestLaunchDate: launchDate.addingTimeInterval(-2)
            )
        ])
    }

    @Test func singleInstanceGuardAllowsLaunchWhenNoExistingApplicationIsFound() {
        let locker = FakeSingleInstanceLocker(results: [true])
        let locator = FakeExistingApplicationLocator(results: [nil])
        let guardInstance = SingleInstanceGuard(
            bundleIdentifier: "com.iBobby.UlanziDeckSwift",
            locker: locker,
            locator: locator,
            currentLaunchDate: Date(timeIntervalSince1970: 100),
            existingApplicationGraceInterval: 2
        )

        #expect(guardInstance.acquire() == .acquired)
        #expect(locker.requestedIdentifiers == ["com.iBobby.UlanziDeckSwift"])
    }

    @Test func singleInstanceGuardReportsUnknownBlockerWhenLockIsBusyWithoutVisibleApplication() {
        let locker = FakeSingleInstanceLocker(results: [false])
        let locator = FakeExistingApplicationLocator(results: [nil])
        let guardInstance = SingleInstanceGuard(
            bundleIdentifier: "com.iBobby.UlanziDeckSwift",
            locker: locker,
            locator: locator
        )

        #expect(guardInstance.acquire() == .blockedByUnknownApplication)
        #expect(locker.requestedIdentifiers == ["com.iBobby.UlanziDeckSwift"])
        #expect(locator.lookupRequests == [
            FakeExistingApplicationLocator.LookupRequest(
                bundleIdentifier: "com.iBobby.UlanziDeckSwift",
                latestLaunchDate: nil
            )
        ])
    }

    @Test func testHostRequiresSingleInstanceAndReportsBlockingApplication() {
        #expect(UlanziDeckSwiftApp.isRunningTests)
        #expect(
            UlanziDeckSwiftApp.testHostLaunchDecision(for: .acquired)
                == .proceedWithoutRuntime
        )

        let existingApplication = ExistingApplication(
            processIdentifier: 2468,
            bundleURL: URL(filePath: "/Applications/Ulanzi Deck.app")
        )
        #expect(
            UlanziDeckSwiftApp.testHostLaunchDecision(
                for: .blockedByExistingApplication(existingApplication)
            ) == .stop(
                message: "测试已停止：检测到另一个 Ulanzi Deck 实例正在运行"
                    + "（PID 2468，路径：/Applications/Ulanzi Deck.app）。"
            )
        )
        #expect(
            UlanziDeckSwiftApp.testHostLaunchDecision(for: .blockedByUnknownApplication)
                == .stop(
                    message: "测试已停止：Ulanzi Deck 单实例锁已被占用，但无法定位占用进程。"
                )
        )
    }

    @Test func legacySandboxDefaultsMigrationCopiesKnownConfigurationKeysOnce() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let sourceURL = FileManager.default.temporaryDirectory
            .appending(path: "UlanziDeckSwiftSandboxDefaults-\(UUID().uuidString).plist")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
        }

        let deckData = Data("deck-configuration".utf8)
        let sourceDefaults: [String: Any] = [
            UserDefaultsDeckConfigurationStore.defaultStorageKey: deckData,
            UserDefaultsDeckConfigurationStore.defaultBrightnessStorageKey: 42,
            UserDefaultsDeckConfigurationStore.defaultBrightnessFollowStorageKey: true,
            LegacySandboxDefaultsMigration.credentialIndexStorageKey: ["credential-id"],
            "unrelated": "不迁移",
        ]
        let sourceData = try PropertyListSerialization.data(
            fromPropertyList: sourceDefaults,
            format: .binary,
            options: 0
        )
        try sourceData.write(to: sourceURL)

        LegacySandboxDefaultsMigration.migrateIfNeeded(
            defaults: defaults,
            sourceURL: sourceURL
        )

        #expect(
            defaults.data(
                forKey: UserDefaultsDeckConfigurationStore.defaultStorageKey
            ) == deckData
        )
        #expect(
            defaults.integer(
                forKey: UserDefaultsDeckConfigurationStore.defaultBrightnessStorageKey
            ) == 42
        )
        #expect(
            defaults.bool(
                forKey: UserDefaultsDeckConfigurationStore.defaultBrightnessFollowStorageKey
            )
        )
        #expect(
            defaults.stringArray(
                forKey: LegacySandboxDefaultsMigration.credentialIndexStorageKey
            ) == ["credential-id"]
        )
        #expect(defaults.object(forKey: "unrelated") == nil)
        #expect(defaults.bool(forKey: LegacySandboxDefaultsMigration.markerKey))

        defaults.set(10, forKey: UserDefaultsDeckConfigurationStore.defaultBrightnessStorageKey)
        LegacySandboxDefaultsMigration.migrateIfNeeded(
            defaults: defaults,
            sourceURL: sourceURL
        )
        #expect(
            defaults.integer(
                forKey: UserDefaultsDeckConfigurationStore.defaultBrightnessStorageKey
            ) == 10
        )
    }

    @Test func legacySandboxDefaultsMigrationPreservesExistingDeckConfiguration() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let existingDeckData = Data("existing".utf8)
        defaults.set(
            existingDeckData,
            forKey: UserDefaultsDeckConfigurationStore.defaultStorageKey
        )
        let missingSourceURL = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString).plist")

        LegacySandboxDefaultsMigration.migrateIfNeeded(
            defaults: defaults,
            sourceURL: missingSourceURL
        )

        #expect(
            defaults.data(
                forKey: UserDefaultsDeckConfigurationStore.defaultStorageKey
            ) == existingDeckData
        )
        #expect(defaults.bool(forKey: LegacySandboxDefaultsMigration.markerKey))
    }

    @MainActor
    @Test func appStateCreatesConnectionModelAndRegistersBrightnessRuntimeWhenEnabled() async throws {
        let discovery = FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())])
        let syncer = FakeH200DeckSyncer()
        let brightnessRuntime = FakeBrightnessAdjustmentRuntime()
        var createdModelCount = 0
        weak var weakConnectionModel: H200ConnectionModel?
        var appState: UlanziDeckAppState? = UlanziDeckAppState(
            brightnessRuntime: brightnessRuntime,
            connectionModelFactory: {
                createdModelCount += 1
                let model = H200ConnectionModel(
                    discovery: discovery,
                    syncer: syncer,
                    configurationStore: FakeDeckConfigurationStore()
                )
                weakConnectionModel = model
                return model
            }
        )

        let connectionModel = try #require(appState?.connectionModel)

        #expect(createdModelCount == 1)
        #expect(connectionModel === weakConnectionModel)
        #expect(brightnessRuntime.registeredAdjusters == [ObjectIdentifier(connectionModel)])
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1
                && connectionModel.status == .connected(Self.protocolInterfaceIdentity())
        }

        appState = nil

        #expect(brightnessRuntime.unregisteredAdjusters == [ObjectIdentifier(connectionModel)])
        #expect(weakConnectionModel != nil)
    }

    @MainActor
    @Test func appStateSkipsConnectionModelAndBrightnessRuntimeWhenDisabled() {
        let brightnessRuntime = FakeBrightnessAdjustmentRuntime()
        var createdModelCount = 0
        var appState: UlanziDeckAppState? = UlanziDeckAppState(
            isEnabled: false,
            brightnessRuntime: brightnessRuntime,
            connectionModelFactory: {
                createdModelCount += 1
                return H200ConnectionModel(
                    discovery: FakeH200Discovery(results: [.notConnected]),
                    syncer: FakeH200DeckSyncer(),
                    configurationStore: FakeDeckConfigurationStore()
                )
            }
        )

        #expect(appState?.connectionModel == nil)
        #expect(createdModelCount == 0)
        #expect(brightnessRuntime.registeredAdjusters.isEmpty)

        appState = nil

        #expect(brightnessRuntime.unregisteredAdjusters.isEmpty)
    }

    @MainActor
    @Test func destroyingRootViewDoesNotDestroyAppStateConnectionModel() throws {
        let appState = UlanziDeckAppState(
            brightnessRuntime: FakeBrightnessAdjustmentRuntime(),
            connectionModelFactory: {
                H200ConnectionModel(
                    discovery: FakeH200Discovery(results: [.notConnected]),
                    syncer: FakeH200DeckSyncer(),
                    configurationStore: FakeDeckConfigurationStore()
                )
            }
        )
        let connectionModel = try #require(appState.connectionModel)
        var rootView: RootView? = RootView(connectionModel: connectionModel)

        #expect(rootView?.connectionModel === connectionModel)

        rootView = nil

        #expect(appState.connectionModel === connectionModel)
    }

    @Test func previewGridMetricsKeepsWideKeyRowAligned() {
        let layout = DeckGridLayout.h200Prototype
        let metrics = DeckPreviewGridMetrics.h200
        let layoutMetrics = DeckPreviewLayoutMetrics.h200

        #expect(metrics.slotWidth(columnSpan: 1) == 82)
        #expect(metrics.slotWidth(columnSpan: 2) == 180)
        #expect(layout.rows.map { metrics.rowWidth(for: $0) } == [474, 474, 474])
        #expect(metrics.gridHeight(rowCount: layout.rows.count) == 278)
        #expect(layoutMetrics.gridContentWidth(for: layout) == 474)
        #expect(layoutMetrics.gridContentHeight(for: layout) == 278)
        #expect(layoutMetrics.deckSurfaceWidth(for: layout) == 530)
        #expect(layoutMetrics.deckSurfaceHeight(for: layout) == 334)
        #expect(layoutMetrics.previewAreaMinimumWidth(for: layout) == 586)
        #expect(layoutMetrics.previewAreaHeight(for: layout) == 404)
    }

    @Test func shortPressingAKeyDoesNotChangeUISelectionAndIncrementsTally() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.triggerShortPress(keyID: 7)
        state.triggerShortPress(keyID: 7)
        state.triggerShortPress(keyID: 14)

        #expect(state.selectedKeyID == 1)
        #expect(state.tallyValue(for: 7) == 2)
        #expect(state.tallyValue(for: 14) == 1)
    }

    @Test func displayModelUsesTheSameTextAsTheStartupPackage() {
        let layout = DeckGridLayout.h200Prototype
        let state = DeckGridInteractionState(layout: layout)
        let displays = state.displays(for: layout)

        #expect(displays.map(\.title) == Array(repeating: "0", count: 14))
        #expect(displays.allSatisfy { $0.subtitle == "默认 0" })
        #expect(displays.first?.isSelected == true)
        #expect(displays.last?.isWide == true)
        #expect(displays.last?.devicePixelSize == H200DeviceTarget.smallWindowIconSize)
    }

    @Test func squareKeySwapExchangesConfigurationsWithoutReorderingLayout() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let rowsBefore = layout.rows

        state.assign(.openFolder, to: 1)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 1)
        state.assign(.connectSMBServer, to: 2)
        state.setSMBServerAddress("nas.local/media", for: 2)
        state.setSMBServerName("NAS", for: 2)
        state.select(keyID: 1)

        let didSwap = state.swapSquareConfigurations(sourceKeyID: 1, targetKeyID: 2)
        let didRejectWideKey = state.swapSquareConfigurations(sourceKeyID: 1, targetKeyID: 14)
        let didRejectSameKey = state.swapSquareConfigurations(sourceKeyID: 1, targetKeyID: 1)

        #expect(didSwap)
        #expect(layout.rows == rowsBefore)
        #expect(state.selectedKeyID == 2)
        #expect(state.configuration(for: 1)?.function == .connectSMBServer)
        #expect(state.configuration(for: 1)?.smbServer.address == "nas.local/media")
        #expect(state.configuration(for: 1)?.buttonVisualConfiguration?.name == "NAS")
        #expect(state.configuration(for: 2)?.function == .openFolder)
        #expect(state.configuration(for: 2)?.openFolder.path == "/Users/ibobby/Documents")
        #expect(!didRejectWideKey)
        #expect(!didRejectSameKey)
    }

    @Test func pageFolderCreatesNestedPageWithBackKeyAndDepthLimit() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        #expect(DeckKeyFunction.pageFolder.title == "功能夹")
        #expect(DeckKeyFunction.pageFolder.systemImageName == "folder")
        #expect(state.canAssignPageFolder(to: 2))
        let didAssignRootPageFolder = state.assign(.pageFolder, to: 2)
        #expect(didAssignRootPageFolder)
        let firstPageID = try #require(state.pageID(for: 2))
        let rootDisplay = state.display(for: layout.keys[1])
        #expect(rootDisplay.pageFolderButtonContent?.displayName == "功能夹")
        #expect(rootDisplay.title == "功能夹")

        let didEnterFirstPage = state.enterPageFolder(keyID: 2)
        #expect(didEnterFirstPage)
        #expect(state.currentPageID == firstPageID)
        #expect(state.currentPageDepth == 1)
        #expect(state.navigationPathTitles == ["1", "功能夹"])
        #expect(state.configuration(for: 13)?.function == .pageBack)
        #expect(state.configurations.filter { $0.key != 13 }.values.allSatisfy { $0.function == DeckKeyFunction.none })
        let backDisplay = state.display(for: layout.keys[12])
        #expect(backDisplay.title.isEmpty)
        #expect(backDisplay.pageBackButtonContent?.displayName == "")
        #expect(backDisplay.buttonVisualContent.dimsBackground == false)

        let didAssignSecondLevelPageFolder = state.assign(.pageFolder, to: 2)
        #expect(didAssignSecondLevelPageFolder)
        let didEnterSecondPage = state.enterPageFolder(keyID: 2)
        #expect(didEnterSecondPage)
        #expect(state.currentPageDepth == 2)

        let didAssignThirdLevelPageFolder = state.assign(.pageFolder, to: 3)
        #expect(didAssignThirdLevelPageFolder)
        let didEnterThirdPage = state.enterPageFolder(keyID: 3)
        #expect(didEnterThirdPage)
        #expect(state.currentPageDepth == 3)
        #expect(!state.canAssignPageFolder(to: 4))
        let didRejectFourthLevelPageFolder = state.assign(.pageFolder, to: 4)
        #expect(!didRejectFourthLevelPageFolder)
    }

    @Test func rootPagesCanBeAddedNavigatedAndDeletedWithLimits() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        #expect(state.rootPageNavigationItems.map(\.title) == ["1"])
        #expect(state.canAddRootPage)
        #expect(!state.canDeleteCurrentRootPage)

        state.assign(.openFolder, to: 2)
        let didAddSecondPage = state.addRootPageAfterCurrent()
        #expect(didAddSecondPage)
        #expect(state.rootPageNavigationItems.map(\.title) == ["1", "2"])
        #expect(state.currentRootPageIndex == 1)
        #expect(state.configuration(for: 2)?.function == DeckKeyFunction.none)
        state.assign(.openFile, to: 2)

        let didGoToFirstPage = state.goToPreviousRootPage()
        #expect(didGoToFirstPage)
        #expect(state.currentRootPageIndex == 0)
        #expect(state.configuration(for: 2)?.function == .openFolder)
        let didRejectPreviousBeforeFirstPage = state.goToPreviousRootPage()
        #expect(!didRejectPreviousBeforeFirstPage)

        let didGoToSecondPage = state.goToNextRootPage()
        #expect(didGoToSecondPage)
        #expect(state.currentRootPageIndex == 1)
        #expect(state.configuration(for: 2)?.function == .openFile)
        let didRejectNextAfterLastPage = state.goToNextRootPage()
        #expect(!didRejectNextAfterLastPage)

        let firstPageID = state.rootPageNavigationItems[0].id
        let secondPageID = state.rootPageNavigationItems[1].id
        let didGoToFirstPageByID = state.goToRootPage(id: firstPageID)
        #expect(didGoToFirstPageByID)
        #expect(state.currentRootPageIndex == 0)
        #expect(state.configuration(for: 2)?.function == .openFolder)
        let didRejectSelectingCurrentPage = state.goToRootPage(id: firstPageID)
        let didRejectUnknownPage = state.goToRootPage(id: "missing-root-page")
        #expect(!didRejectSelectingCurrentPage)
        #expect(!didRejectUnknownPage)
        let didGoToSecondPageByID = state.goToRootPage(id: secondPageID)
        #expect(didGoToSecondPageByID)
        #expect(state.currentRootPageIndex == 1)
        #expect(state.configuration(for: 2)?.function == .openFile)

        while state.canAddRootPage {
            let didAddPage = state.addRootPageAfterCurrent()
            #expect(didAddPage)
        }
        #expect(state.rootPageCount == DeckGridInteractionState.maximumRootPageCount)
        let didRejectPageBeyondLimit = state.addRootPageAfterCurrent()
        #expect(!didRejectPageBeyondLimit)

        let didDeleteCurrentPage = state.deleteCurrentRootPage()
        #expect(didDeleteCurrentPage)
        #expect(state.rootPageCount == DeckGridInteractionState.maximumRootPageCount - 1)
        #expect(state.currentRootPageIndex == DeckGridInteractionState.maximumRootPageCount - 2)

        while state.canDeleteCurrentRootPage {
            let didDeletePage = state.deleteCurrentRootPage()
            #expect(didDeletePage)
        }
        #expect(state.rootPageCount == 1)
        let didRejectDeletingOnlyPage = state.deleteCurrentRootPage()
        #expect(!didRejectDeletingOnlyPage)
    }

    @Test func newRootPageInheritsOnlyWideKeyDisplayMode() throws {
        let layout = DeckGridLayout.h200Prototype

        var systemStatusState = DeckGridInteractionState(layout: layout)
        systemStatusState.setDisplayMode(.systemStatus, for: 14)
        let didAddSystemStatusPage = systemStatusState.addRootPageAfterCurrent()
        #expect(didAddSystemStatusPage)
        #expect(systemStatusState.configuration(for: 14)?.displayMode == .systemStatus)
        #expect(systemStatusState.configuration(for: 14)?.function == DeckKeyFunction.none)

        var clockState = DeckGridInteractionState(layout: layout)
        clockState.setDisplayMode(.clock, for: 14)
        let didAddClockPage = clockState.addRootPageAfterCurrent()
        #expect(didAddClockPage)
        #expect(clockState.configuration(for: 14)?.displayMode == .clock)
        #expect(clockState.configuration(for: 14)?.function == DeckKeyFunction.none)

        var functionState = DeckGridInteractionState(layout: layout)
        functionState.assign(.openFile, to: 14)
        #expect(functionState.configuration(for: 14)?.displayMode == .function)
        let didAddFunctionPage = functionState.addRootPageAfterCurrent()
        #expect(didAddFunctionPage)
        #expect(functionState.configuration(for: 14)?.displayMode == .function)
        #expect(functionState.configuration(for: 14)?.function == DeckKeyFunction.none)
        #expect(functionState.configuration(for: 14)?.openFile.path == nil)
    }

    @Test func pageTurnFunctionsOnlyWorkOnRootPages() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.nextPage, to: 1)
        state.assign(.previousPage, to: 2)
        #expect(DeckKeyFunction.nextPage.title == "下一页")
        #expect(DeckKeyFunction.previousPage.systemImageName == "chevron.left")
        let didRejectNextWithOnePage = state.goToNextRootPage()
        let didRejectPreviousWithOnePage = state.goToPreviousRootPage()
        #expect(!didRejectNextWithOnePage)
        #expect(!didRejectPreviousWithOnePage)

        let didAddSecondPage = state.addRootPageAfterCurrent()
        #expect(didAddSecondPage)
        #expect(state.currentRootPageIndex == 1)
        let didGoToFirstPage = state.goToPreviousRootPage()
        #expect(didGoToFirstPage)
        #expect(state.currentRootPageIndex == 0)
        let didGoToSecondPage = state.goToNextRootPage()
        #expect(didGoToSecondPage)
        #expect(state.currentRootPageIndex == 1)

        state.assign(.pageFolder, to: 3)
        let folderPageID = try #require(state.pageID(for: 3))
        let didEnterFolder = state.enterPageFolder(keyID: 3)
        #expect(didEnterFolder)
        #expect(state.currentPageID == folderPageID)
        let didRejectPreviousInFolder = state.goToPreviousRootPage()
        let didRejectNextInFolder = state.goToNextRootPage()
        #expect(!didRejectPreviousInFolder)
        #expect(!didRejectNextInFolder)
        #expect(state.currentPageID == folderPageID)
    }

    @Test func legacyPageFolderDefaultNameMigratesToFeatureFolderName() throws {
        let legacyData = Data("""
        {
          "function": "pageFolder",
          "pageFolder": {
            "pageID": "page-legacy",
            "visual": {
              "name": "文件夹"
            }
          }
        }
        """.utf8)
        let configuration = try JSONDecoder().decode(DeckKeyConfiguration.self, from: legacyData)

        #expect(configuration.pageFolder.displayName == "功能夹")
        #expect(configuration.visual.displayName(fallback: configuration.automaticButtonDisplayName) == "功能夹")

        let customData = Data("""
        {
          "function": "pageFolder",
          "pageFolder": {
            "pageID": "page-custom",
            "visual": {
              "name": "自定义夹"
            }
          }
        }
        """.utf8)
        let customConfiguration = try JSONDecoder().decode(DeckKeyConfiguration.self, from: customData)

        #expect(customConfiguration.pageFolder.displayName == "自定义夹")
        #expect(customConfiguration.visual.displayName(fallback: customConfiguration.automaticButtonDisplayName) == "自定义夹")
    }

    @Test func pageFolderChildPageInheritsWideKeyDisplayModeWithoutFunction() throws {
        let layout = DeckGridLayout.h200Prototype
        for displayMode in DeckKeyDisplayMode.allCases {
            var state = DeckGridInteractionState(layout: layout)
            if displayMode == .function {
                state.assign(.openFolder, to: 14)
            } else {
                state.setDisplayMode(displayMode, for: 14)
            }

            let didAssignPageFolder = state.assign(.pageFolder, to: 2)
            #expect(didAssignPageFolder)
            let didEnterPage = state.enterPageFolder(keyID: 2)
            #expect(didEnterPage)

            let inheritedConfiguration = try #require(state.configuration(for: 14))
            #expect(inheritedConfiguration.displayMode == displayMode)
            #expect(inheritedConfiguration.function == .none)
            #expect(inheritedConfiguration.openFolder.path == nil)
        }
    }

    @Test func pageBackCannotBeDeletedOrReassignedButCanMoveWithinSquareKeys() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.pageFolder, to: 2)
        state.enterPageFolder(keyID: 2)

        #expect(state.configuration(for: 13)?.function == .pageBack)
        #expect(!state.canDeleteFunction(keyID: 13))
        let didClearBackKey = state.clearFunction(keyID: 13)
        #expect(!didClearBackKey)
        let didReassignBackKey = state.assign(.tally, to: 13)
        #expect(!didReassignBackKey)

        let didSwapBackKey = state.swapSquareConfigurations(sourceKeyID: 13, targetKeyID: 3)
        #expect(didSwapBackKey)
        #expect(state.configuration(for: 13)?.function == DeckKeyFunction.none)
        #expect(state.configuration(for: 3)?.function == .pageBack)
        let didClearMovedBackKey = state.clearFunction(keyID: 3)
        #expect(!didClearMovedBackKey)
        let didGoBack = state.goBackPage()
        #expect(didGoBack)
        #expect(state.currentPageID == DeckGridInteractionState.rootPageID)
    }

    @Test func clearingPageFolderDeletesNestedPageSubtree() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.pageFolder, to: 2)
        let firstPageID = try #require(state.pageID(for: 2))
        state.enterPageFolder(keyID: 2)
        state.assign(.pageFolder, to: 3)
        let secondPageID = try #require(state.pageID(for: 3))
        state.goToRootPage()

        #expect(state.persistedPages.map(\.id).contains(firstPageID))
        #expect(state.persistedPages.map(\.id).contains(secondPageID))
        let didClearPageFolder = state.clearFunction(keyID: 2)
        #expect(didClearPageFolder)
        #expect(!state.persistedPages.map(\.id).contains(firstPageID))
        #expect(!state.persistedPages.map(\.id).contains(secondPageID))
        let didEnterClearedPageFolder = state.enterPageFolder(keyID: 2)
        #expect(!didEnterClearedPageFolder)
    }

    @Test func wideKeyDisplayModeChangesPreviewAndDisablesFunctionPresses() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFile, to: 14)

        let didRejectNormalKey = state.setDisplayMode(.clock, for: 1)
        let didSetClock = state.setDisplayMode(.clock, for: 14)
        let didBeginPress = state.beginPress(keyID: 14)
        let didTriggerShortPress = state.triggerShortPress(keyID: 14)
        let display = state.display(for: layout.keys[13])

        #expect(!didRejectNormalKey)
        #expect(didSetClock)
        #expect(!didBeginPress)
        #expect(!didTriggerShortPress)
        #expect(state.tallyValue(for: 14) == 0)
        #expect(state.configuration(for: 14)?.function == .openFile)
        #expect(state.configuration(for: 14)?.displayMode == .clock)
        #expect(display.title == "时钟")
        #expect(display.subtitle == "模拟表盘")

        state.setDisplayMode(.function, for: 14)
        #expect(state.configuration(for: 14)?.displayMode == .function)
        #expect(state.configuration(for: 14)?.function == .openFile)
        let didBeginPressAfterAssigningFunction = state.beginPress(keyID: 14)
        #expect(didBeginPressAfterAssigningFunction)
        #expect(state.display(for: layout.keys[13]).title == "选择文件")
    }

    @Test func uiSelectionDoesNotChangeDisplayRenderIdentity() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let initiallySelectedIdentity = state.display(for: layout.keys[0]).renderIdentity

        state.select(keyID: 2)
        let unselectedIdentity = state.display(for: layout.keys[0]).renderIdentity
        state.triggerShortPress(keyID: 1)
        let updatedContentIdentity = state.display(for: layout.keys[0]).renderIdentity

        #expect(initiallySelectedIdentity == unselectedIdentity)
        #expect(initiallySelectedIdentity != updatedContentIdentity)
    }

    @Test func configuredSub2APIWithoutLoadedResultStillDisplaysUnconfiguredState() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.sub2API, to: 3)
        state.setSub2APIBaseURL("api.example.com", for: 3)
        state.setSub2APIBearerKey("token", for: 3)
        state.setSub2APITargetGroupID(1215, for: 3)
        let display = state.display(for: layout.keys[2])

        #expect(display.title == "号池")
        #expect(display.subtitle == "未配置")
    }

    @Test func sub2APISuccessDisplayUsesServiceGroupAndAvailableConcurrency() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.sub2API, to: 3)
        state.setSub2APIBaseURL("https://api.example.com/v1", for: 3)
        state.setSub2APITargetGroupID(1215, for: 3)
        state.setSub2APILastResult(.success(item: Self.sub2APICapacityItem(
            groupID: 1215,
            groupName: "PLUS共享号池",
            availableConcurrency: 3078
        )), for: 3)

        let display = state.display(for: layout.keys[2])
        let content = try #require(display.sub2APIButtonContent)

        #expect(display.title == "3078")
        #expect(display.subtitle == "api.example.com PLUS共享号池")
        #expect(content.serviceName == "api.example.com")
        #expect(content.groupName == "PLUS共享号池")
        #expect(content.availableConcurrency == 3078)
        #expect(content.availabilityLevel == .healthy)
    }

    @Test func sub2APICustomNamesOverrideAutomaticValuesAndPersist() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.sub2API, to: 3)
        state.setSub2APIBaseURL("https://api.example.com/v1", for: 3)
        state.setSub2APITargetGroupID(1215, for: 3)
        state.setSub2APIServiceName(" 主站 ", for: 3)
        state.setSub2APIGroupName(" PLUS ", for: 3)
        state.setSub2APILastResult(.success(item: Self.sub2APICapacityItem(
            groupID: 1215,
            groupName: "PLUS共享号池",
            availableConcurrency: 49
        )), for: 3)

        var display = state.display(for: layout.keys[2])
        var content = try #require(display.sub2APIButtonContent)
        #expect(content.serviceName == "主站")
        #expect(content.groupName == "PLUS")
        #expect(content.availableConcurrency == 49)
        #expect(content.availabilityLevel == .critical)

        let configuration = try #require(state.configuration(for: 3))
        let data = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(DeckKeyConfiguration.self, from: data)
        #expect(restored.sub2API.customServiceName == "主站")
        #expect(restored.sub2API.customGroupName == "PLUS")
        #expect(restored.sub2API.lastResult != nil)
        #expect(restored.sub2API.groupListState == .idle)

        state.setSub2APIServiceName("", for: 3)
        state.setSub2APIGroupName("", for: 3)
        display = state.display(for: layout.keys[2])
        content = try #require(display.sub2APIButtonContent)
        #expect(content.serviceName == "api.example.com")
        #expect(content.groupName == "PLUS共享号池")
    }

    @Test func sub2APIBaseURLNormalizationBuildsCapacitySummaryURL() throws {
        let hostOnly = try Sub2APIBaseURL("api.example.com")
        let schemeQualified = try Sub2APIBaseURL("https://api.example.com")
        let pathPrefixed = try Sub2APIBaseURL("https://api.example.com/base/")
        let hostPathPrefixed = try Sub2APIBaseURL("api.example.com/base/")

        #expect(hostOnly.host == "api.example.com")
        #expect(hostOnly.capacitySummaryURL.absoluteString == "https://api.example.com/api/v1/channel-monitors/capacity-summary")
        #expect(schemeQualified.capacitySummaryURL.absoluteString == "https://api.example.com/api/v1/channel-monitors/capacity-summary")
        #expect(pathPrefixed.capacitySummaryURL.absoluteString == "https://api.example.com/base/api/v1/channel-monitors/capacity-summary")
        #expect(hostPathPrefixed.capacitySummaryURL.absoluteString == "https://api.example.com/base/api/v1/channel-monitors/capacity-summary")
    }

    @Test func sub2APIBaseURLNormalizationRejectsUnsupportedURLs() {
        for value in ["", "http://api.example.com", "https://api.example.com?debug=1", "https:///missing-host"] {
            var didThrow = false
            do {
                _ = try Sub2APIBaseURL(value)
            } catch {
                didThrow = true
                #expect(error is Sub2APIBaseURLError)
            }

            #expect(didThrow)
        }
    }

    @Test func webPageURLNormalizationDefaultsToHTTPSAndRejectsUnsupportedURLs() throws {
        let hostOnly = try WebPageURL("example.com")
        let schemeQualified = try WebPageURL("HTTP://example.com/path/")

        #expect(hostOnly.url.absoluteString == "https://example.com")
        #expect(schemeQualified.url.absoluteString == "http://example.com/path/")
        #expect(hostOnly.resolvedURL(for: "/favicon.ico")?.absoluteString == "https://example.com/favicon.ico")

        for value in ["", "ftp://example.com", "https://user@example.com", "https:///missing-host"] {
            var didThrow = false
            do {
                _ = try WebPageURL(value)
            } catch {
                didThrow = true
                #expect(error is WebPageURLError)
            }

            #expect(didThrow)
        }
    }

    @Test func sub2APIAvailabilityLevelUsesRequestedThresholds() {
        #expect(Sub2APIAvailabilityLevel(availableConcurrency: 500) == .healthy)
        #expect(Sub2APIAvailabilityLevel(availableConcurrency: 499) == .warning)
        #expect(Sub2APIAvailabilityLevel(availableConcurrency: 50) == .warning)
        #expect(Sub2APIAvailabilityLevel(availableConcurrency: 49) == .critical)
    }

    @Test func clearingFunctionMakesKeyEmptyAndInactive() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        let didClear = state.clearFunction(keyID: 7)
        let didBeginPress = state.beginPress(keyID: 7)
        let didTriggerShortPress = state.triggerShortPress(keyID: 7)
        let didReset = state.resetTally(keyID: 7)

        let display = state.display(for: layout.keys[6])
        #expect(didClear)
        #expect(!didBeginPress)
        #expect(!didTriggerShortPress)
        #expect(!didReset)
        #expect(state.selectedKeyID == 7)
        #expect(state.configuration(for: 7)?.function == DeckKeyFunction.none)
        #expect(state.tallyValue(for: 7) == 0)
        #expect(state.pressedKeyIDs.isEmpty)
        #expect(display.title.isEmpty)
        #expect(display.subtitle.isEmpty)
    }

    @Test func unknownKeyDoesNotChangeTallyState() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.triggerShortPress(keyID: 99)

        #expect(state.selectedKeyID == 1)
        #expect(state.configurations.values.allSatisfy { $0.tally.value == 0 })
        #expect(state.pressedKeyIDs.isEmpty)
    }

    @Test func tallyDefaultValueIsAlsoTheResetTarget() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.setTallyDefaultValue(12, for: 4)
        state.triggerShortPress(keyID: 4)
        state.resetTally(keyID: 4)

        #expect(state.selectedKeyID == 4)
        #expect(state.tallyDefaultValue(for: 4) == 12)
        #expect(state.tallyValue(for: 4) == 12)
    }

    @Test func openFolderFunctionDisplaysSelectedFolderName() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let backgroundPNGData = Self.solidColorIconPNGData(color: NSColor(calibratedRed: 1, green: 0, blue: 0, alpha: 1))

        state.assign(.openFolder, to: 5)
        state.setFolderConfiguration(Self.folderConfiguration(
            path: "/Users/ibobby/Documents/Codex",
            backgroundPNGData: backgroundPNGData
        ), for: 5)
        let display = state.display(for: layout.keys[4])

        #expect(display.title == "Codex")
        #expect(display.subtitle == "/Users/ibobby/Documents/Codex")
        #expect(display.folderButtonContent?.displayName == "Codex")
        #expect(display.folderButtonContent?.backgroundPNGData == backgroundPNGData)
        #expect(state.folderPath(for: 5) == "/Users/ibobby/Documents/Codex")

        state.setFolderName(" 项目 ", for: 5)
        let namedDisplay = state.display(for: layout.keys[4])

        #expect(namedDisplay.title == "项目")
        #expect(namedDisplay.folderButtonContent?.displayName == "项目")
    }

    @Test func openFileFunctionDisplaysSelectedFileName() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let iconPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let blurredIconPNGData = Self.solidColorIconPNGData(color: .systemBlue)

        state.assign(.openFile, to: 5)
        state.setFileConfiguration(Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData
        ), for: 5)
        let display = state.display(for: layout.keys[4])

        #expect(display.title == "report.pdf")
        #expect(display.subtitle == "/Users/ibobby/Documents/report.pdf")
        #expect(display.fileButtonContent?.displayName == "report.pdf")
        #expect(display.fileButtonContent?.backgroundPNGData == iconPNGData)
        #expect(state.filePath(for: 5) == "/Users/ibobby/Documents/report.pdf")
        #expect(state.openFileConfiguration(for: 5).canUseIconBlur)

        state.setFileIconBlurEnabled(true, for: 5)
        let blurredDisplay = state.display(for: layout.keys[4])

        #expect(blurredDisplay.fileButtonContent?.backgroundPNGData == blurredIconPNGData)

        state.setFileName(" 报告 ", for: 5)
        let namedDisplay = state.display(for: layout.keys[4])

        #expect(namedDisplay.title == "报告")
        #expect(namedDisplay.fileButtonContent?.displayName == "报告")
    }

    @Test func openWebPageFunctionDisplaysFetchedTitleAndIconAsDefaults() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let iconSnapshot = FileIconSnapshotData(
            iconPNGData: Self.solidColorIconPNGData(color: .systemRed),
            blurredIconPNGData: Self.solidColorIconPNGData(color: .systemBlue)
        )

        state.assign(.openWebPage, to: 5)
        let defaultDisplay = state.display(for: layout.keys[4])

        #expect(DeckKeyFunction.openWebPage.title == "打开网页")
        #expect(DeckKeyFunction.openWebPage.systemImageName == "globe")
        #expect(DeckKeyFunction.assignableCases.contains(.openWebPage))
        #expect(defaultDisplay.title.isEmpty)
        #expect(defaultDisplay.subtitle.isEmpty)
        #expect(defaultDisplay.webPageButtonContent?.displayName == "")
        #expect(defaultDisplay.webPageButtonContent?.backgroundPNGData != nil)

        state.setWebPageURLString(" example.com ", for: 5)
        let configuredDisplay = state.display(for: layout.keys[4])

        #expect(state.webPageURLString(for: 5) == "example.com")
        #expect(configuredDisplay.title.isEmpty)
        #expect(configuredDisplay.subtitle == "example.com")
        #expect(configuredDisplay.webPageButtonContent?.backgroundPNGData != nil)

        let didApplyMetadata = state.setWebPageMetadata(
            WebPageMetadata(title: " Example Site ", iconSnapshot: iconSnapshot),
            for: 5,
            matchingURLString: " example.com "
        )
        let metadataDisplay = state.display(for: layout.keys[4])

        #expect(didApplyMetadata)
        #expect(metadataDisplay.title == "Example Site")
        #expect(metadataDisplay.webPageButtonContent?.displayName == "Example Site")
        #expect(metadataDisplay.webPageButtonContent?.backgroundPNGData == iconSnapshot.iconPNGData)
        #expect(metadataDisplay.buttonVisualContent.hasCustomDisplayName == false)
        #expect(state.configuration(for: 5)?.buttonVisualConfiguration?.name == "")

        state.setButtonVisualName(" 文档站 ", for: 5)
        let namedDisplay = state.display(for: layout.keys[4])

        #expect(namedDisplay.title == "文档站")
        #expect(namedDisplay.webPageButtonContent?.displayName == "文档站")
        #expect(namedDisplay.buttonVisualContent.hasCustomDisplayName)

        state.setWebPageURLString(" example.org ", for: 5)
        let changedURLDisplay = state.display(for: layout.keys[4])

        #expect(state.openWebPageConfiguration(for: 5).title.isEmpty)
        #expect(changedURLDisplay.title == "文档站")
        #expect(changedURLDisplay.subtitle == "example.org")
        #expect(changedURLDisplay.webPageButtonContent?.backgroundPNGData != iconSnapshot.iconPNGData)
    }

    @Test func buttonVisualConfigurationAppliesToAllButtonFunctions() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let backgroundPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let blurredBackgroundPNGData = Self.solidColorIconPNGData(color: .systemBlue)
        let visual = DeckKeyVisualConfiguration(
            name: " 视觉 ",
            backgroundPNGData: backgroundPNGData,
            blurredBackgroundPNGData: blurredBackgroundPNGData,
            usesBlurredBackground: true,
            dimsBackground: false
        )

        state.clearFunction(keyID: 2)
        state.assign(.tally, to: 3)
        state.assign(.openFolder, to: 4)
        state.assign(.openFile, to: 5)
        state.assign(.openWebPage, to: 6)
        state.assign(.connectSMBServer, to: 7)
        state.assign(.sub2API, to: 8)
        state.assign(.genshinStatus, to: 9)
        state.assign(.starRailStatus, to: 10)
        state.assign(.zenlessZoneStatus, to: 11)
        state.assign(.pageFolder, to: 12)

        for keyID in 2...12 {
            state.setButtonVisualConfiguration(visual, for: keyID)
            let display = state.display(for: layout.keys[keyID - 1])
            #expect(display.title == "视觉")
            #expect(display.buttonVisualContent.displayName == "视觉")
            #expect(display.buttonVisualContent.backgroundPNGData == blurredBackgroundPNGData)
            #expect(display.buttonVisualContent.dimsBackground == false)
            #expect(display.buttonVisualContent.hasCustomDisplayName)
            #expect(display.buttonVisualContent.hasCustomBackground)
        }

        let didEnterPage = state.enterPageFolder(keyID: 12)
        #expect(didEnterPage)
        state.setButtonVisualConfiguration(visual, for: 13)
        let backDisplay = state.display(for: layout.keys[12])
        #expect(backDisplay.title == "视觉")
        #expect(backDisplay.pageBackButtonContent?.displayName == "视觉")
        #expect(backDisplay.buttonVisualContent.backgroundPNGData == blurredBackgroundPNGData)
        #expect(backDisplay.buttonVisualContent.dimsBackground == false)
    }

    @Test func clearingCustomButtonBackgroundFallsBackToOriginalBackground() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let customBackgroundPNGData = Self.solidColorIconPNGData(color: .systemGreen)
        let iconPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let blurredIconPNGData = Self.solidColorIconPNGData(color: .systemBlue)

        state.assign(.openFile, to: 5)
        state.setFileConfiguration(Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData
        ), for: 5)
        state.setButtonVisualConfiguration(DeckKeyVisualConfiguration(backgroundPNGData: customBackgroundPNGData), for: 5)

        #expect(state.display(for: layout.keys[4]).buttonVisualContent.backgroundPNGData == customBackgroundPNGData)

        var fileVisual = state.buttonVisualConfiguration(for: 5) ?? DeckKeyVisualConfiguration()
        fileVisual.backgroundPNGData = nil
        fileVisual.blurredBackgroundPNGData = nil
        fileVisual.usesBlurredBackground = false
        state.setButtonVisualConfiguration(fileVisual, for: 5)

        let restoredFileDisplay = state.display(for: layout.keys[4])
        #expect(restoredFileDisplay.fileButtonContent?.backgroundPNGData == iconPNGData)
        #expect(!restoredFileDisplay.buttonVisualContent.hasCustomBackground)
        let didEnableFileBlur = state.setButtonVisualBlurEnabled(true, for: 5)
        #expect(didEnableFileBlur)
        #expect(state.display(for: layout.keys[4]).fileButtonContent?.backgroundPNGData == blurredIconPNGData)

        state.assign(.openFolder, to: 6)
        let defaultFolderBackgroundPNGData = state.display(for: layout.keys[5]).folderButtonContent?.backgroundPNGData
        state.setButtonVisualConfiguration(DeckKeyVisualConfiguration(backgroundPNGData: customBackgroundPNGData), for: 6)
        var folderVisual = state.buttonVisualConfiguration(for: 6) ?? DeckKeyVisualConfiguration()
        folderVisual.backgroundPNGData = nil
        folderVisual.blurredBackgroundPNGData = nil
        folderVisual.usesBlurredBackground = false
        state.setButtonVisualConfiguration(folderVisual, for: 6)

        let restoredFolderDisplay = state.display(for: layout.keys[5])
        #expect(restoredFolderDisplay.folderButtonContent?.backgroundPNGData == defaultFolderBackgroundPNGData)
        #expect(restoredFolderDisplay.buttonVisualContent.backgroundAssetName == nil)
        #expect(!restoredFolderDisplay.buttonVisualContent.hasCustomBackground)
    }

    @Test func legacyOpenFolderConfigurationRequiresReselection() throws {
        let data = try #require(#"{"path":"/Users/ibobby/Documents"}"#.data(using: .utf8))
        let configuration = try JSONDecoder().decode(DeckKeyOpenFolderConfiguration.self, from: data)

        #expect(configuration.path == "/Users/ibobby/Documents")
        #expect(configuration.bookmarkData == nil)
        #expect(configuration.name.isEmpty)
        #expect(configuration.needsReselection)
        #expect(!configuration.canOpen)
        #expect(configuration.displayName == "Documents")
    }

    @Test func legacyOpenFileConfigurationRequiresReselection() throws {
        let data = try #require(#"{"path":"/Users/ibobby/Documents/report.pdf"}"#.data(using: .utf8))
        let configuration = try JSONDecoder().decode(DeckKeyOpenFileConfiguration.self, from: data)

        #expect(configuration.path == "/Users/ibobby/Documents/report.pdf")
        #expect(configuration.bookmarkData == nil)
        #expect(configuration.name.isEmpty)
        #expect(configuration.needsReselection)
        #expect(!configuration.canOpen)
        #expect(!configuration.canUseIconBlur)
        #expect(configuration.displayName == "report.pdf")
    }

    @Test func openFolderBookmarksUseReadOnlySecurityScope() {
        #expect(DeckKeyOpenFolderConfiguration.securityScopedBookmarkCreationOptions.contains(.withSecurityScope))
        #expect(DeckKeyOpenFolderConfiguration.securityScopedBookmarkCreationOptions.contains(.securityScopeAllowOnlyReadAccess))
        #expect(DeckKeyOpenFolderConfiguration.securityScopedBookmarkResolutionOptions.contains(.withSecurityScope))
        #expect(DeckKeyOpenFileConfiguration.securityScopedBookmarkCreationOptions.contains(.withSecurityScope))
        #expect(DeckKeyOpenFileConfiguration.securityScopedBookmarkCreationOptions.contains(.securityScopeAllowOnlyReadAccess))
        #expect(DeckKeyOpenFileConfiguration.securityScopedBookmarkResolutionOptions.contains(.withSecurityScope))
    }

    @Test func openFolderConfigurationPersistsBookmarkData() throws {
        let bookmarkData = try #require("bookmark-data".data(using: .utf8))
        let backgroundPNGData = Self.solidColorIconPNGData(color: .systemGreen)
        let configuration = Self.folderConfiguration(
            path: "/Users/ibobby/Documents",
            bookmarkData: bookmarkData,
            name: "下载",
            backgroundPNGData: backgroundPNGData
        )

        let encoded = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(DeckKeyOpenFolderConfiguration.self, from: encoded)

        #expect(restored.path == "/Users/ibobby/Documents")
        #expect(restored.bookmarkData == bookmarkData)
        #expect(restored.name == "下载")
        #expect(restored.backgroundPNGData == backgroundPNGData)
        #expect(restored.displayName == "下载")
        #expect(!restored.needsReselection)
        #expect(restored.canOpen)
    }

    @Test func openFileConfigurationPersistsBookmarkData() throws {
        let bookmarkData = try #require("bookmark-data".data(using: .utf8))
        let iconPNGData = Self.solidColorIconPNGData(color: .systemBlue)
        let blurredIconPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let configuration = Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            bookmarkData: bookmarkData,
            name: "报告",
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData,
            usesBlurredIcon: true
        )

        let encoded = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(DeckKeyOpenFileConfiguration.self, from: encoded)

        #expect(restored.path == "/Users/ibobby/Documents/report.pdf")
        #expect(restored.bookmarkData == bookmarkData)
        #expect(restored.name == "报告")
        #expect(restored.iconPNGData == iconPNGData)
        #expect(restored.blurredIconPNGData == blurredIconPNGData)
        #expect(restored.usesBlurredIcon)
        #expect(restored.selectedIconPNGData == blurredIconPNGData)
        #expect(restored.displayName == "报告")
        #expect(!restored.needsReselection)
        #expect(restored.canOpen)
    }

    @Test func openWebPageConfigurationPersistsTitleAndIconSeparatelyFromCustomDisplayName() throws {
        let iconSnapshot = FileIconSnapshotData(
            iconPNGData: Self.solidColorIconPNGData(color: .systemBlue),
            blurredIconPNGData: Self.solidColorIconPNGData(color: .systemRed)
        )
        let configuration = DeckKeyOpenWebPageConfiguration(
            urlString: " example.com ",
            title: " Example Site ",
            iconSnapshot: iconSnapshot,
            visual: DeckKeyVisualConfiguration(
                name: " 自定义名称 ",
                backgroundPNGData: iconSnapshot.iconPNGData,
                blurredBackgroundPNGData: iconSnapshot.blurredIconPNGData,
                usesBlurredBackground: true
            )
        )

        let encoded = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(DeckKeyOpenWebPageConfiguration.self, from: encoded)

        #expect(restored.urlString == "example.com")
        #expect(restored.title == "Example Site")
        #expect(restored.visual.name.isEmpty)
        #expect(restored.displayName == "Example Site")
        #expect(restored.iconPNGData == iconSnapshot.iconPNGData)
        #expect(restored.blurredIconPNGData == iconSnapshot.blurredIconPNGData)
        #expect(restored.usesBlurredIcon)
        #expect(restored.canOpen)
        #expect(restored.url?.absoluteString == "https://example.com")

        let legacyData = Data("""
        {
          "urlString": "https://example.com",
          "visual": {
            "name": "Legacy Title",
            "backgroundPNGData": "\(iconSnapshot.iconPNGData.base64EncodedString())",
            "blurredBackgroundPNGData": "\(iconSnapshot.blurredIconPNGData.base64EncodedString())"
          }
        }
        """.utf8)
        let legacyRestored = try JSONDecoder().decode(DeckKeyOpenWebPageConfiguration.self, from: legacyData)

        #expect(legacyRestored.title == "Legacy Title")
        #expect(legacyRestored.visual.name.isEmpty)
        #expect(legacyRestored.displayName == "Legacy Title")
    }

    @Test func webPageMetadataFetcherRejectsOversizedOrUnexpectedResponses() async throws {
        let iconURL = try #require(URL(string: "https://example.com/favicon.ico"))
        WebPageMetadataURLProtocol.setStubs([
            try #require(URL(string: "https://example.com/oversized")): WebPageMetadataURLProtocol.Stub(
                statusCode: 200,
                mimeType: "text/html",
                contentLength: 10_000,
                data: Data("<title>Too Large</title>".utf8)
            ),
            try #require(URL(string: "https://example.com/plain")): WebPageMetadataURLProtocol.Stub(
                statusCode: 200,
                mimeType: "text/plain",
                data: Data("<title>Wrong Type</title>".utf8)
            ),
            try #require(URL(string: "https://example.com/ok")): WebPageMetadataURLProtocol.Stub(
                statusCode: 200,
                mimeType: "text/html",
                data: Data("<title>Example Site</title>".utf8)
            ),
            iconURL: WebPageMetadataURLProtocol.Stub(
                statusCode: 200,
                mimeType: "text/plain",
                data: Data("not an icon".utf8)
            ),
        ])
        defer {
            WebPageMetadataURLProtocol.setStubs([:])
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = WebPageMetadataFetcher(
            urlSession: URLSession(configuration: configuration),
            maximumHTMLBytes: 32,
            maximumIconBytes: 8
        )

        #expect(await fetcher.fetchMetadata(for: "https://example.com/oversized") == nil)
        #expect(await fetcher.fetchMetadata(for: "https://example.com/plain") == nil)
        #expect(await fetcher.fetchMetadata(for: "https://example.com/ok") == WebPageMetadata(title: "Example Site", iconSnapshot: nil))
    }

    @Test func fileIconSnapshotStoresDirectAndBlurredLongEdge512ImagesWithoutUpscaling() throws {
        let largeIcon = Self.twoToneIconImage(size: NSSize(width: 800, height: 400))
        let largeSnapshot = try #require(FileIconSnapshot.snapshotData(for: largeIcon))
        let largeDirectImage = try #require(NSBitmapImageRep(data: largeSnapshot.iconPNGData))
        let largeBlurredImage = try #require(NSBitmapImageRep(data: largeSnapshot.blurredIconPNGData))

        #expect(max(largeDirectImage.pixelsWide, largeDirectImage.pixelsHigh) == 512)
        #expect(max(largeBlurredImage.pixelsWide, largeBlurredImage.pixelsHigh) == 512)
        #expect(largeSnapshot.iconPNGData != largeSnapshot.blurredIconPNGData)

        let icon = Self.twoToneIconImage()
        let snapshot = try #require(FileIconSnapshot.snapshotData(for: icon))
        let directImage = try #require(NSBitmapImageRep(data: snapshot.iconPNGData))
        let blurredImage = try #require(NSBitmapImageRep(data: snapshot.blurredIconPNGData))

        #expect(directImage.pixelsWide == 80)
        #expect(directImage.pixelsHigh == 40)
        #expect(blurredImage.pixelsWide == 80)
        #expect(blurredImage.pixelsHigh == 40)
        #expect(snapshot.iconPNGData != snapshot.blurredIconPNGData)
    }

    @Test func defaultBackgroundFunctionsCreateInstanceSnapshotsAndClearThemOnDeletion() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        var capturedBackgrounds: [DeckKeyFunction: Data] = [:]
        let cases: [(DeckKeyFunction, Int)] = [
            (.openFolder, 2),
            (.openWebPage, 3),
            (.connectSMBServer, 4),
            (.genshinStatus, 5),
            (.starRailStatus, 6),
            (.zenlessZoneStatus, 7),
            (.pageFolder, 8),
        ]

        for (function, keyID) in cases {
            let didAssign = state.assign(function, to: keyID)
            #expect(didAssign)
            let configuration = try #require(state.configuration(for: keyID))
            let directBackground = try #require(configuration.defaultButtonBackgroundPNGData)
            let blurredBackground = try #require(configuration.defaultButtonBlurredBackgroundPNGData)
            capturedBackgrounds[function] = directBackground

            #expect(!configuration.visual.hasCustomBackground)
            #expect(directBackground != blurredBackground)
            let didEnableBlur = state.setButtonVisualBlurEnabled(true, for: keyID)
            #expect(didEnableBlur)
            #expect(state.display(for: layout.keys[keyID - 1]).buttonVisualContent.backgroundPNGData == blurredBackground)

            let didClearFunction = state.clearFunction(keyID: keyID)
            #expect(didClearFunction)
            let clearedConfiguration = try #require(state.configuration(for: keyID))
            #expect(clearedConfiguration.function == .none)
            #expect(clearedConfiguration.defaultButtonBackgroundPNGData == nil)
            #expect(clearedConfiguration.defaultButtonBlurredBackgroundPNGData == nil)
        }

        #expect(capturedBackgrounds[.pageFolder] != capturedBackgrounds[.openFolder])
    }

    @Test func defaultBackgroundBlurAndDimmingAreIndependentPerInstance() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.connectSMBServer, to: 2)
        state.assign(.connectSMBServer, to: 3)
        let firstDirectBackground = try #require(state.configuration(for: 2)?.defaultButtonBackgroundPNGData)
        let firstBlurredBackground = try #require(state.configuration(for: 2)?.defaultButtonBlurredBackgroundPNGData)
        let secondDirectBackground = try #require(state.configuration(for: 3)?.defaultButtonBackgroundPNGData)

        let didEnableBlur = state.setButtonVisualBlurEnabled(true, for: 2)
        let didDisableDimming = state.setButtonVisualDimmingEnabled(false, for: 3)
        #expect(didEnableBlur)
        #expect(didDisableDimming)

        let firstDisplay = state.display(for: layout.keys[1])
        let secondDisplay = state.display(for: layout.keys[2])

        #expect(firstDisplay.buttonVisualContent.backgroundPNGData == firstBlurredBackground)
        #expect(firstDisplay.buttonVisualContent.backgroundPNGData != firstDirectBackground)
        #expect(firstDisplay.buttonVisualContent.dimsBackground)
        #expect(secondDisplay.buttonVisualContent.backgroundPNGData == secondDirectBackground)
        #expect(!secondDisplay.buttonVisualContent.dimsBackground)
    }

    @Test func codexUsageDefaultBackgroundStartsBlurredAndDimmed() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        let didAssignCodexUsage = state.assign(.codexUsage, to: 2)
        #expect(didAssignCodexUsage)
        var configuration = try #require(state.configuration(for: 2))
        let directBackground = try #require(configuration.defaultButtonBackgroundPNGData)
        let blurredBackground = try #require(configuration.defaultButtonBlurredBackgroundPNGData)

        #expect(directBackground != blurredBackground)
        #expect(configuration.visual.usesBlurredBackground)
        #expect(configuration.visual.dimsBackground)
        #expect(configuration.selectedButtonBackgroundPNGData == blurredBackground)

        configuration.visual.usesBlurredBackground = false
        configuration.visual.dimsBackground = false
        configuration.refreshDefaultButtonBackgroundSnapshot()

        #expect(!configuration.visual.usesBlurredBackground)
        #expect(!configuration.visual.dimsBackground)
        #expect(configuration.defaultButtonBackgroundPNGData != nil)
        #expect(configuration.defaultButtonBlurredBackgroundPNGData != nil)

        let didAssignZcodeUsage = state.assign(.zcodeUsage, to: 3)
        #expect(didAssignZcodeUsage)
        let zcodeConfiguration = try #require(state.configuration(for: 3))
        #expect(zcodeConfiguration.defaultButtonBackgroundPNGData != nil)
        #expect(zcodeConfiguration.defaultButtonBlurredBackgroundPNGData != nil)
        #expect(zcodeConfiguration.visual.usesBlurredBackground)
        #expect(zcodeConfiguration.visual.dimsBackground)
        #expect(zcodeConfiguration.defaultButtonBackgroundPNGData != directBackground)
        #expect(zcodeConfiguration.defaultButtonBlurredBackgroundPNGData != blurredBackground)
        let zcodeImage = try #require(NSImage(named: "ZcodeUsageBackground"))
        let zcodeBlurredImage = try #require(NSImage(named: "ZcodeUsageBackgroundBlurred"))
        #expect(zcodeConfiguration.defaultButtonBackgroundPNGData == FileIconSnapshot.pngData(for: zcodeImage))
        #expect(zcodeConfiguration.selectedButtonBackgroundPNGData == FileIconSnapshot.pngData(for: zcodeBlurredImage))
    }

    @Test func zcodePreRenderedBackgroundKeepsOriginalBrightnessForDimmingToggle() throws {
        let image = NSImage(size: NSSize(width: 32, height: 32))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        image.unlockFocus()

        let brightData = try #require(FileIconSnapshot.pngData(for: image))
        let brightImage = try #require(NSBitmapImageRep(data: brightData))
        let brightColor = try #require(brightImage.colorAt(x: 16, y: 16)?.usingColorSpace(.deviceRGB))

        #expect(brightColor.redComponent > 0.9)
        #expect(abs(brightColor.redComponent - brightColor.greenComponent) < 0.01)
        #expect(abs(brightColor.greenComponent - brightColor.blueComponent) < 0.01)
    }

    @Test func buttonDimmingUsesSharedDefaultAndZcodeOverride() throws {
        let defaultVisual = DeckKeyVisualConfiguration()
        #expect(defaultVisual.dimmingPercent == 38)
        #expect(defaultVisual.backgroundOpacityPercent == 62)
        #expect(defaultVisual.dimsBackground)

        var adjustedVisual = defaultVisual
        adjustedVisual.backgroundOpacityPercent = 0
        #expect(adjustedVisual.dimmingPercent == 100)
        adjustedVisual.backgroundOpacityPercent = 100
        #expect(adjustedVisual.dimmingPercent == 0)

        var state = DeckGridInteractionState(layout: .h200Prototype)
        let didAssignCodexUsage = state.assign(.codexUsage, to: 2)
        #expect(didAssignCodexUsage)
        #expect(state.configuration(for: 2)?.visual.dimmingPercent == 38)
        let didAssignZcodeUsage = state.assign(.zcodeUsage, to: 3)
        #expect(didAssignZcodeUsage)
        #expect(state.configuration(for: 3)?.visual.dimmingPercent == 20)
        #expect(state.configuration(for: 3)?.visual.backgroundOpacityPercent == 80)
    }

    @Test func buttonBlurSliderMapsPercentToRadiusAndMigratesLegacyEnabledState() throws {
        var visual = DeckKeyVisualConfiguration(blurPercent: 0)
        #expect(visual.blurPercent == 0)
        #expect(visual.blurRadius == 0)

        visual.blurPercent = 100
        #expect(visual.blurRadius == 30)

        let legacyData = Data("{\"name\":\"\",\"usesBlurredBackground\":true}".utf8)
        let migrated = try JSONDecoder().decode(DeckKeyVisualConfiguration.self, from: legacyData)
        #expect(migrated.blurPercent == DeckKeyVisualConfiguration.defaultBlurPercent)
        #expect(migrated.blurRadius == 14)
    }

    @Test func connectSMBServerFunctionDisplaysNameAndPersistsNormalizedAddress() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.connectSMBServer, to: 5)
        state.setSMBServerAddress("smb://server.local/share", for: 5)
        state.setSMBServerName("素材库", for: 5)
        let display = state.display(for: layout.keys[4])

        #expect(display.title == "素材库")
        #expect(display.subtitle == "server.local/share")
        #expect(display.smbServerButtonContent?.displayName == "素材库")
        #expect(state.smbServerAddress(for: 5) == "server.local/share")
        #expect(state.configuration(for: 5)?.buttonVisualConfiguration?.name == "素材库")
        #expect(state.configuration(for: 5)?.smbServer.fullURLString == "smb://server.local/share")
    }

    @Test func smbServerAddressRejectsUserinfoAndDropsLegacyPlaintextCredential() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.connectSMBServer, to: 5)
        let didSetValidAddress = state.setSMBServerAddress("nas.local/media", for: 5)

        let didAcceptUserinfo = state.setSMBServerAddress("alice:secret@nas.local/media", for: 5)
        let didAcceptEncodedUserinfo = state.setSMBServerAddress(
            "alice%3Asecret%40nas.local/media",
            for: 5
        )
        let didAcceptDoubleEncodedUserinfo = state.setSMBServerAddress(
            "alice%253Asecret%2540nas.local/media",
            for: 5
        )
        let decoded = try JSONDecoder().decode(
            DeckKeySMBServerConfiguration.self,
            from: Data(#"{"address":"alice:secret@nas.local/media"}"#.utf8)
        )
        let encoded = try JSONEncoder().encode(decoded)
        let encodedJSON = try #require(String(data: encoded, encoding: .utf8))

        #expect(didSetValidAddress)
        #expect(!didAcceptUserinfo)
        #expect(!didAcceptEncodedUserinfo)
        #expect(!didAcceptDoubleEncodedUserinfo)
        #expect(state.smbServerAddress(for: 5) == "nas.local/media")
        #expect(DeckKeySMBServerConfiguration(address: "alice:secret@nas.local/media").address.isEmpty)
        #expect(DeckKeySMBServerConfiguration(address: "alice%3Asecret%40nas.local/media").address.isEmpty)
        #expect(DeckKeySMBServerConfiguration.validatedAddress("nas.local:445/media") == "nas.local:445/media")
        #expect(DeckKeySMBServerConfiguration.validatedAddress("[fe80::1]:445/media") == "[fe80::1]:445/media")
        #expect(DeckKeySMBServerConfiguration.validatedAddress("nas.local:0/media") == nil)
        #expect(DeckKeySMBServerConfiguration.validatedAddress("nas.local:65536/media") == nil)
        #expect(DeckKeySMBServerConfiguration.validatedAddress("nas.local:/media") == nil)
        #expect(decoded.address.isEmpty)
        #expect(!encodedJSON.contains("alice"))
        #expect(!encodedJSON.contains("secret"))
    }

    @Test func displayNameCommitCanAvoidChangingCurrentSelection() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.openFolder, to: 4)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 4)
        state.assign(.connectSMBServer, to: 5)
        state.setSMBServerAddress("nas.local/media", for: 5)
        state.assign(.openFile, to: 6)
        state.setFileConfiguration(Self.fileConfiguration(path: "/Users/ibobby/Documents/report.pdf"), for: 6)
        state.select(keyID: 2)

        state.setFolderName(" 资料 ", for: 4, selectsKey: false)
        state.setSMBServerName(" NAS ", for: 5, selectsKey: false)
        state.setFileName(" 报告 ", for: 6, selectsKey: false)

        #expect(state.selectedKeyID == 2)
        #expect(state.configuration(for: 4)?.buttonVisualConfiguration?.name == "资料")
        #expect(state.configuration(for: 5)?.buttonVisualConfiguration?.name == "NAS")
        #expect(state.configuration(for: 6)?.buttonVisualConfiguration?.name == "报告")
    }

    @Test func buttonVisualNameCommitTargetsEditedPageAfterReturn() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let folderKey = try #require(layout.keys.first { $0.id == 3 })

        let didAssignFolder = state.assign(.pageFolder, to: 3)
        #expect(didAssignFolder)
        let childPageID = try #require(state.pageID(for: 3))
        let didEnterFolder = state.enterPageFolder(keyID: 3)
        #expect(didEnterFolder)
        state.select(keyID: 3)
        let didPreviewChildName = state.setButtonVisualName("子页名称", for: 3)
        #expect(didPreviewChildName)
        #expect(state.buttonVisualConfiguration(for: 3)?.name == "子页名称")

        let didReturnToRoot = state.goBackPage()
        #expect(didReturnToRoot)
        #expect(state.currentPageID == DeckGridInteractionState.rootPageID)
        #expect(state.display(for: folderKey).pageFolderButtonContent?.displayName == "功能夹")

        let didCommitToChildPage = state.setButtonVisualName(
            "子页名称",
            for: 3,
            pageID: childPageID,
            selectsKey: false
        )
        #expect(didCommitToChildPage)
        #expect(state.display(for: folderKey).pageFolderButtonContent?.displayName == "功能夹")
        #expect(state.selectedKeyID == 1)
        #expect(
            state.persistedPages
                .first { $0.id == childPageID }?
                .configurations[3]?
                .buttonVisualConfiguration?.name == "子页名称"
        )
    }

    @Test func legacyBrightnessKeyFunctionIsNormalizedToNoFunction() {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(
            layout: layout,
            configurations: [
                6: DeckKeyConfiguration(function: .brightness),
            ]
        )
        let display = state.display(for: layout.keys[5])
        let didBeginPress = state.beginPress(keyID: 6)

        #expect(state.configuration(for: 6)?.function == DeckKeyFunction.none)
        #expect(!didBeginPress)
        #expect(display.title.isEmpty)
        #expect(display.subtitle.isEmpty)
    }

    @Test func userDefaultsStoreRestoresSavedKeyConfiguration() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let layout = DeckGridLayout.h200Prototype
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            brightnessStorageKey: "brightness",
            brightnessFollowStorageKey: "brightnessFollow"
        )
        var state = DeckGridInteractionState(layout: layout)
        state.setTallyDefaultValue(6, for: 3)
        state.triggerShortPress(keyID: 3)
        state.clearFunction(keyID: 8)
        state.assign(.openFolder, to: 9)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 9)
        state.assign(.connectSMBServer, to: 10)
        state.setSMBServerAddress("smb://nas.local/media", for: 10)
        state.setSMBServerName("NAS", for: 10)
        state.assign(.openFile, to: 11)
        state.setFileConfiguration(Self.fileConfiguration(path: "/Users/ibobby/Documents/report.pdf"), for: 11)
        state.setFileName("报告", for: 11)

        store.saveInteractionState(state, for: layout)
        store.saveBrightnessPercent(140)
        store.saveFollowsBuiltInDisplayBrightness(true)

        let restored = try #require(store.loadInteractionState(for: layout))
        #expect(restored.tallyDefaultValue(for: 3) == 6)
        #expect(restored.tallyValue(for: 3) == 7)
        #expect(restored.configuration(for: 8)?.function == DeckKeyFunction.none)
        #expect(restored.configuration(for: 9)?.function == DeckKeyFunction.openFolder)
        #expect(restored.folderPath(for: 9) == "/Users/ibobby/Documents")
        #expect(restored.openFolderConfiguration(for: 9).bookmarkData == Data("bookmark".utf8))
        #expect(restored.configuration(for: 10)?.function == DeckKeyFunction.connectSMBServer)
        #expect(restored.smbServerAddress(for: 10) == "nas.local/media")
        #expect(restored.configuration(for: 10)?.buttonVisualConfiguration?.name == "NAS")
        #expect(restored.configuration(for: 11)?.function == DeckKeyFunction.openFile)
        #expect(restored.filePath(for: 11) == "/Users/ibobby/Documents/report.pdf")
        #expect(restored.openFileConfiguration(for: 11).bookmarkData == Data("bookmark".utf8))
        #expect(restored.configuration(for: 11)?.buttonVisualConfiguration?.name == "报告")
        #expect(store.loadBrightnessPercent() == 100)
        #expect(store.loadFollowsBuiltInDisplayBrightness())
        #expect(restored.pressedKeyIDs.isEmpty)
        #expect(restored.selectedKeyID == 1)
    }

    @Test func refreshSnapshotsRoundTripWithSuccessfulTimestamp() throws {
        let refreshedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let newAPIResult = NewAPIModelAvailabilityResult.success(
            data: NewAPIModelAvailabilityData(
                modelName: "gpt-5.6-sol",
                groups: [
                    NewAPIModelAvailabilityGroup(
                        group: "pool-a",
                        successRate: 78.5,
                        series: [
                            NewAPIModelAvailabilitySeriesPoint(timestamp: 1, successRate: 72),
                            NewAPIModelAvailabilitySeriesPoint(timestamp: 2, successRate: 85),
                        ]
                    ),
                ]
            )
        )
        let configuration = DeckKeyNewAPIModelAvailabilityConfiguration(
            baseURL: "https://api.example.com",
            modelName: "gpt-5.6-sol",
            selectedGroup: "pool-a",
            lastResult: newAPIResult,
            lastSuccessfulRefreshAt: refreshedAt
        )

        let encoded = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(
            DeckKeyNewAPIModelAvailabilityConfiguration.self,
            from: encoded
        )

        #expect(restored.lastResult == newAPIResult)
        #expect(restored.lastSuccessfulRefreshAt == refreshedAt)

        var failedConfiguration = configuration
        failedConfiguration.lastResult = .networkError("暂时不可用")
        let failedEncoded = try JSONEncoder().encode(failedConfiguration)
        let failedRestored = try JSONDecoder().decode(
            DeckKeyNewAPIModelAvailabilityConfiguration.self,
            from: failedEncoded
        )
        #expect(failedRestored.lastResult == newAPIResult)
        #expect(failedRestored.lastSuccessfulSnapshot == newAPIResult)
        #expect(failedRestored.lastSuccessfulRefreshAt == refreshedAt)
    }

    @Test func refreshResumeDecisionPreservesOriginalTimeline() {
        let refreshedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let interval: TimeInterval = 2 * 60 * 60

        #expect(
            DeckRefreshResumeDecision.resolve(
                lastSuccessfulRefreshAt: refreshedAt,
                hasSnapshot: true,
                interval: interval,
                now: refreshedAt.addingTimeInterval(60 * 60 + 60)
            ) == .wait(60 * 60 - 60)
        )
        #expect(
            DeckRefreshResumeDecision.resolve(
                lastSuccessfulRefreshAt: refreshedAt,
                hasSnapshot: true,
                interval: interval,
                now: refreshedAt.addingTimeInterval(interval)
            ) == .refreshNow
        )
        #expect(
            DeckRefreshResumeDecision.resolve(
                lastSuccessfulRefreshAt: nil,
                hasSnapshot: false,
                interval: interval,
                now: refreshedAt
            ) == .refreshNow
        )
        #expect(
            DeckRefreshResumeDecision.resolve(
                lastSuccessfulRefreshAt: refreshedAt,
                hasSnapshot: false,
                interval: interval,
                now: refreshedAt.addingTimeInterval(60)
            ) == .refreshNow
        )
    }

    @Test func legacyRefreshConfigurationDefaultsSnapshotAndTimestampToNil() throws {
        let legacyPayload = Data("""
        {
          "instanceID": "legacy",
          "baseURL": "https://api.example.com",
          "refreshInterval": 30,
          "modelName": "gpt-5.6-sol",
          "selectedGroup": "pool-a",
          "customServiceName": "",
          "customGroupName": ""
        }
        """.utf8)

        let restored = try JSONDecoder().decode(
            DeckKeyNewAPIModelAvailabilityConfiguration.self,
            from: legacyPayload
        )

        #expect(restored.aggregationBin == .hour)
        #expect(restored.lastResult == nil)
        #expect(restored.lastSuccessfulRefreshAt == nil)
        #expect(restored.groupListState == .idle)
    }

    @Test func sub2APISnapshotSurvivesLaterNetworkError() throws {
        let successful = Sub2APIBalanceResult.success(remaining: 88.5)
        var configuration = DeckKeySub2APIBalanceConfiguration(
            baseURL: "https://api.example.com",
            lastResult: successful,
            lastSuccessfulRefreshAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        configuration.lastResult = .networkError("离线")

        let restored = try JSONDecoder().decode(
            DeckKeySub2APIBalanceConfiguration.self,
            from: JSONEncoder().encode(configuration)
        )

        #expect(restored.lastResult == successful)
        #expect(restored.lastSuccessfulSnapshot == successful)
        #expect(restored.lastSuccessfulRefreshAt != nil)
    }

    @Test func userDefaultsStoreMigratesLegacyFlatConfigurationToRootPage() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let store = UserDefaultsDeckConfigurationStore(defaults: defaults, storageKey: storageKey)
        let legacyData = Data("""
        {
          "version": 1,
          "layoutIdentifier": "h200Prototype",
          "keys": [
            {
              "id": 3,
              "configuration": {
                "function": "openFolder",
                "openFolder": {
                  "path": "/Users/ibobby/Documents",
                  "bookmarkData": "Ym9va21hcms=",
                  "name": "文档"
                }
              }
            }
          ]
        }
        """.utf8)
        defaults.set(legacyData, forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(restored.currentPageID == DeckGridInteractionState.rootPageID)
        #expect(restored.navigationPathTitles == ["1"])
        #expect(restored.rootPageNavigationItems.map(\.title) == ["1"])
        #expect(restored.configuration(for: 3)?.function == .openFolder)
        #expect(restored.openFolderConfiguration(for: 3).name == "文档")
        #expect(restored.configuration(for: 3)?.buttonVisualConfiguration?.name == "文档")
    }

    @Test func userDefaultsStorePersistsPageTreeAndRestoresToRootPage() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let layout = DeckGridLayout.h200Prototype
        let store = UserDefaultsDeckConfigurationStore(defaults: defaults, storageKey: "deckConfiguration")
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.pageFolder, to: 2)
        state.enterPageFolder(keyID: 2)
        state.assign(.openFolder, to: 4)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents/Nested"), for: 4)

        store.saveInteractionState(state, for: layout)
        var restored = try #require(store.loadInteractionState(for: layout))

        #expect(restored.currentPageID == DeckGridInteractionState.rootPageID)
        #expect(restored.navigationPathTitles == ["1"])
        #expect(restored.configuration(for: 2)?.function == .pageFolder)
        let didEnterRestoredPage = restored.enterPageFolder(keyID: 2)
        #expect(didEnterRestoredPage)
        #expect(restored.configuration(for: 13)?.function == .pageBack)
        #expect(restored.configuration(for: 4)?.function == .openFolder)
        #expect(restored.folderPath(for: 4) == "/Users/ibobby/Documents/Nested")
    }

    @Test func userDefaultsStorePersistsRootPageOrderAndFolderTree() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let layout = DeckGridLayout.h200Prototype
        let store = UserDefaultsDeckConfigurationStore(defaults: defaults, storageKey: "deckConfiguration")
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFolder, to: 2)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents/Root1"), for: 2)
        let didAddSecondPage = state.addRootPageAfterCurrent()
        #expect(didAddSecondPage)
        state.assign(.pageFolder, to: 3)
        let pageFolderID = try #require(state.pageID(for: 3))
        let didEnterPageFolder = state.enterPageFolder(keyID: 3)
        #expect(didEnterPageFolder)
        state.assign(.openFolder, to: 4)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents/Nested"), for: 4)

        store.saveInteractionState(state, for: layout)
        var restored = try #require(store.loadInteractionState(for: layout))

        #expect(restored.currentPageID == DeckGridInteractionState.rootPageID)
        #expect(restored.rootPageNavigationItems.map(\.title) == ["1", "2"])
        #expect(restored.configuration(for: 2)?.function == .openFolder)
        let didGoToSecondPage = restored.goToNextRootPage()
        #expect(didGoToSecondPage)
        #expect(restored.currentRootPageIndex == 1)
        #expect(restored.configuration(for: 3)?.function == .pageFolder)
        #expect(restored.pageID(for: 3) == pageFolderID)
        let didEnterRestoredPageFolder = restored.enterPageFolder(keyID: 3)
        #expect(didEnterRestoredPageFolder)
        #expect(restored.configuration(for: 4)?.function == .openFolder)
        #expect(restored.folderPath(for: 4) == "/Users/ibobby/Documents/Nested")
    }

    @Test func userDefaultsStoreClearsOnlyKeyContainingUnknownConfigurationValue() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "unknown-key-owned-credential"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("must-be-deleted", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let payload = Data(#"{"version":2,"layoutIdentifier":"h200Prototype","pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"futureFunction","sub2API":{"credentialID":"unknown-key-owned-credential"}}},{"id":4,"configuration":{"function":"openWebPage","openWebPage":{"urlString":"https://example.com"}}}]}],"rootPageIDs":["root"]}"#.utf8)
        defaults.set(payload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))

        #expect(restored.configuration(for: 3)?.function == DeckKeyFunction.none)
        #expect(restored.configuration(for: 4)?.function == .openWebPage)
        #expect(restored.configuration(for: 5)?.function == .tally)
        let sanitizedData = try #require(defaults.data(forKey: storageKey))
        #expect(!String(decoding: sanitizedData, as: UTF8.self).contains("futureFunction"))
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
    }

    @Test func userDefaultsStoreDeletesMalformedConfigurationThatMayContainPlaintextCredential() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "malformed-orphan"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("must-be-deleted", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let malformedPayload = Data(#"{"version":2,"layoutIdentifier":"h200Prototype","pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"must-not-remain"}}}]}],"rootPageIDs":"wrong-type"}"#.utf8)
        defaults.set(malformedPayload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func userDefaultsStoreDeletesMalformedSupportedVersionWithoutPlaintext() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "supported-malformed-owned"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("must-be-deleted", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let malformedPayload = Data(#"{"version":2,"layoutIdentifier":"h200Prototype","pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"credentialID":"supported-malformed-owned"}}}]}],"rootPageIDs":"wrong-type"}"#.utf8)
        defaults.set(malformedPayload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func userDefaultsStoreDeletesUnsupportedVersionContainingPlaintextCredential() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "unsupported-orphan"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("must-be-deleted", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let unsupportedPayload = Data(#"{"version":99,"layoutIdentifier":"h200Prototype","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"must-not-remain"}}}],"pages":[],"rootPageIDs":[]}"#.utf8)
        defaults.set(unsupportedPayload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func userDefaultsStoreDeletesUndecodableFutureVersionContainingSMBPlaintextCredential() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "future-smb-orphan"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("must-be-deleted", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let unsupportedPayload = Data(#"{"version":99,"layoutIdentifier":"h200Prototype","pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"connectSMBServer","smbServer":{"address":"alice%3Asecret%40nas.local/media"}}}]}],"rootPageIDs":{"future":"root"}}"#.utf8)
        defaults.set(unsupportedPayload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func userDefaultsStorePreservesSameLayoutPayloadWithUnknownVersion() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "future-version-owned"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("keep-secret", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let payload = Data(#"{"version":99,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"credentialID":"future-version-owned"}}}]}],"rootPageIDs":["root"],"futureField":true}"#.utf8)
        defaults.set(payload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == payload)
        #expect(credentials.savedBearerKeys[credentialID] == "keep-secret")
        #expect(credentials.deletedCredentialIDs.isEmpty)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
    }

    @Test func userDefaultsStorePreservesUndecodableSameLayoutPayloadWithUnknownVersion() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "future-schema-owned"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("keep-secret", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let payload = Data(#"{"version":99,"layoutIdentifier":"h200Prototype","keys":[],"pages":[],"rootPageIDs":{"future":"root"},"credentialID":"future-schema-owned"}"#.utf8)
        defaults.set(payload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == payload)
        #expect(credentials.savedBearerKeys[credentialID] == "keep-secret")
        #expect(credentials.deletedCredentialIDs.isEmpty)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
    }

    @Test func userDefaultsStoreRetriesIndexedCredentialCleanupWhenConfigurationIsAbsent() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "retry-orphan"
        let credentials = FakeSub2APICredentialStore(deleteError: .keychain(errSecInteractionNotAllowed))
        try credentials.saveBearerKey("retry-secret", credentialID: credentialID)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(credentials.savedBearerKeys[credentialID] == "retry-secret")
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])

        credentials.setDeleteError(nil)
        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func userDefaultsStorePreservesValidConfigurationForDifferentLayout() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "different-layout-owned"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("keep-secret", credentialID: credentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let differentLayoutPayload = Data(#"{"version":2,"layoutIdentifier":"future-layout","keys":[],"pages":[],"rootPageIDs":[]}"#.utf8)
        defaults.set(differentLayoutPayload, forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == differentLayoutPayload)
        #expect(credentials.savedBearerKeys[credentialID] == "keep-secret")
        #expect(credentials.deletedCredentialIDs.isEmpty)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
    }

    @Test func userDefaultsStoreMigratesLegacyPlaintextCredentialForDifferentLayout() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"future-layout","keys":[],"pages":[{"id":"root","keys":[{"id":99,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"foreign-legacy-secret"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))
        let credentialID = try #require(credentials.savedBearerKeys.first?.key)

        #expect(rewrittenJSON.contains(#""layoutIdentifier":"future-layout""#))
        #expect(!rewrittenJSON.contains("foreign-legacy-secret"))
        #expect(!rewrittenJSON.contains("bearerKey"))
        #expect(credentials.savedBearerKeys[credentialID] == "foreign-legacy-secret")
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
    }

    @Test func userDefaultsStoreMigratesBalanceOnlyLegacyPlaintextCredentialForDifferentLayout() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let existingCredentialID = "existing-pool-credential"
        try credentials.saveBearerKey("existing-pool-secret", credentialID: existingCredentialID)
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"future-layout","keys":[],"pages":[{"id":"root","keys":[{"id":99,"configuration":{"function":"sub2APIBalance","sub2API":{"credentialID":"existing-pool-credential"},"sub2APIBalance":{"bearerKey":"balance-legacy-secret"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))
        let balanceCredentialID = try #require(
            credentials.savedBearerKeys.first { $0.value == "balance-legacy-secret" }?.key
        )
        let root = try #require(JSONSerialization.jsonObject(with: rewrittenData) as? [String: Any])
        let pages = try #require(root["pages"] as? [[String: Any]])
        let keys = try #require(pages.first?["keys"] as? [[String: Any]])
        let configuration = try #require(keys.first?["configuration"] as? [String: Any])
        let pool = try #require(configuration["sub2API"] as? [String: Any])
        let balance = try #require(configuration["sub2APIBalance"] as? [String: Any])

        #expect(root["layoutIdentifier"] as? String == "future-layout")
        #expect(!rewrittenJSON.contains("balance-legacy-secret"))
        #expect(!rewrittenJSON.contains("bearerKey"))
        #expect(pool["credentialID"] as? String == existingCredentialID)
        #expect(balance["credentialID"] as? String == balanceCredentialID)
        #expect(credentials.savedBearerKeys[existingCredentialID] == "existing-pool-secret")
        #expect(credentials.savedBearerKeys[balanceCredentialID] == "balance-legacy-secret")
        #expect(
            defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs")
                == [balanceCredentialID, existingCredentialID].sorted()
        )
    }

    @Test func userDefaultsStoreSanitizesLegacySMBCredentialForDifferentKnownLayout() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore()
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"future-layout","keys":[],"pages":[{"id":"root","keys":[{"id":99,"configuration":{"function":"connectSMBServer","smbServer":{"address":"alice:secret@nas.local/media"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(rewrittenJSON.contains(#""layoutIdentifier":"future-layout""#))
        #expect(!rewrittenJSON.contains("alice"))
        #expect(!rewrittenJSON.contains("secret"))
    }

    @Test func userDefaultsStoreDeletesSensitiveDifferentLayoutPayloadWithUnknownVersion() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore()
        )
        let bearerPayload = Data(#"{"version":99,"layoutIdentifier":"future-layout","keys":[],"pages":[{"id":"root","keys":[{"id":99,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"future-secret"}}}]}],"rootPageIDs":["root"],"futureField":true}"#.utf8)
        defaults.set(bearerPayload, forKey: storageKey)

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)

        let smbPayload = Data(#"{"version":99,"layoutIdentifier":"future-layout","keys":[],"pages":[{"id":"root","keys":[{"id":99,"configuration":{"function":"connectSMBServer","smbServer":{"address":"alice%3Asecret%40nas.local/media"}}}]}],"rootPageIDs":["root"],"futureField":true}"#.utf8)
        defaults.set(smbPayload, forKey: storageKey)

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)
    }

    @Test func userDefaultsStorePreservesNonSensitiveDifferentLayoutPayloadWithUnknownVersion() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore()
        )
        let payload = Data(#"{"version":99,"layoutIdentifier":"future-layout","keys":[],"pages":[],"rootPageIDs":[],"futureField":true}"#.utf8)
        defaults.set(payload, forKey: storageKey)

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == payload)
    }

    @Test func userDefaultsStoreNormalizesDuplicatePersistedKeyIDsWithoutCrashing() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore()
        )
        defaults.set(Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"none"}},{"id":3,"configuration":{"function":"tally","tally":{"defaultValue":7,"value":8}}}]}],"rootPageIDs":["root"]}"#.utf8), forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))

        #expect(restored.configuration(for: 3)?.function == .tally)
        #expect(restored.tallyDefaultValue(for: 3) == 7)
        #expect(restored.tallyValue(for: 3) == 8)
    }

    @Test func userDefaultsStorePrunesCredentialOwnerBeyondRootPageLimit() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let discardedCredentialID = "discarded-root-credential"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("previous-secret", credentialID: discardedCredentialID)
        let initialSaveCallCount = credentials.saveCallCount
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let rootPageIDs = [DeckGridInteractionState.rootPageID]
            + (2...(DeckGridInteractionState.maximumRootPageCount + 1)).map { "root-\($0)" }
        let discardedRootPageID = try #require(rootPageIDs.last)
        var pages: [[String: Any]] = rootPageIDs.map { pageID in
            [
                "id": pageID,
                "keys": [],
            ]
        }
        pages[DeckGridInteractionState.maximumRootPageCount]["keys"] = [
            [
                "id": 3,
                "configuration": [
                    "function": "sub2API",
                    "sub2API": [
                        "credentialID": discardedCredentialID,
                        "bearerKey": "must-not-migrate",
                    ],
                ],
            ],
        ]
        let payload: [String: Any] = [
            "version": 2,
            "layoutIdentifier": DeckGridLayout.h200Prototype.identifier,
            "keys": [],
            "pages": pages,
            "rootPageIDs": rootPageIDs,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: payload), forKey: storageKey)
        defaults.set([discardedCredentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(restored.rootPageCount == DeckGridInteractionState.maximumRootPageCount)
        #expect(Set(restored.persistedPages.map(\.id)) == Set(rootPageIDs.prefix(DeckGridInteractionState.maximumRootPageCount)))
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(credentials.savedBearerKeys[discardedCredentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [discardedCredentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
        #expect(!rewrittenJSON.contains(discardedRootPageID))
        #expect(!rewrittenJSON.contains("must-not-migrate"))
    }

    @Test func userDefaultsStorePrunesOrphanAndCyclicCredentialOwners() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let discardedCredentialIDs = ["orphan-credential", "cycle-a-credential", "cycle-b-credential"]
        let credentials = FakeSub2APICredentialStore()
        for credentialID in discardedCredentialIDs {
            try credentials.saveBearerKey("previous-\(credentialID)", credentialID: credentialID)
        }
        let initialSaveCallCount = credentials.saveCallCount
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"""
        {
          "version": 2,
          "layoutIdentifier": "h200Prototype",
          "keys": [],
          "pages": [
            {"id": "root", "keys": []},
            {"id": "orphan", "parentID": "missing", "keys": [
              {"id": 3, "configuration": {"function": "sub2API", "sub2API": {"credentialID": "orphan-credential", "bearerKey": "must-not-migrate-orphan"}}}
            ]},
            {"id": "cycle-a", "parentID": "cycle-b", "keys": [
              {"id": 2, "configuration": {"function": "pageFolder", "pageFolder": {"pageID": "cycle-b"}}},
              {"id": 3, "configuration": {"function": "sub2API", "sub2API": {"credentialID": "cycle-a-credential", "bearerKey": "must-not-migrate-cycle-a"}}}
            ]},
            {"id": "cycle-b", "parentID": "cycle-a", "keys": [
              {"id": 2, "configuration": {"function": "pageFolder", "pageFolder": {"pageID": "cycle-a"}}},
              {"id": 3, "configuration": {"function": "sub2API", "sub2API": {"credentialID": "cycle-b-credential", "bearerKey": "must-not-migrate-cycle-b"}}}
            ]}
          ],
          "rootPageIDs": ["root"]
        }
        """#.utf8), forKey: storageKey)
        defaults.set(discardedCredentialIDs, forKey: "\(storageKey).sub2APICredentialIDs")

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(restored.persistedPages.map(\.id) == [DeckGridInteractionState.rootPageID])
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(credentials.savedBearerKeys.isEmpty)
        #expect(Set(credentials.deletedCredentialIDs) == Set(discardedCredentialIDs))
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
        #expect(!rewrittenJSON.contains("must-not-migrate"))
        #expect(!rewrittenJSON.contains("cycle-a"))
        #expect(!rewrittenJSON.contains("cycle-b"))
        #expect(!rewrittenJSON.contains("orphan"))
    }

    @Test func userDefaultsStoreKeepsReachablePageCredentialOwner() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let storageKey = "deckConfiguration"
        let credentialID = "reachable-credential"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("previous-secret", credentialID: credentialID)
        let initialSaveCallCount = credentials.saveCallCount
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"""
        {
          "version": 2,
          "layoutIdentifier": "h200Prototype",
          "keys": [],
          "pages": [
            {"id": "root", "keys": [
              {"id": 2, "configuration": {"function": "pageFolder", "pageFolder": {"pageID": "child"}}}
            ]},
            {"id": "child", "parentID": "root", "keys": [
              {"id": 3, "configuration": {"function": "sub2API", "sub2API": {"credentialID": "reachable-credential", "bearerKey": "reachable-secret"}}}
            ]}
          ],
          "rootPageIDs": ["root"]
        }
        """#.utf8), forKey: storageKey)
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        var restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let didEnterChild = restored.enterPageFolder(keyID: 2)
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(Set(restored.persistedPages.map(\.id)) == Set(["root", "child"]))
        #expect(didEnterChild)
        #expect(restored.currentPageID == "child")
        #expect(restored.sub2APIConfiguration(for: 3).credentialID == credentialID)
        #expect(restored.sub2APIConfiguration(for: 3).bearerKey == "reachable-secret")
        #expect(credentials.saveCallCount == initialSaveCallCount + 1)
        #expect(credentials.savedBearerKeys[credentialID] == "reachable-secret")
        #expect(credentials.deletedCredentialIDs.isEmpty)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
        #expect(!rewrittenJSON.contains("reachable-secret"))
    }

    @Test func sub2APIBearerKeyMigratesToPerConfigurationCredentialWithoutPersistingPlaintext() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"baseURL":"api.example.com","targetGroupID":1,"refreshInterval":30,"bearerKey":"legacy-secret"}}}]}],"rootPageIDs":["root"]}"#.utf8), forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let configuration = try #require(restored.configuration(for: 3))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(configuration.sub2API.bearerKey == "legacy-secret")
        let credentialID = try #require(configuration.sub2API.credentialID)
        #expect(credentials.savedBearerKeys[credentialID] == "legacy-secret")
        #expect(!rewrittenJSON.contains("legacy-secret"))
        #expect(!rewrittenJSON.contains("bearerKey"))
    }

    @Test func failedSub2APIBearerMigrationDeletesPlaintextAndDoesNotUseSecret() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore(saveError: .keychain(errSecAuthFailed))
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"baseURL":"api.example.com","targetGroupID":1,"refreshInterval":30,"bearerKey":"legacy-secret"}}}]}],"rootPageIDs":["root"]}"#.utf8), forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(restored.sub2APIConfiguration(for: 3).bearerKey.isEmpty)
        #expect(restored.sub2APIConfiguration(for: 3).credentialID == nil)
        #expect(!rewrittenJSON.contains("legacy-secret"))
        #expect(!rewrittenJSON.contains("bearerKey"))
    }

    @Test func legacyV1DuplicateKeysMigrateOnlyLastRetainedBearerKey() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"{"version":1,"layoutIdentifier":"h200Prototype","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"discarded-v1"}}},{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"retained-v1"}}}]}"#.utf8), forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(restored.sub2APIConfiguration(for: 3).bearerKey == "retained-v1")
        #expect(credentials.savedBearerKeys.values.sorted() == ["retained-v1"])
        #expect(!rewrittenJSON.contains("discarded-v1"))
        #expect(!rewrittenJSON.contains("retained-v1"))
        #expect(!rewrittenJSON.contains("bearerKey"))
    }

    @Test func legacyV2DuplicateKeysMigrateOnlyLastRetainedBearerKey() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"discarded-v2"}}},{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"retained-v2"}}}]}],"rootPageIDs":["root"]}"#.utf8), forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))

        #expect(restored.sub2APIConfiguration(for: 3).bearerKey == "retained-v2")
        #expect(credentials.savedBearerKeys.values.sorted() == ["retained-v2"])
    }

    @Test func legacyV2DuplicatePagesMigrateOnlyLastRetainedPageCredentials() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"discarded-page"}}}]},{"id":"root","keys":[{"id":4,"configuration":{"function":"sub2API","sub2API":{"bearerKey":"retained-page"}}}]}],"rootPageIDs":["root"]}"#.utf8), forKey: storageKey)

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))

        #expect(restored.sub2APIConfiguration(for: 3).bearerKey.isEmpty)
        #expect(restored.sub2APIConfiguration(for: 4).bearerKey == "retained-page")
        #expect(credentials.savedBearerKeys.values.sorted() == ["retained-page"])
    }

    @Test func restoredCredentialIDsBecomeNonemptyAndIndependentAcrossPages() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("shared-secret", credentialID: "shared-id")
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"credentialID":"shared-id"}}},{"id":5,"configuration":{"function":"sub2API","sub2API":{"credentialID":"   "}}}]},{"id":"page-2","keys":[{"id":4,"configuration":{"function":"sub2API","sub2API":{"credentialID":"shared-id"}}}]}],"rootPageIDs":["root","page-2"]}"#.utf8), forKey: storageKey)

        var restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let firstCredential = restored.sub2APIConfiguration(for: 3)
        let emptyCredential = restored.sub2APIConfiguration(for: 5)
        let didGoToNextRootPage = restored.goToNextRootPage()
        #expect(didGoToNextRootPage)
        let copiedCredential = restored.sub2APIConfiguration(for: 4)
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(firstCredential.credentialID == "shared-id")
        #expect(firstCredential.bearerKey == "shared-secret")
        #expect(copiedCredential.credentialID == firstCredential.credentialID)
        #expect(copiedCredential.bearerKey == "shared-secret")
        #expect(copiedCredential.credentialID.flatMap { credentials.savedBearerKeys[$0] } == "shared-secret")
        #expect(emptyCredential.credentialID == nil)
        #expect(emptyCredential.bearerKey.isEmpty)
        #expect(!rewrittenJSON.contains(#""credentialID":"   ""#))
        #expect(!rewrittenJSON.contains("shared-secret"))
        #expect(!rewrittenJSON.contains("bearerKey"))
    }

    @Test func sharedCredentialRefreshPrefersNewBearerAcrossPagesOnSaveAndReload() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        let credentialID = "shared-refresh-credential"
        var source = DeckKeyConfiguration.tallyDefault
        source.function = .sub2API
        source.sub2API.credentialID = credentialID
        source.sub2API.bearerKey = "refreshed-token"
        var staleConsumer = DeckKeyConfiguration.tallyDefault
        staleConsumer.function = .sub2API
        staleConsumer.sub2API.credentialID = credentialID
        staleConsumer.sub2API.bearerKey = "old-token"
        let refreshedState = DeckGridInteractionState(
            layout: .h200Prototype,
            pages: [
                DeckGridPage(id: "root", parentID: nil, configurations: [3: source]),
                DeckGridPage(id: "page-2", parentID: nil, configurations: [4: staleConsumer]),
            ],
            rootPageIDs: ["root", "page-2"]
        )

        // 建立旧基线后，再保存“来源已刷新、跨页消费者仍旧”的快照。
        var initialSource = source
        initialSource.sub2API.bearerKey = "old-token"
        let initialState = DeckGridInteractionState(
            layout: .h200Prototype,
            pages: [
                DeckGridPage(id: "root", parentID: nil, configurations: [3: initialSource]),
                DeckGridPage(id: "page-2", parentID: nil, configurations: [4: staleConsumer]),
            ],
            rootPageIDs: ["root", "page-2"]
        )
        #expect(store.saveInteractionState(initialState, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == "old-token")
        #expect(store.saveInteractionState(refreshedState, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == "refreshed-token")
        // 同一个仍含 stale consumer 的快照重复保存，也不能把旧值写回。
        #expect(store.saveInteractionState(refreshedState, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == "refreshed-token")

        var reloaded = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(reloaded.sub2APIConfiguration(for: 3).bearerKey == "refreshed-token")
        let didGoToNextPage = reloaded.goToNextRootPage()
        #expect(didGoToNextPage)
        #expect(reloaded.sub2APIConfiguration(for: 4).bearerKey == "refreshed-token")
    }

    @Test func manualSharedCredentialUpdatePropagatesAcrossPages() throws {
        let credentialID = "shared-manual-credential"
        var source = DeckKeyConfiguration.tallyDefault
        source.function = .sub2API
        source.sub2API.credentialID = credentialID
        source.sub2API.bearerKey = "old-token"
        var consumer = DeckKeyConfiguration.tallyDefault
        consumer.function = .sub2API
        consumer.sub2API.credentialID = credentialID
        consumer.sub2API.bearerKey = "old-token"
        var state = DeckGridInteractionState(
            layout: .h200Prototype,
            pages: [
                DeckGridPage(id: "root", parentID: nil, configurations: [3: source]),
                DeckGridPage(id: "page-2", parentID: nil, configurations: [4: consumer]),
            ],
            rootPageIDs: ["root", "page-2"]
        )

        let didUpdateBearer = state.setSub2APIBearerKey("new-token", for: 3)
        #expect(didUpdateBearer)
        #expect(state.sub2APIConfiguration(for: 3).bearerKey == "new-token")
        let didGoToNextPage = state.goToNextRootPage()
        #expect(didGoToNextPage)
        #expect(state.sub2APIConfiguration(for: 4).bearerKey == "new-token")
    }

    @Test func clearingSharedCredentialRemovesAllReferencesAndDoesNotReviveAfterReload() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        let credentialID = "shared-clear-credential"
        var source = DeckKeyConfiguration.tallyDefault
        source.function = .sub2API
        source.sub2API.credentialID = credentialID
        source.sub2API.bearerKey = "old-token"
        var consumer = DeckKeyConfiguration.tallyDefault
        consumer.function = .sub2API
        consumer.sub2API.credentialID = credentialID
        consumer.sub2API.bearerKey = "old-token"
        var state = DeckGridInteractionState(
            layout: .h200Prototype,
            pages: [
                DeckGridPage(id: "root", parentID: nil, configurations: [3: source]),
                DeckGridPage(id: "page-2", parentID: nil, configurations: [4: consumer]),
            ],
            rootPageIDs: ["root", "page-2"]
        )

        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == "old-token")
        let didClearBearerKey = state.setSub2APIBearerKey("", for: 3)
        #expect(didClearBearerKey)
        #expect(state.sub2APIConfiguration(for: 3).bearerKey.isEmpty)
        #expect(state.sub2APIConfiguration(for: 3).credentialID == nil)
        let didGoToNextRootPage = state.goToNextRootPage()
        #expect(didGoToNextRootPage)
        #expect(state.sub2APIConfiguration(for: 4).bearerKey.isEmpty)
        #expect(state.sub2APIConfiguration(for: 4).credentialID == nil)

        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])

        var reloaded = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(reloaded.sub2APIConfiguration(for: 3).bearerKey.isEmpty)
        #expect(reloaded.sub2APIConfiguration(for: 3).credentialID == nil)
        let didReloadNextRootPage = reloaded.goToNextRootPage()
        #expect(didReloadNextRootPage)
        #expect(reloaded.sub2APIConfiguration(for: 4).bearerKey.isEmpty)
        #expect(reloaded.sub2APIConfiguration(for: 4).credentialID == nil)
    }

    @Test func sub2APIBearerKeysUseIndependentCredentialIDsAndRoundTripThroughCredentialStore() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2API, to: 3)
        state.setSub2APIBearerKey("shared-value", for: 3)
        state.assign(.sub2API, to: 4)
        state.setSub2APIBearerKey("shared-value", for: 4)

        let firstID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        let secondID = try #require(state.sub2APIConfiguration(for: 4).credentialID)
        #expect(firstID != secondID)

        store.saveInteractionState(state, for: .h200Prototype)
        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let persistedData = try #require(defaults.data(forKey: "deckConfiguration"))
        let persistedJSON = try #require(String(data: persistedData, encoding: .utf8))

        #expect(credentials.savedBearerKeys[firstID] == "shared-value")
        #expect(credentials.savedBearerKeys[secondID] == "shared-value")
        #expect(restored.sub2APIConfiguration(for: 3).bearerKey == "shared-value")
        #expect(restored.sub2APIConfiguration(for: 4).bearerKey == "shared-value")
        #expect(!persistedJSON.contains("shared-value"))
        #expect(!persistedJSON.contains("bearerKey"))
    }

    @Test func sub2APIDataSourceReferencesResolveSettingsAndAllowOnlyCustomRoots() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        for keyID in [3, 4, 5] {
            let didAssign = state.assign(.sub2API, to: keyID)
            #expect(didAssign)
        }
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey("source-secret", for: 3)
        _ = state.setSub2APIRefreshInterval(45, for: 3)
        _ = state.setSub2APIServiceName("主服务", for: 3)
        _ = state.setSub2APIGroupName("主号池", for: 3)

        let firstInstanceID = state.sub2APIConfiguration(for: 3).instanceID
        let secondInstanceID = state.sub2APIConfiguration(for: 4).instanceID
        let thirdInstanceID = state.sub2APIConfiguration(for: 5).instanceID
        let didReferenceFirst = state.setSub2APIDataSourceInstanceID(firstInstanceID, for: 4)
        let didReferenceSecond = state.setSub2APIDataSourceInstanceID(secondInstanceID, for: 5)
        #expect(didReferenceFirst)
        #expect(!didReferenceSecond)

        #expect(state.resolvedSub2APIDataSourceInstanceID(for: 4) == firstInstanceID)
        #expect(state.resolvedSub2APIDataSourceInstanceID(for: 5) == thirdInstanceID)
        #expect(state.resolvedSub2APIBaseURL(for: 5).isEmpty)
        #expect(state.resolvedSub2APIBearerKey(for: 5).isEmpty)
        #expect(state.resolvedSub2APIRefreshInterval(for: 5) == 30)
        let didSetReferencedBaseURL = state.setSub2APIBaseURL("ignored.example.com", for: 4)
        let didSetReferencedBearerKey = state.setSub2APIBearerKey("ignored-secret", for: 4)
        #expect(!didSetReferencedBaseURL)
        #expect(!didSetReferencedBearerKey)

        let firstOptions = state.sub2APIDataSourceReferenceOptions(for: 3)
        #expect(firstOptions.isEmpty)
        let secondOptions = state.sub2APIDataSourceReferenceOptions(for: 4)
        #expect(Set(secondOptions.map(\.instanceID)) == Set([firstInstanceID, thirdInstanceID]))
        #expect(secondOptions.first(where: { $0.instanceID == firstInstanceID })?.title == "主服务 (主号池)")
        let thirdOptions = state.sub2APIDataSourceReferenceOptions(for: 5)
        #expect(thirdOptions.map(\.instanceID) == [firstInstanceID])
        #expect(thirdOptions.map(\.title) == ["主服务 (主号池)"])
        let didCreateNestedReference = state.setSub2APIDataSourceInstanceID(thirdInstanceID, for: 3)
        #expect(!didCreateNestedReference)
        let didReferenceRoot = state.setSub2APIDataSourceInstanceID(firstInstanceID, for: 5)
        #expect(didReferenceRoot)
        #expect(state.resolvedSub2APIDataSourceInstanceID(for: 5) == firstInstanceID)
        #expect(state.resolvedSub2APIBaseURL(for: 5) == "api.example.com")
    }

    @Test func sub2APICrossQueryKindRefreshIntervalsRemainIndependent() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIBalance, to: 3)
        _ = state.assign(.sub2API, to: 4)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        let sourceID = try #require(state.configuration(for: 3)?.sub2APIDataSourceConfiguration.instanceID)

        let assignedSource = state.setSub2APIDataSourceInstanceID(sourceID, for: 4)
        #expect(assignedSource)
        #expect(state.canSetSub2APIRefreshInterval(for: 4))
        let assignedInterval = state.setSub2APIRefreshInterval(75, for: 4)
        #expect(assignedInterval)
        #expect(state.sub2APIConfiguration(for: 4).refreshInterval == 75)
        #expect(state.sub2APIBalanceConfiguration(for: 3).refreshInterval == 30)
        #expect(state.resolvedSub2APIRefreshInterval(for: 4) == 75)
    }

    @Test func genericSub2APIDataSourceGraphRejectsSameAndCrossKindCycles() {
        let pool = Sub2APIDataSourceConfiguration(
            queryKind: "pool",
            instanceID: "pool",
            baseURL: "https://shared.example",
            refreshInterval: 45,
            bearerKey: "pool-token"
        )
        var sameKindCycle = [
            "a": Sub2APIDataSourceConfiguration(queryKind: "pool", instanceID: "a", dataSourceInstanceID: "b"),
            "b": Sub2APIDataSourceConfiguration(queryKind: "pool", instanceID: "b", dataSourceInstanceID: "a")
        ]
        #expect(Sub2APIDataSourceGraph.invalidReferenceInstanceIDs(in: sameKindCycle) == Set(["a", "b"]))

        sameKindCycle = [
            "pool": pool,
            "balance": Sub2APIDataSourceConfiguration(
                queryKind: "balance",
                instanceID: "balance",
                dataSourceInstanceID: "pool",
                refreshInterval: 9
            )
        ]
        let resolved = Sub2APIDataSourceGraph.resolvedConfiguration(
            for: "balance",
            in: sameKindCycle
        )
        #expect(resolved?.baseURL == pool.baseURL)
        #expect(resolved?.bearerKey == pool.bearerKey)
        #expect(resolved?.refreshInterval == 9)

        sameKindCycle["pool"]?.dataSourceInstanceID = "balance"
        #expect(Sub2APIDataSourceGraph.invalidReferenceInstanceIDs(in: sameKindCycle) == Set(["pool", "balance"]))
    }

    @Test func loadingSub2APISourceWithMissingRootClearsReferenceAndCredentials() {
        var source = DeckKeyConfiguration.tallyDefault
        source.function = .sub2API
        source.sub2API.instanceID = "source"
        source.sub2API.baseURL = "https://source.example"
        source.sub2API.bearerKey = "source-secret"
        source.sub2API.credentialID = "source-credential"
        var consumer = DeckKeyConfiguration.tallyDefault
        consumer.function = .sub2API
        consumer.sub2API.instanceID = "consumer"
        consumer.sub2API.dataSourceInstanceID = "missing"
        consumer.sub2API.baseURL = "https://stale.example"
        consumer.sub2API.bearerKey = "stale-secret"
        consumer.sub2API.credentialID = "stale-credential"

        let state = DeckGridInteractionState(
            layout: .h200Prototype,
            configurations: [3: source, 4: consumer]
        )
        let restored = state.sub2APIConfiguration(for: 4)
        #expect(restored.dataSourceInstanceID == nil)
        #expect(restored.baseURL.isEmpty)
        #expect(restored.bearerKey.isEmpty)
        #expect(restored.credentialID == nil)
    }

    @Test func sub2APIDataSourceReferenceRoundTripsWithoutDuplicatingSecret() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        let didAssignSource = state.assign(.sub2API, to: 3)
        let didSetSourceBearerKey = state.setSub2APIBearerKey("source-secret", for: 3)
        let didAssignReference = state.assign(.sub2API, to: 4)
        let didSetBackupBearerKey = state.setSub2APIBearerKey("custom-backup", for: 4)
        #expect(didAssignSource)
        #expect(didSetSourceBearerKey)
        #expect(didAssignReference)
        #expect(didSetBackupBearerKey)
        let sourceInstanceID = state.sub2APIConfiguration(for: 3).instanceID
        let referencedCredentialID = try #require(state.sub2APIConfiguration(for: 4).credentialID)
        let didSetDataSource = state.setSub2APIDataSourceInstanceID(sourceInstanceID, for: 4)
        #expect(didSetDataSource)

        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let persistedData = try #require(defaults.data(forKey: "deckConfiguration"))
        let persistedJSON = try #require(String(data: persistedData, encoding: .utf8))

        #expect(restored.sub2APIConfiguration(for: 4).dataSourceInstanceID == sourceInstanceID)
        #expect(restored.sub2APIConfiguration(for: 4).bearerKey == "custom-backup")
        #expect(restored.resolvedSub2APIBearerKey(for: 4) == "source-secret")
        #expect(credentials.savedBearerKeys[referencedCredentialID] == "custom-backup")
        #expect(!persistedJSON.contains("source-secret"))
        #expect(!persistedJSON.contains("custom-backup"))
        #expect(!persistedJSON.contains("bearerKey\""))
    }

    @Test func unrelatedConfigurationSavesDoNotRewriteUnchangedSub2APICredential() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2API, to: 3)
        state.setSub2APIBearerKey("stable-secret", for: 3)
        let credentialID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        let initialSaveCallCount = credentials.saveCallCount
        let initialLoadCallCount = credentials.loadCallCount
        #expect(initialSaveCallCount == 1)
        #expect(initialLoadCallCount == 0)
        credentials.setLoadError(.keychain(errSecInteractionNotAllowed))
        credentials.setSaveError(.keychain(errSecInteractionNotAllowed))

        let didIncrementTally = state.triggerShortPress(keyID: 4)
        #expect(didIncrementTally)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(credentials.loadCallCount == initialLoadCallCount)

        let didSetVisualName = state.setButtonVisualName("计数器", for: 4)
        #expect(didSetVisualName)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(credentials.loadCallCount == initialLoadCallCount)

        let didAssignOrdinaryFunction = state.assign(.openFolder, to: 5)
        #expect(didAssignOrdinaryFunction)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(credentials.loadCallCount == initialLoadCallCount)

        credentials.setLoadError(nil)
        credentials.setSaveError(nil)
        let didUpdateBearerKey = state.setSub2APIBearerKey("updated-secret", for: 3)
        #expect(didUpdateBearerKey)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.saveCallCount == initialSaveCallCount + 1)
        #expect(credentials.loadCallCount == initialLoadCallCount)
        #expect(credentials.savedBearerKeys[credentialID] == "updated-secret")
    }

    @Test func missingKeychainCredentialClearsPersistedCredentialIDOnLoad() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentialID = "missing-credential"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"credentialID":"missing-credential"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(restored.sub2APIConfiguration(for: 3).bearerKey.isEmpty)
        #expect(restored.sub2APIConfiguration(for: 3).credentialID == nil)
        #expect(credentials.loadCallCount == 1)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
        #expect(!rewrittenJSON.contains(credentialID))
    }

    @Test func temporaryKeychainLoadFailurePreservesCredentialIDWithoutOrdinarySaveAccess() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentialID = "temporarily-unavailable-credential"
        let credentials = FakeSub2APICredentialStore()
        try credentials.saveBearerKey("stored-secret", credentialID: credentialID)
        let initialSaveCallCount = credentials.saveCallCount
        credentials.setLoadError(.keychain(errSecInteractionNotAllowed))
        credentials.setSaveError(.keychain(errSecInteractionNotAllowed))
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"sub2API","sub2API":{"credentialID":"temporarily-unavailable-credential"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )
        defaults.set([credentialID], forKey: "\(storageKey).sub2APICredentialIDs")

        var restored = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(restored.sub2APIConfiguration(for: 3).bearerKey.isEmpty)
        #expect(restored.sub2APIConfiguration(for: 3).credentialID == credentialID)
        #expect(credentials.loadCallCount == 1)
        #expect(credentials.saveCallCount == initialSaveCallCount)

        let didIncrementTally = restored.triggerShortPress(keyID: 4)
        #expect(didIncrementTally)
        #expect(store.saveInteractionState(restored, for: .h200Prototype) == .success)
        #expect(credentials.loadCallCount == 1)
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(credentials.savedBearerKeys[credentialID] == "stored-secret")
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
    }

    @Test func sub2APICredentialSurvivesTemporaryFunctionSwitchInRealStore() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2API, to: 3)
        state.setSub2APIBearerKey("keep-across-switch", for: 3)
        let credentialID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)

        state.assign(.tally, to: 3)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        let restored = try #require(store.loadInteractionState(for: .h200Prototype))

        #expect(restored.configuration(for: 3)?.function == .tally)
        #expect(restored.sub2APIConfiguration(for: 3).bearerKey == "keep-across-switch")
        #expect(restored.sub2APIConfiguration(for: 3).credentialID == credentialID)
        #expect(credentials.savedBearerKeys[credentialID] == "keep-across-switch")
        #expect(!credentials.deletedCredentialIDs.contains(credentialID))
    }

    @Test func sub2APIBalanceCredentialSurvivesTemporaryFunctionSwitchInRealStore() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        let bearerKey = Self.sub2APIAuthJSON(accessToken: "balance-switch-token")
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2APIBalance, to: 3)
        state.setSub2APIBearerKey(bearerKey, for: 3)
        let credentialID = try #require(state.sub2APIBalanceConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)

        state.assign(.tally, to: 3)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        var restored = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(restored.configuration(for: 3)?.function == .tally)
        #expect(restored.sub2APIBalanceConfiguration(for: 3).bearerKey == bearerKey)
        #expect(restored.sub2APIBalanceConfiguration(for: 3).credentialID == credentialID)

        restored.assign(.sub2APIBalance, to: 3)
        #expect(store.saveInteractionState(restored, for: .h200Prototype) == .success)
        var reloaded = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(reloaded.configuration(for: 3)?.function == .sub2APIBalance)
        #expect(reloaded.sub2APIBalanceConfiguration(for: 3).bearerKey == bearerKey)
        #expect(reloaded.sub2APIBalanceConfiguration(for: 3).credentialID == credentialID)
        #expect(credentials.savedBearerKeys[credentialID] == bearerKey)
        #expect(!credentials.deletedCredentialIDs.contains(credentialID))
    }

    @Test func failedSub2APICredentialWriteDoesNotDeletePreviousSecretOrForgetIndex() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2API, to: 3)
        state.setSub2APIBearerKey("old-secret", for: 3)
        let credentialID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        let initialSaveCallCount = credentials.saveCallCount

        state.setSub2APIBearerKey("new-secret", for: 3)
        credentials.setSaveError(.keychain(errSecAuthFailed))
        let result = store.saveInteractionState(state, for: .h200Prototype)

        guard case .credentialFailure = result else {
            Issue.record("Keychain 写入失败时应返回 credentialFailure")
            return
        }
        #expect(credentials.savedBearerKeys[credentialID] == "old-secret")
        #expect(!credentials.deletedCredentialIDs.contains(credentialID))
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
        #expect(credentials.saveCallCount == initialSaveCallCount + 1)

        credentials.setSaveError(nil)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == "new-secret")
        #expect(credentials.saveCallCount == initialSaveCallCount + 2)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])

        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.saveCallCount == initialSaveCallCount + 2)
    }

    @Test func failedCredentialIDReplacementPreservesOldCredentialUntilRetrySucceeds() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let newCredentialID = "replacement-credential"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2API, to: 3)
        state.setSub2APIBearerKey("old-secret", for: 3)
        let oldCredentialID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)

        let didReplaceCredential = state.restoreSub2APICredential(
            bearerKey: "new-secret",
            credentialID: newCredentialID,
            for: 3
        )
        #expect(didReplaceCredential)
        credentials.setSaveError(.keychain(errSecAuthFailed))
        let failedResult = store.saveInteractionState(state, for: .h200Prototype)

        guard case .credentialFailure = failedResult else {
            Issue.record("新凭据写入失败时应返回 credentialFailure")
            return
        }
        #expect(credentials.savedBearerKeys[oldCredentialID] == "old-secret")
        #expect(credentials.savedBearerKeys[newCredentialID] == nil)
        #expect(credentials.deletedCredentialIDs.isEmpty)
        #expect(Set(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") ?? []) == Set([
            oldCredentialID,
            newCredentialID,
        ]))

        credentials.setSaveError(nil)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[oldCredentialID] == nil)
        #expect(credentials.savedBearerKeys[newCredentialID] == "new-secret")
        #expect(credentials.deletedCredentialIDs == [oldCredentialID])
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [newCredentialID])
    }

    @Test func failedSub2APICredentialDeletionRemainsIndexedAndRetries() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.sub2API, to: 3)
        state.setSub2APIBearerKey("delete-me", for: 3)
        let credentialID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        let initialSaveCallCount = credentials.saveCallCount

        credentials.setDeleteError(.keychain(errSecInteractionNotAllowed))
        state.clearFunction(keyID: 3)
        let failedResult = store.saveInteractionState(state, for: .h200Prototype)

        guard case .credentialFailure = failedResult else {
            Issue.record("Keychain 删除失败时应返回 credentialFailure")
            return
        }
        #expect(credentials.savedBearerKeys[credentialID] == "delete-me")
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [credentialID])
        #expect(credentials.saveCallCount == initialSaveCallCount)

        credentials.setDeleteError(nil)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func deletingRootPageCleansUpItsSub2APICredential() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: credentials
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        let didAddRootPage = state.addRootPageAfterCurrent()
        #expect(didAddRootPage)
        let didAssignSub2API = state.assign(.sub2API, to: 3)
        #expect(didAssignSub2API)
        let didSetBearerKey = state.setSub2APIBearerKey("page-secret", for: 3)
        #expect(didSetBearerKey)
        let credentialID = try #require(state.sub2APIConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)
        let initialSaveCallCount = credentials.saveCallCount

        let didDeleteRootPage = state.deleteCurrentRootPage()
        #expect(didDeleteRootPage)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)

        #expect(credentials.savedBearerKeys[credentialID] == nil)
        #expect(credentials.deletedCredentialIDs == [credentialID])
        #expect(credentials.saveCallCount == initialSaveCallCount)
        #expect(defaults.stringArray(forKey: "\(storageKey).sub2APICredentialIDs") == [])
    }

    @Test func authenticatedHTTPResponseLoaderEnforcesStatusAndSize() async throws {
        let acceptedURL = try #require(URL(string: "https://api.example.com/accepted"))
        let rejectedURL = try #require(URL(string: "https://api.example.com/rejected"))
        let forbiddenURL = try #require(URL(string: "https://api.example.com/forbidden"))
        let oversizedURL = try #require(URL(string: "https://api.example.com/oversized"))
        WebPageMetadataURLProtocol.setStubs([
            acceptedURL: .init(statusCode: 200, mimeType: "application/json", data: Data("ok".utf8)),
            rejectedURL: .init(statusCode: 401, mimeType: "application/json", data: Data()),
            forbiddenURL: .init(statusCode: 403, mimeType: "application/json", data: Data()),
            oversizedURL: .init(statusCode: 200, mimeType: "application/json", data: Data(repeating: 0x61, count: 5)),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let accepted = try await AuthenticatedHTTPResponseLoader.data(
            for: URLRequest(url: acceptedURL),
            urlSession: session,
            maximumBytes: 4
        )
        #expect(accepted == Data("ok".utf8))

        await #expect(throws: AuthenticatedHTTPResponseError.unauthorized) {
            _ = try await AuthenticatedHTTPResponseLoader.data(
                for: URLRequest(url: rejectedURL),
                urlSession: session,
                maximumBytes: 4
            )
        }
        await #expect(throws: AuthenticatedHTTPResponseError.unexpectedStatus(403)) {
            _ = try await AuthenticatedHTTPResponseLoader.data(
                for: URLRequest(url: forbiddenURL),
                urlSession: session,
                maximumBytes: 4
            )
        }
        await #expect(throws: AuthenticatedHTTPResponseError.responseTooLarge) {
            _ = try await AuthenticatedHTTPResponseLoader.data(
                for: URLRequest(url: oversizedURL),
                urlSession: session,
                maximumBytes: 4
            )
        }
    }

    @Test func authenticatedHTTPResponseLoaderRejectsUnexpectedOriginAndRedirect() async throws {
        let requestURL = try #require(URL(string: "https://api.example.com/origin"))
        let unexpectedURL = try #require(URL(string: "https://attacker.example/origin"))
        WebPageMetadataURLProtocol.setStubs([
            requestURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                responseURL: unexpectedURL,
                data: Data("ok".utf8)
            ),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let session = URLSession(configuration: configuration)

        await #expect(throws: AuthenticatedHTTPResponseError.unexpectedOrigin) {
            _ = try await AuthenticatedHTTPResponseLoader.data(
                for: URLRequest(url: requestURL),
                urlSession: session
            )
        }

        let redirectResponse = try #require(HTTPURLResponse(
            url: requestURL,
            statusCode: 302,
            httpVersion: nil,
            headerFields: ["Location": unexpectedURL.absoluteString]
        ))
        var originalRequest = URLRequest(url: requestURL)
        originalRequest.setValue("Bearer must-not-leak", forHTTPHeaderField: "Authorization")
        let crossOriginRequest = URLRequest(url: unexpectedURL)
        let redirectedRequest = await withCheckedContinuation { continuation in
            SameOriginAuthenticatedRedirectDelegate.shared.urlSession(
                session,
                task: session.dataTask(with: originalRequest),
                willPerformHTTPRedirection: redirectResponse,
                newRequest: crossOriginRequest
            ) { acceptedRequest in
                continuation.resume(returning: acceptedRequest)
            }
        }
        #expect(redirectedRequest == nil)
    }

    @Test func authenticatedHTTPRedirectDelegateAllowsOnlySameOrigin() async throws {
        let requestURL = try #require(URL(string: "https://api.example.com/origin"))
        let sameOriginURL = try #require(URL(string: "https://api.example.com:443/canonical"))
        let differentSchemeURL = try #require(URL(string: "http://api.example.com/canonical"))
        let differentPortURL = try #require(URL(string: "https://api.example.com:8443/canonical"))
        let session = URLSession(configuration: .ephemeral)
        let redirectResponse = try #require(HTTPURLResponse(
            url: requestURL,
            statusCode: 302,
            httpVersion: nil,
            headerFields: ["Location": sameOriginURL.absoluteString]
        ))

        var originalRequest = URLRequest(url: requestURL)
        originalRequest.setValue("Bearer same-origin", forHTTPHeaderField: "Authorization")
        let sameOriginRequest = URLRequest(url: sameOriginURL)
        let acceptedSameOriginRequest = await withCheckedContinuation { continuation in
            SameOriginAuthenticatedRedirectDelegate.shared.urlSession(
                session,
                task: session.dataTask(with: originalRequest),
                willPerformHTTPRedirection: redirectResponse,
                newRequest: sameOriginRequest
            ) { acceptedRequest in
                continuation.resume(returning: acceptedRequest)
            }
        }

        #expect(acceptedSameOriginRequest?.url == sameOriginURL)
        #expect(acceptedSameOriginRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer same-origin")

        let differentSchemeRequest = URLRequest(url: differentSchemeURL)
        let acceptedDifferentSchemeRequest = await withCheckedContinuation { continuation in
            SameOriginAuthenticatedRedirectDelegate.shared.urlSession(
                session,
                task: session.dataTask(with: originalRequest),
                willPerformHTTPRedirection: redirectResponse,
                newRequest: differentSchemeRequest
            ) { acceptedRequest in
                continuation.resume(returning: acceptedRequest)
            }
        }

        #expect(acceptedDifferentSchemeRequest == nil)

        let differentPortRequest = URLRequest(url: differentPortURL)
        let acceptedDifferentPortRequest = await withCheckedContinuation { continuation in
            SameOriginAuthenticatedRedirectDelegate.shared.urlSession(
                session,
                task: session.dataTask(with: originalRequest),
                willPerformHTTPRedirection: redirectResponse,
                newRequest: differentPortRequest
            ) { acceptedRequest in
                continuation.resume(returning: acceptedRequest)
            }
        }

        #expect(acceptedDifferentPortRequest == nil)
    }

    @Test func productionAuthenticatedClientsUseBoundedResponseLoader() async throws {
        let sub2APIURL = try #require(URL(string: "https://api.example.com/api/v1/channel-monitors/capacity-summary"))
        let mihoyoURL = try #require(URL(string: "https://passport-api.mihoyo.com/account/ma-cn-passport/app/createQRLogin"))
        WebPageMetadataURLProtocol.setStubs([
            sub2APIURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"code":0,"message":"success","data":{"items":[],"total":{"group_id":0,"group_name":"","group_platform":"","concurrency_used":0,"concurrency_max":0,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0}}}"#.utf8)
            ),
            mihoyoURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"retcode":0,"message":"OK","data":{"ticket":"ticket","url":"https://example.com/qr"}}"#.utf8)
            ),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let sub2APIResult = await Sub2APIFetcher(urlSession: session).fetchCapacityGroups(
            baseURL: "api.example.com",
            bearerKey: "secret-token"
        )
        #expect(sub2APIResult == .success(items: []))
        let qrSession = try await MihoyoGameClient(urlSession: session).createQRCodeLogin()
        #expect(qrSession.ticket == "ticket")
        #expect(qrSession.url == "https://example.com/qr")

        let requests = WebPageMetadataURLProtocol.receivedRequests
        #expect(requests.contains { $0.url == sub2APIURL && $0.httpMethod == "GET" })
        #expect(requests.contains { $0.url == mihoyoURL && $0.httpMethod == "POST" })
    }

    @Test func productionAuthenticatedClientsMapHTTP401ToDomainAuthenticationFailures() async throws {
        let sub2APIURL = try #require(URL(string: "https://api.example.com/api/v1/channel-monitors/capacity-summary"))
        let widgetURL = try #require(URL(string: "https://api-takumi-record.mihoyo.com/game_record/genshin/aapi/widget/v2"))
        WebPageMetadataURLProtocol.setStubs([
            sub2APIURL: .init(statusCode: 401, mimeType: "application/json", data: Data()),
            widgetURL: .init(statusCode: 401, mimeType: "application/json", data: Data()),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let sub2APIResult = await Sub2APIFetcher(urlSession: session).fetchCapacityGroups(
            baseURL: "api.example.com",
            bearerKey: "expired-token"
        )
        let sub2APISummaryResult = await Sub2APIFetcher(urlSession: session).fetchCapacitySummary(
            baseURL: "api.example.com",
            targetGroupID: 1,
            bearerKey: "expired-token"
        )
        let mihoyoResult = await MihoyoGameClient(urlSession: session).fetchDailyStatus(
            game: .genshin,
            session: Self.mihoyoSession()
        )

        #expect(sub2APIResult == .invalidToken)
        #expect(sub2APISummaryResult == .invalidToken)
        #expect(mihoyoResult == .loginExpired("登录凭据无效或已过期"))
    }

    @Test func productionAuthenticatedClientsKeepHTTP403AsGenericNetworkFailure() async throws {
        let sub2APIURL = try #require(URL(string: "https://api.example.com/api/v1/channel-monitors/capacity-summary"))
        let widgetURL = try #require(URL(string: "https://api-takumi-record.mihoyo.com/game_record/genshin/aapi/widget/v2"))
        WebPageMetadataURLProtocol.setStubs([
            sub2APIURL: .init(statusCode: 403, mimeType: "application/json", data: Data()),
            widgetURL: .init(statusCode: 403, mimeType: "application/json", data: Data()),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let session = URLSession(configuration: configuration)

        let sub2APIResult = await Sub2APIFetcher(urlSession: session).fetchCapacityGroups(
            baseURL: "api.example.com",
            bearerKey: "forbidden-token"
        )
        let mihoyoResult = await MihoyoGameClient(urlSession: session).fetchDailyStatus(
            game: .genshin,
            session: Self.mihoyoSession()
        )

        #expect(sub2APIResult == .networkError("服务器返回 HTTP 403"))
        #expect(mihoyoResult == .networkError("服务器返回 HTTP 403"))
    }

    @Test("扫码后跳过凭据兑换和角色查询，三个小组件直接返回完整数据")
    func mihoyoScanUsesSTokenForAllGameWidgets() async throws {
        let pollURL = try #require(URL(string: "https://passport-api.mihoyo.com/account/ma-cn-passport/app/queryQRLoginStatus"))
        let cases: [(MihoyoGame, String, String, String, Int, Int)] = [
            (.genshin, "/game_record/genshin/aapi/widget/v2", "1",
             #"{"resin":{"current":62,"max":200},"daily_task":{"finished_num":0,"total_num":4}}"#, 62, 0),
            (.starRail, "/game_record/app/hkrpg/aapi/widget", "2",
             #"{"current_stamina":20,"max_stamina":300,"current_train_score":500,"max_train_score":500}"#, 20, 500),
            (.zenlessZoneZero, "/event/game_record_zzz/api/zzz/widget", "5",
             #"{"energy":{"progress":{"current":320,"max":240}},"vitality":{"current":300,"max":400}}"#, 320, 300),
        ]
        var stubs: [URL: WebPageMetadataURLProtocol.Stub] = [
            pollURL: .init(statusCode: 200, mimeType: "application/json", data: Data(
                #"{"retcode":0,"data":{"status":"Confirmed","user_info":{"aid":"100001","mid":"mid"},"tokens":[{"name":"stoken","token":"legacy-token"},{"token_type":1,"token":"v2_test-token"}]}}"#.utf8
            )),
        ]
        let urls = try cases.map { try #require(URL(string: "https://api-takumi-record.mihoyo.com" + $0.1)) }
        for (index, url) in urls.enumerated() {
            let body = "{\"retcode\":0,\"data\":\(cases[index].3)}"
            stubs[url] = .init(statusCode: 200, mimeType: "application/json", data: Data(body.utf8))
        }
        WebPageMetadataURLProtocol.setStubs(stubs)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let urlSession = URLSession(configuration: configuration)
        let client = MihoyoGameClient(urlSession: urlSession)
        let result = try await client.queryQRCodeLogin(.init(ticket: "ticket", url: "https://example.com/qr", deviceID: "qr-device"))
        guard case let .confirmed(session) = result else {
            Issue.record("扫码确认应直接建立 SToken 会话")
            return
        }
        #expect(session.stokenV2 == "v2_test-token")
        for (game, _, _, _, stamina, daily) in cases {
            let result = await client.fetchDailyStatus(game: game, session: session)
            guard case let .success(status) = result else {
                Issue.record("小组件应返回完整游戏状态：\(game)")
                continue
            }
            #expect(status.source == .widget)
            #expect(status.role == nil)
            #expect(status.currentStamina == stamina)
            #expect(status.dailyCurrent == daily)
            let snapshot = try JSONEncoder().encode(status)
            #expect(try JSONDecoder().decode(MihoyoDailyStatus.self, from: snapshot) == status)
        }
        let requests = WebPageMetadataURLProtocol.receivedRequests
        #expect(requests.count == 4)
        #expect(requests.compactMap(\.url) == [pollURL] + urls)
        for (request, spec) in zip(requests.dropFirst(), cases) {
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "x-rpc-client_type") == spec.2)
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            #expect(cookie.contains("stoken=v2_test-token"))
            #expect(cookie.contains("mid=mid"))
            #expect(!cookie.contains("cookie_token"))
            #expect(request.value(forHTTPHeaderField: "DS")?.split(separator: ",").count == 3)
        }

        let previous = Data(#"{"accountID":"100001","stokenV2":"v2_test-token","mid":"mid","deviceID":"device-id","cookieToken":"obsolete","ltoken":"obsolete","deviceFP":"obsolete"}"#.utf8)
        let decoded = try JSONDecoder().decode(MihoyoLoginSession.self, from: previous)
        #expect(decoded == Self.mihoyoSession())
    }

    @Test func mihoyoGameRefreshIntervalDefaultsClampsAndPersists() throws {
        let legacyData = Data(#"{"function":"genshinStatus"}"#.utf8)
        let legacyConfiguration = try JSONDecoder().decode(DeckKeyConfiguration.self, from: legacyData)
        #expect(legacyConfiguration.mihoyoGame.refreshIntervalMinutes == 30)

        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.genshinStatus, to: 3)

        #expect(state.mihoyoGameConfiguration(for: 3).refreshIntervalMinutes == 30)
        let didSetMinimumInterval = state.setMihoyoGameRefreshIntervalMinutes(0, for: 3)
        #expect(didSetMinimumInterval)
        #expect(state.mihoyoGameConfiguration(for: 3).refreshIntervalMinutes == 1)
        let didSetMaximumInterval = state.setMihoyoGameRefreshIntervalMinutes(2_000, for: 3)
        #expect(didSetMaximumInterval)
        #expect(state.mihoyoGameConfiguration(for: 3).refreshIntervalMinutes == 1_440)
        let didSetInterval = state.setMihoyoGameRefreshIntervalMinutes(45, for: 3)
        #expect(didSetInterval)

        let configuration = try #require(state.configuration(for: 3))
        let data = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(DeckKeyConfiguration.self, from: data)
        #expect(restored.mihoyoGame.refreshIntervalMinutes == 45)
        #expect(restored.mihoyoGame.lastResult == nil)
    }

    @Test func sub2APICapacityResponseParsesGroupNamesAndIDs() throws {
        let data = Data("""
        {"code":0,"message":"success","data":{"items":[{"group_id":61711,"group_name":"OpenAI账号模式","group_platform":"openai","concurrency_used":1,"concurrency_max":2131,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0},{"group_id":18,"group_name":"TEAM共享号池","group_platform":"openai","concurrency_used":0,"concurrency_max":0,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0},{"group_id":59,"group_name":"CODEX【兜底】","group_platform":"openai","concurrency_used":0,"concurrency_max":0,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0},{"group_id":1197,"group_name":"FREE共享号池","group_platform":"openai","concurrency_used":0,"concurrency_max":3,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0},{"group_id":1198,"group_name":"PRO共享号池","group_platform":"openai","concurrency_used":6,"concurrency_max":705,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0},{"group_id":1215,"group_name":"PLUS共享号池","group_platform":"openai","concurrency_used":37,"concurrency_max":3332,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0},{"group_id":63196,"group_name":"OPENAI官key【生图专用· 倍率*8】","group_platform":"openai","concurrency_used":0,"concurrency_max":10000,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0}],"total":{"group_id":0,"group_name":"","group_platform":"","concurrency_used":44,"concurrency_max":16171,"sessions_used":0,"sessions_max":0,"rpm_used":0,"rpm_max":0}}}
        """.utf8)

        let response = try JSONDecoder().decode(Sub2APICapacityResponse.self, from: data)

        #expect(response.code == .success)
        #expect(response.data?.items.map(\.groupID) == [61711, 18, 59, 1197, 1198, 1215, 63196])
        let plusPool = try #require(response.data?.items.first(where: { $0.groupID == 1215 }))
        #expect(plusPool.groupName == "PLUS共享号池")
        #expect(plusPool.availableConcurrency == 3295)
        #expect(response.data?.total.concurrencyMax == 16171)
    }

    @Test func sub2APIStringTokenErrorCodesDecodeAsBusinessErrors() throws {
        let invalidTokenData = Data(#"{"code":"INVALID_TOKEN","message":"Invalid token"}"#.utf8)
        let expiredTokenData = Data(#"{"code":"TOKEN_EXPIRED","message":"Token has expired"}"#.utf8)

        let invalidTokenResponse = try JSONDecoder().decode(Sub2APICapacityResponse.self, from: invalidTokenData)
        let expiredTokenResponse = try JSONDecoder().decode(Sub2APICapacityResponse.self, from: expiredTokenData)

        #expect(invalidTokenResponse.code == .invalidToken)
        #expect(invalidTokenResponse.indicatesInvalidToken)
        #expect(!invalidTokenResponse.indicatesTokenExpired)
        #expect(invalidTokenResponse.data == nil)
        #expect(expiredTokenResponse.code == .tokenExpired)
        #expect(expiredTokenResponse.indicatesTokenExpired)
        #expect(!expiredTokenResponse.indicatesInvalidToken)
        #expect(expiredTokenResponse.data == nil)
    }

    @Test func sub2APIDailyCostFetcherEncodesTimezonesAndParsesActualCost() async throws {
        let timezoneIDs = ["UTC", "Asia/Shanghai", TimeZone.current.identifier]
        let expectedURLs = try timezoneIDs.map {
            try Sub2APIBaseURL("api.example.com").dailyCostURL(timezoneID: $0)
        }
        #expect(expectedURLs[1].absoluteString.hasSuffix("timezone=Asia%2FShanghai"))
        if TimeZone.current.identifier.contains("/") {
            #expect(expectedURLs[2].absoluteString.contains("%2F"))
        }
        var stubs = expectedURLs.reduce(into: [URL: WebPageMetadataURLProtocol.Stub]()) { result, url in
            result[url] = .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"code":0,"data":{"today_actual_cost":"12.345"}}"#.utf8)
            )
        }
        let invalidURL = try Sub2APIBaseURL("api.example.com/invalid")
            .dailyCostURL(timezoneID: "UTC")
        stubs[invalidURL] = .init(
            statusCode: 200,
            mimeType: "application/json",
            data: Data(#"{"code":0,"data":{"today_actual_cost":true}}"#.utf8)
        )
        WebPageMetadataURLProtocol.setStubs(stubs)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = Sub2APIFetcher(urlSession: URLSession(configuration: configuration))

        for timezoneID in timezoneIDs {
            let result = await fetcher.fetchDailyCost(
                baseURL: "api.example.com",
                timezoneID: timezoneID,
                bearerKey: "token"
            )
            #expect(result == .success(actualCost: 12.345))
            #expect(result.displayValue == "12.35")
        }
        let invalid = await fetcher.fetchDailyCost(
            baseURL: "api.example.com/invalid",
            timezoneID: "UTC",
            bearerKey: "token"
        )
        #expect(invalid == .networkError("响应缺少有效今日消费"))
        #expect(Set(WebPageMetadataURLProtocol.receivedRequests.compactMap(\.url)) == Set(expectedURLs + [invalidURL]))
    }

    @Test func sub2APIDailyCostConfigurationPersistsTimezoneWithoutSecretAndRendersThreeLines() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "secret-token"), for: 3)
        _ = state.setSub2APIServiceName("消费服务", for: 3)
        _ = state.setSub2APIDailyCostUnit("¥", for: 3)
        _ = state.setSub2APIDailyCostTimezone(.beijing, for: 3)
        _ = state.setSub2APIDailyCostLastResult(.success(actualCost: 8.5), for: 3)

        let display = try #require(state.displays(for: .h200Prototype).first(where: { $0.id == 3 }))
        #expect(display.sub2APIButtonContent?.serviceName == "消费服务")
        #expect(display.sub2APIButtonContent?.groupName == "今日消费")
        #expect(display.sub2APIButtonContent?.availableConcurrencyText == "¥8.50")

        let encoded = try JSONEncoder().encode(try #require(state.configuration(for: 3)))
        let payload = try #require(String(data: encoded, encoding: .utf8))
        #expect(!payload.contains("secret-token"))
        let decoded = try JSONDecoder().decode(DeckKeyConfiguration.self, from: encoded)
        #expect(decoded.sub2APIDailyCost.timezone == .beijing)
        #expect(decoded.sub2APIDailyCost.unit == "¥")
        #expect(decoded.sub2APIDailyCost.customServiceName == "消费服务")
        #expect(decoded.sub2APIDailyCost.lastResult == .success(actualCost: 8.5))
    }

    @MainActor
    @Test func sub2APIDailyCostMergesOnlySameSourceAndEffectiveTimezone() async throws {
        let fetcher = FakeSub2APIFetcher(
            dailyCostResults: [.success(actualCost: 1), .success(actualCost: 2)]
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        for keyID in [3, 4, 5] { _ = state.assign(.sub2APIDailyCost, to: keyID) }
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let sourceID = state.configuration(for: 3)?.sub2APIDataSourceConfiguration.instanceID
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 4)
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 5)
        _ = state.setSub2APIDailyCostTimezone(.beijing, for: 5)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil { fetcher.dailyCostRequests.count == 2 }
        let requests = fetcher.dailyCostRequests
        #expect(requests.filter { $0.timezoneID == TimeZone.current.identifier }.count == 1)
        #expect(requests.filter { $0.timezoneID == "Asia/Shanghai" }.count == 1)
    }

    @MainActor
    @Test func sub2APIDailyCostTimezoneChangeCancelsOldResultAndPersistsSelection() async throws {
        let fetcher = FakeSub2APIFetcher(
            dailyCostResults: [.success(actualCost: 99), .success(actualCost: 7)],
            dailyCostFetchDelaySequenceNanoseconds: [200_000_000, 10_000_000]
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let store = FakeDeckConfigurationStore(loadedState: state)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil { fetcher.dailyCostRequests.count == 1 }
        model.selectKey(keyID: 3)
        model.setSelectedSub2APIDailyCostTimezone(.standard)
        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 2
                && model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                    == .success(actualCost: 7)
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult == .success(actualCost: 7))
        #expect(store.savedStates.last?.sub2APIDailyCostConfiguration(for: 3).timezone == .standard)
    }

    @MainActor
    @Test func sub2APIDailyCostCancellationLifecycleInvalidatesPendingRequestIDs() async throws {
        let fetcher = FakeSub2APIFetcher(
            dailyCostResults: Array(repeating: .success(actualCost: 99), count: 4),
            dailyCostFetchDelaySequenceNanoseconds: Array(repeating: 200_000_000, count: 4)
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 1
                && model.pendingSub2APIDailyCostRequestIDs.count == 1
        }
        let initialRequestID = try #require(model.pendingSub2APIDailyCostRequestIDs.first)

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIDailyCostTimezone(.standard)
        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 2
                && model.pendingSub2APIDailyCostRequestIDs.count == 1
        }
        let timezoneRequestID = try #require(model.pendingSub2APIDailyCostRequestIDs.first)
        #expect(timezoneRequestID != initialRequestID)
        #expect(!model.pendingSub2APIDailyCostRequestIDs.contains(initialRequestID))

        model.setSelectedSub2APIBaseURL("api2.example.com")
        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 3
                && model.pendingSub2APIDailyCostRequestIDs.count == 1
        }
        let configurationRequestID = try #require(model.pendingSub2APIDailyCostRequestIDs.first)
        #expect(configurationRequestID != timezoneRequestID)
        #expect(!model.pendingSub2APIDailyCostRequestIDs.contains(timezoneRequestID))

        let initialPageID = model.interactionState.currentPageID
        model.addRootPageAfterCurrent()
        #expect(model.pendingSub2APIDailyCostRequestIDs.isEmpty)

        model.selectRootPage(pageID: initialPageID)
        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 4
                && model.pendingSub2APIDailyCostRequestIDs.count == 1
        }
        let resumedRequestID = try #require(model.pendingSub2APIDailyCostRequestIDs.first)
        #expect(resumedRequestID != configurationRequestID)

        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.tally)
        #expect(model.pendingSub2APIDailyCostRequestIDs.isEmpty)
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(model.pendingSub2APIDailyCostRequestIDs.isEmpty)
        #expect(model.interactionState.configuration(for: 3)?.function == .tally)
    }

    @MainActor
    @Test func sub2APIQueryKindsShareSourceButRequestAndKeepIntervalsIndependently() async throws {
        let item = Self.sub2APICapacityItem(groupID: 10, groupName: "号池", availableConcurrency: 8)
        let fetcher = FakeSub2APIFetcher(
            results: [.success(item: item)],
            groupListResults: [.success(items: [item])],
            balanceResults: [.success(remaining: 9)],
            dailyCostResults: [.success(actualCost: 3)]
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2API, to: 3)
        _ = state.assign(.sub2APIBalance, to: 4)
        _ = state.assign(.sub2APIDailyCost, to: 5)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        _ = state.setSub2APITargetGroupID(10, for: 3)
        _ = state.setSub2APIRefreshInterval(5, for: 3)
        _ = state.setSub2APIRefreshInterval(10, for: 4)
        _ = state.setSub2APIRefreshInterval(15, for: 5)
        let sourceID = state.configuration(for: 3)?.sub2APIDataSourceConfiguration.instanceID
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 4)
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 5)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && fetcher.balanceRequests.count == 1
                && fetcher.dailyCostRequests.count == 1
        }

        #expect(model.interactionState.resolvedSub2APIDataSourceInstanceID(for: 3) == sourceID)
        #expect(model.interactionState.resolvedSub2APIDataSourceInstanceID(for: 4) == sourceID)
        #expect(model.interactionState.resolvedSub2APIDataSourceInstanceID(for: 5) == sourceID)
        #expect(model.interactionState.resolvedSub2APIRefreshInterval(for: 3) == 5)
        #expect(model.interactionState.resolvedSub2APIRefreshInterval(for: 4) == 10)
        #expect(model.interactionState.resolvedSub2APIRefreshInterval(for: 5) == 15)
    }

    @MainActor
    @Test func physicalButtonPressRefreshesSub2APIDailyCost() async throws {
        let fetcher = FakeSub2APIFetcher(dailyCostResults: [
            .success(actualCost: 1),
            .success(actualCost: 2),
        ])
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                == .success(actualCost: 1)
        }
        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))

        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 2
                && model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                    == .success(actualCost: 2)
        }
    }

    @MainActor
    @Test func sub2APIDailyCostAutomaticallyRefreshesAtItsOwnInterval() async throws {
        // 脚本值只给首抓；定时间隔的后续抓取返回同一终值，避免结果耗尽后
        // 默认错误值覆盖 lastResult 造成 50ms 窗口竞态
        let fetcher = FakeSub2APIFetcher(
            dailyCostResults: [.success(actualCost: 1)],
            defaultDailyCostResult: .success(actualCost: 2)
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        _ = state.setSub2APIRefreshInterval(5, for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        try await Self.waitUntil {
            fetcher.dailyCostRequests.count >= 2
                && model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                    == .success(actualCost: 2)
        }
    }

    @MainActor
    @Test func sub2APIDailyCostRefreshesExpiringTokenAndPersistsRotation() async throws {
        let expiringAuth = Sub2APIAuthInfo(
            accessToken: "expired-access",
            refreshToken: "source-refresh",
            tokenExpiresAt: 0
        )
        let refreshedAuth = Sub2APIAuthInfo(
            accessToken: "refreshed-access",
            refreshToken: "rotated-refresh",
            tokenExpiresAt: 4_102_444_800_000
        )
        let fetcher = FakeSub2APIFetcher(
            dailyCostResults: [.success(actualCost: 4)],
            refreshResults: [refreshedAuth]
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(try #require(expiringAuth.jsonString()), for: 3)
        let store = FakeDeckConfigurationStore(loadedState: state)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                == .success(actualCost: 4)
        }

        #expect(fetcher.refreshRequests == [
            .init(baseURL: "api.example.com", refreshToken: "source-refresh"),
        ])
        #expect(fetcher.dailyCostRequests.first?.bearerKey == "refreshed-access")
        #expect(Sub2APIAuthInfo.parse(
            from: model.interactionState.sub2APIDailyCostConfiguration(for: 3).bearerKey
        ) == refreshedAuth)
        #expect(Sub2APIAuthInfo.parse(
            from: store.savedStates.last?.sub2APIDailyCostConfiguration(for: 3).bearerKey ?? ""
        ) == refreshedAuth)
    }

    @MainActor
    @Test func localTimezoneChangeDuringDailyCostRequestRefetchesWithoutStaleWriteOrLock() async throws {
        var localTimezoneID = "America/Edmonton"
        let fetcher = FakeSub2APIFetcher(
            dailyCostResults: [
                .success(actualCost: 5),
                .success(actualCost: 99),
                .success(actualCost: 7),
            ],
            dailyCostFetchDelaySequenceNanoseconds: [nil, 100_000_000, 250_000_000]
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIDailyCost, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        _ = state.setSub2APIDailyCostUnit("¥", for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000,
            sub2APILocalTimezoneIDResolver: { localTimezoneID }
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                == .success(actualCost: 5)
        }
        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Self.waitUntil { fetcher.dailyCostRequests.count == 2 }
        localTimezoneID = "Asia/Shanghai"

        try await Self.waitUntil {
            fetcher.dailyCostRequests.count == 3
                && model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult == nil
        }
        let clearedDisplay = try #require(
            model.interactionState.displays(for: .h200Prototype).first(where: { $0.id == 3 })
        )
        #expect(clearedDisplay.sub2APIButtonContent?.availableConcurrencyText != "¥5")

        try await Self.waitUntil {
            model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult
                == .success(actualCost: 7)
        }
        #expect(fetcher.dailyCostRequests.map(\.timezoneID) == [
            "America/Edmonton",
            "America/Edmonton",
            "Asia/Shanghai",
        ])
        #expect(model.interactionState.sub2APIDailyCostConfiguration(for: 3).lastResult != .success(actualCost: 99))
    }

    @Test func sub2APIBalanceFetcherParsesAuthMeBalanceAndFormatsValues() async throws {
        let integerURL = try #require(URL(string: "https://api.example.com/integer/api/v1/auth/me"))
        let decimalURL = try #require(URL(string: "https://api.example.com/decimal/api/v1/auth/me"))
        let invalidURL = try #require(URL(string: "https://api.example.com/invalid/api/v1/auth/me"))
        let malformedURL = try #require(URL(string: "https://api.example.com/malformed/api/v1/auth/me"))
        WebPageMetadataURLProtocol.setStubs([
            integerURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"code":0,"message":"success","data":{"balance":12}}"#.utf8)
            ),
            decimalURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"code":0,"message":"success","data":{"balance":"3.456"}}"#.utf8)
            ),
            invalidURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"code":"INVALID_TOKEN","message":"Invalid token","data":{"balance":99}}"#.utf8)
            ),
            malformedURL: .init(
                statusCode: 200,
                mimeType: "application/json",
                data: Data(#"{"code":0,"message":"success","data":{"balance":true}}"#.utf8)
            ),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = Sub2APIFetcher(urlSession: URLSession(configuration: configuration))

        let integer = await fetcher.fetchBalance(baseURL: "api.example.com/integer", bearerKey: "token")
        let decimal = await fetcher.fetchBalance(baseURL: "api.example.com/decimal", bearerKey: "token")
        let invalid = await fetcher.fetchBalance(baseURL: "api.example.com/invalid", bearerKey: "token")
        let malformed = await fetcher.fetchBalance(baseURL: "api.example.com/malformed", bearerKey: "token")

        #expect(integer == .success(remaining: 12))
        #expect(integer.displayValue == "12")
        #expect(decimal == .success(remaining: 3.456))
        #expect(decimal.displayValue == "3.46")
        #expect(invalid == .invalidToken)
        #expect(malformed == .networkError("响应缺少有效余额"))
        #expect(WebPageMetadataURLProtocol.receivedRequests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Bearer token"
        })
    }

    @Test func sub2APIBalanceConfigurationUsesSharedSourceContractAndKeepsSecretsOutOfPayload() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIBalance, to: 3)
        _ = state.assign(.sub2APIBalance, to: 4)
        _ = state.assign(.sub2API, to: 5)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIRefreshInterval(45, for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "secret-token"), for: 3)
        let sourceID = state.configuration(for: 3)?.sub2APIDataSourceConfiguration.instanceID
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 4)
        _ = state.setSub2APIRefreshInterval(90, for: 5)
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 5)

        #expect(state.resolvedSub2APIRefreshInterval(for: 4) == 45)
        #expect(state.resolvedSub2APIRefreshInterval(for: 5) == 90)
        #expect(state.resolvedSub2APIBaseURL(for: 5) == "api.example.com")
        #expect(state.resolvedSub2APIBearerKey(for: 5).contains("secret-token"))

        let encoded = try JSONEncoder().encode(try #require(state.configuration(for: 3)))
        let payload = try #require(String(data: encoded, encoding: .utf8))
        #expect(!payload.contains("secret-token"))

        _ = state.setSub2APIDataSourceInstanceID(nil, for: 4)
        let custom = try #require(state.configuration(for: 4)?.sub2APIBalance)
        #expect(custom.dataSourceInstanceID == nil)
        #expect(custom.baseURL.isEmpty)
        #expect(custom.bearerKey.isEmpty)
    }

    @MainActor
    @Test func sharedSub2APIBalanceUsesOneRequestAndPressRefreshesAllConsumers() async throws {
        let fetcher = FakeSub2APIFetcher(balanceResults: [
            .success(remaining: 12.345),
            .success(remaining: 7),
        ])
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        _ = loadedState.assign(.sub2APIBalance, to: 3)
        _ = loadedState.assign(.sub2APIBalance, to: 4)
        _ = loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        _ = loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        _ = loadedState.setSub2APIServiceName("主服务", for: 3)
        _ = loadedState.setSub2APIBalanceUnit("USD", for: 3)
        let sourceID = loadedState.configuration(for: 3)?.sub2APIDataSourceConfiguration.instanceID
        _ = loadedState.setSub2APIDataSourceInstanceID(sourceID, for: 4)
        _ = loadedState.setSub2APIServiceName("副服务", for: 4)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 1_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.balanceRequests.count == 1
                && model.interactionState.sub2APIBalanceConfiguration(for: 3).lastResult == .success(remaining: 12.345)
                && model.interactionState.sub2APIBalanceConfiguration(for: 4).lastResult == .success(remaining: 12.345)
        }
        let displays = model.interactionState.displays(for: .h200Prototype)
        let sourceDisplay = try #require(displays.first(where: { $0.id == 3 }))
        let consumerDisplay = try #require(displays.first(where: { $0.id == 4 }))
        #expect(sourceDisplay.sub2APIButtonContent?.serviceName == "主服务")
        #expect(sourceDisplay.sub2APIButtonContent?.groupName == "余额")
        #expect(sourceDisplay.sub2APIButtonContent?.availableConcurrencyText == "USD12.35")
        #expect(consumerDisplay.sub2APIButtonContent?.serviceName == "副服务")

        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Self.waitUntil {
            fetcher.balanceRequests.count == 2
                && model.interactionState.sub2APIBalanceConfiguration(for: 3).lastResult == .success(remaining: 7)
                && model.interactionState.sub2APIBalanceConfiguration(for: 4).lastResult == .success(remaining: 7)
        }
        #expect(fetcher.balanceRequests == [
            .init(baseURL: "api.example.com", bearerKey: "token"),
            .init(baseURL: "api.example.com", bearerKey: "token"),
        ])
    }

    @MainActor
    @Test func balanceAndCapacitySharingSourceStillRequestSeparateEndpoints() async throws {
        let item = Self.sub2APICapacityItem(groupID: 10, groupName: "号池", availableConcurrency: 8)
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [.success(items: [item])],
            balanceResults: [.success(remaining: 9)]
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIBalance, to: 3)
        _ = state.assign(.sub2API, to: 4)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let sourceID = state.configuration(for: 3)?.sub2APIDataSourceConfiguration.instanceID
        _ = state.setSub2APIDataSourceInstanceID(sourceID, for: 4)
        _ = state.setSub2APITargetGroupID(10, for: 4)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.balanceRequests.count == 1 && fetcher.groupListRequests.count == 1
        }
        #expect(fetcher.requests.isEmpty)
    }

    @Test func sub2APIBalanceFailureKeepsServiceAndBalanceLabels() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIBalance, to: 3)
        _ = state.setSub2APIServiceName("测试服务", for: 3)
        _ = state.setSub2APIBalanceLastResult(.networkError("离线"), for: 3)

        let display = try #require(state.displays(for: .h200Prototype).first(where: { $0.id == 3 }))
        #expect(display.sub2APIButtonContent?.serviceName == "测试服务")
        #expect(display.sub2APIButtonContent?.groupName == "余额")
        #expect(display.sub2APIButtonContent?.availableConcurrencyText == "失败")
    }

    @Test func sub2APIBalanceJoinsCurrencyAndValueWithoutSpace() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIBalance, to: 3)
        _ = state.setSub2APIBalanceUnit("¥", for: 3)
        _ = state.setSub2APIBalanceLastResult(.success(remaining: 42.33), for: 3)

        let display = try #require(state.displays(for: .h200Prototype).first(where: { $0.id == 3 }))
        #expect(display.sub2APIButtonContent?.availableConcurrencyText == "¥42.33")
    }

    @Test func sub2APIBalanceUnitDefaultsToEmptyWithoutCurrencyFallback() throws {
        let configuration = DeckKeySub2APIBalanceConfiguration()
        #expect(configuration.unit.isEmpty)
        #expect(configuration.displayUnit.isEmpty)
    }

    @MainActor
    @Test func sub2APIBalanceAutomaticallyRefreshesAtItsOwnInterval() async throws {
        // 同 dailyCost：默认值即终值，保证 lastResult 稳定等于定时间隔抓取结果
        let fetcher = FakeSub2APIFetcher(
            balanceResults: [.success(remaining: 5)],
            defaultBalanceResult: .success(remaining: 4)
        )
        var state = DeckGridInteractionState(layout: .h200Prototype)
        _ = state.assign(.sub2APIBalance, to: 3)
        _ = state.setSub2APIBaseURL("api.example.com", for: 3)
        _ = state.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        _ = state.setSub2APIRefreshInterval(5, for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        try await Self.waitUntil {
            fetcher.balanceRequests.count >= 2
                && model.interactionState.sub2APIBalanceConfiguration(for: 3).lastResult
                    == .success(remaining: 4)
        }
    }

    // MARK: - New API 余额运行时

    @Test("New API 余额 API Key 存入独立 Keychain 集合且删除按键后清理孤儿")
    func newAPIBalanceCredentialRoundTripAndOrphanCleanupInRealStore() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let newAPICredentials = FakeSub2APICredentialStore()
        let sub2APICredentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: sub2APICredentials,
            newAPICredentialStore: newAPICredentials
        )

        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIBalance, to: 3)
        state.setNewAPIBalanceBaseURL("https://api.example.com", for: 3)
        state.setNewAPIBalanceAPIKey("sk-balance-key", for: 3)
        let credentialID = try #require(state.newAPIBalanceConfiguration(for: 3).credentialID)
        #expect(store.saveInteractionState(state, for: .h200Prototype) == .success)

        let storedPayload = try #require(String(
            data: defaults.data(forKey: "deckConfiguration") ?? Data(),
            encoding: .utf8
        ))
        #expect(!storedPayload.contains("apiKey"))
        #expect(!storedPayload.contains("sk-balance-key"))
        #expect(newAPICredentials.savedBearerKeys[credentialID] == "sk-balance-key")
        #expect(sub2APICredentials.saveCallCount == 0)

        var reloaded = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(reloaded.newAPIBalanceConfiguration(for: 3).apiKey == "sk-balance-key")
        #expect(reloaded.newAPIBalanceConfiguration(for: 3).credentialID == credentialID)

        reloaded.clearFunction(keyID: 3)
        #expect(store.saveInteractionState(reloaded, for: .h200Prototype) == .success)
        #expect(newAPICredentials.deletedCredentialIDs.contains(credentialID))
        #expect(newAPICredentials.savedBearerKeys[credentialID] == nil)

        let afterCleanup = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(afterCleanup.configuration(for: 3)?.function == DeckKeyFunction.none)
        #expect(afterCleanup.newAPIBalanceConfiguration(for: 3).apiKey.isEmpty)
    }

    @Test("New API 历史明文 API Key 由 store 在解码前一次性迁入 Keychain")
    func userDefaultsStoreMigratesLegacyNewAPIPlaintextAPIKeyBeforeDecoding() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let newAPICredentials = FakeSub2APICredentialStore()
        let sub2APICredentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: sub2APICredentials,
            newAPICredentialStore: newAPICredentials
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"newAPIBalance","newAPIBalance":{"instanceID":"legacy-instance","baseURL":"https://api.example.com","apiKey":"sk-legacy-plain","refreshInterval":45}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))
        let credentialID = try #require(restored.newAPIBalanceConfiguration(for: 3).credentialID)

        #expect(restored.configuration(for: 3)?.function == .newAPIBalance)
        #expect(restored.newAPIBalanceConfiguration(for: 3).apiKey == "sk-legacy-plain")
        #expect(restored.newAPIBalanceConfiguration(for: 3).baseURL == "https://api.example.com")
        #expect(restored.newAPIBalanceConfiguration(for: 3).refreshInterval == 45)
        #expect(newAPICredentials.savedBearerKeys[credentialID] == "sk-legacy-plain")
        #expect(sub2APICredentials.saveCallCount == 0)
        #expect(defaults.stringArray(forKey: "\(storageKey).newAPICredentialIDs") == [credentialID])
        #expect(!rewrittenJSON.contains("sk-legacy-plain"))
        #expect(!rewrittenJSON.contains("apiKey"))

        // 明文已从存储移除：再次加载只从 Keychain 注入，不产生新的 Keychain 写入。
        let reloaded = try #require(store.loadInteractionState(for: .h200Prototype))
        #expect(reloaded.newAPIBalanceConfiguration(for: 3).apiKey == "sk-legacy-plain")
        #expect(newAPICredentials.saveCallCount == 1)
    }

    @Test("New API 历史明文迁移失败时移除明文且不保留凭据引用")
    func failedNewAPIPlaintextMigrationDeletesPlaintextAndCredentialReference() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let newAPICredentials = FakeSub2APICredentialStore(saveError: .keychain(errSecAuthFailed))
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore(),
            newAPICredentialStore: newAPICredentials
        )
        defaults.set(
            Data(#"{"version":2,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"newAPIBalance","newAPIBalance":{"baseURL":"https://api.example.com","apiKey":"sk-failing-plain"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))

        #expect(restored.newAPIBalanceConfiguration(for: 3).apiKey.isEmpty)
        #expect(restored.newAPIBalanceConfiguration(for: 3).credentialID == nil)
        #expect(newAPICredentials.saveCallCount == 1)
        #expect(!rewrittenJSON.contains("sk-failing-plain"))
        #expect(!rewrittenJSON.contains("apiKey"))
    }

    @Test("不支持版本携带 New API 明文 API Key 时整个 payload 被丢弃")
    func userDefaultsStoreDeletesUnsupportedVersionContainingNewAPIPlaintextAPIKey() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let newAPICredentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore(),
            newAPICredentialStore: newAPICredentials
        )
        defaults.set(
            Data(#"{"version":99,"layoutIdentifier":"h200Prototype","keys":[],"pages":[{"id":"root","keys":[{"id":3,"configuration":{"function":"newAPIBalance","newAPIBalance":{"apiKey":"sk-future-plain"}}}]}],"rootPageIDs":["root"]}"#.utf8),
            forKey: storageKey
        )

        #expect(store.loadInteractionState(for: .h200Prototype) == nil)
        #expect(defaults.data(forKey: storageKey) == nil)
        #expect(newAPICredentials.savedBearerKeys.isEmpty)
    }

    @Test("New API 历史明文 API Key 在 v1 顶层 keys 布局下同样完成迁移")
    func userDefaultsStoreMigratesLegacyNewAPIPlaintextAPIKeyInV1Layout() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }
        let storageKey = "deckConfiguration"
        let newAPICredentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: storageKey,
            credentialStore: FakeSub2APICredentialStore(),
            newAPICredentialStore: newAPICredentials
        )
        defaults.set(
            Data(#"{"version":1,"layoutIdentifier":"h200Prototype","keys":[{"id":5,"configuration":{"function":"newAPIBalance","newAPIBalance":{"baseURL":"https://api.example.com","apiKey":"sk-v1-plain"}}}],"pages":[],"rootPageIDs":[]}"#.utf8),
            forKey: storageKey
        )

        let restored = try #require(store.loadInteractionState(for: .h200Prototype))
        let rewrittenData = try #require(defaults.data(forKey: storageKey))
        let rewrittenJSON = try #require(String(data: rewrittenData, encoding: .utf8))
        let credentialID = try #require(restored.newAPIBalanceConfiguration(for: 5).credentialID)

        #expect(restored.newAPIBalanceConfiguration(for: 5).apiKey == "sk-v1-plain")
        #expect(restored.newAPIBalanceConfiguration(for: 5).baseURL == "https://api.example.com")
        #expect(newAPICredentials.savedBearerKeys[credentialID] == "sk-v1-plain")
        #expect(defaults.stringArray(forKey: "\(storageKey).newAPICredentialIDs") == [credentialID])
        #expect(!rewrittenJSON.contains("sk-v1-plain"))
        #expect(!rewrittenJSON.contains("apiKey"))
    }

    @MainActor
    @Test func newAPIBalanceRefreshesOnLaunchAndPressUpdatesDisplay() async throws {
        let fetcher = FakeNewAPIBalanceFetcher(results: [
            .success(remaining: 8.75),
            .success(remaining: 6),
        ])
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIBalance, to: 3)
        loadedState.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        loadedState.setNewAPIBalanceAPIKey("sk-token", for: 3)
        loadedState.setNewAPIBalanceServiceName("主站", for: 3)
        loadedState.setNewAPIBalanceUnit("$", for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIBalanceFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                    == .success(remaining: 8.75)
        }
        #expect(fetcher.requests == [.init(baseURL: "api.example.com", apiKey: "sk-token")])
        let display = try #require(
            model.interactionState.displays(for: .h200Prototype).first(where: { $0.id == 3 })
        )
        #expect(display.sub2APIButtonContent?.serviceName == "主站")
        #expect(display.sub2APIButtonContent?.groupName == "余额")
        #expect(display.sub2APIButtonContent?.availableConcurrencyText == "$8.75")
        #expect(display.subtitle == "主站 余额")
        // 刷新成功后必须以局部包把新值推给 H200。
        try await Self.waitUntil {
            syncer.partialDisplays.contains { displays in
                displays.first(where: { $0.id == 3 })?.sub2APIButtonContent?.availableConcurrencyText == "$8.75"
            }
        }

        // 输入 index 为行主序 0 基：key 3 对应 index 2
        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Self.waitUntil {
            fetcher.requests.count == 2
                && model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                    == .success(remaining: 6)
        }
        let pressedDisplay = try #require(
            model.interactionState.displays(for: .h200Prototype).first(where: { $0.id == 3 })
        )
        #expect(pressedDisplay.sub2APIButtonContent?.availableConcurrencyText == "$6")
    }

    @MainActor
    @Test func newAPIBalanceFailureKeepsLastSuccessfulSnapshot() async throws {
        let fetcher = FakeNewAPIBalanceFetcher(results: [
            .success(remaining: 8.75),
            .networkError("离线"),
        ])
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIBalance, to: 3)
        loadedState.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        loadedState.setNewAPIBalanceAPIKey("sk-token", for: 3)
        loadedState.setNewAPIBalanceServiceName("主站", for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIBalanceFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                == .success(remaining: 8.75)
        }
        #expect(
            model.interactionState.newAPIBalanceConfiguration(for: 3).lastSuccessfulSnapshot
                == .success(remaining: 8.75)
        )

        // 输入 index 为行主序 0 基：key 3 对应 index 2
        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Self.waitUntil {
            fetcher.requests.count == 2
                && model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                    == .networkError("离线")
        }
        let afterFailure = model.interactionState.newAPIBalanceConfiguration(for: 3)
        #expect(afterFailure.lastSuccessfulSnapshot == .success(remaining: 8.75))
        let display = try #require(
            model.interactionState.displays(for: .h200Prototype).first(where: { $0.id == 3 })
        )
        #expect(display.sub2APIButtonContent?.availableConcurrencyText == "失败")
        #expect(display.subtitle == "主站 余额")
    }

    @MainActor
    @Test func newAPIBalanceDoesNotFetchWithIncompleteConfiguration() async throws {
        let fetcher = FakeNewAPIBalanceFetcher(defaultResult: .success(remaining: 1))
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIBalance, to: 3)
        loadedState.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIBalanceFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        try await Task.sleep(nanoseconds: 150_000_000)

        #expect(fetcher.requests.isEmpty)
    }

    @MainActor
    @Test func newAPIBalanceUnauthorizedPausesAutomaticRefresh() async throws {
        let fetcher = FakeNewAPIBalanceFetcher(results: [
            .success(remaining: 8.75),
            .unauthorized,
        ])
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIBalance, to: 3)
        loadedState.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        loadedState.setNewAPIBalanceAPIKey("sk-token", for: 3)
        loadedState.setNewAPIBalanceRefreshInterval(5, for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIBalanceFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 2
                && model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                    == .unauthorized
        }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(fetcher.requests.count == 2)
        #expect(
            model.interactionState.newAPIBalanceConfiguration(for: 3).lastSuccessfulSnapshot
                == .success(remaining: 8.75)
        )
    }

    @MainActor
    @Test func newAPIBalanceStaleResultAfterConfigChangeDoesNotOverrideLatest() async throws {
        let fetcher = FakeNewAPIBalanceFetcher(
            results: [.success(remaining: 1), .success(remaining: 2)],
            fetchDelayNanoseconds: 120_000_000
        )
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIBalance, to: 3)
        loadedState.select(keyID: 3)
        loadedState.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        loadedState.setNewAPIBalanceAPIKey("sk-token", for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIBalanceFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { fetcher.requests.count == 1 }
        model.setSelectedNewAPIBalanceBaseURL("api2.example.com")
        try await Self.waitUntil {
            fetcher.requests.count == 2
                && model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                    == .success(remaining: 2)
        }
        try await Task.sleep(nanoseconds: 200_000_000)

        #expect(fetcher.requests.map(\.baseURL) == ["api.example.com", "api2.example.com"])
        #expect(
            model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                == .success(remaining: 2)
        )
        #expect(
            model.interactionState.newAPIBalanceConfiguration(for: 3).lastSuccessfulSnapshot
                == .success(remaining: 2)
        )
    }

    @MainActor
    @Test func newAPIBalanceResumesWithFreshSnapshotWithoutImmediateRefresh() async throws {
        let fetcher = FakeNewAPIBalanceFetcher(defaultResult: .success(remaining: 8.75))
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        loadedState.assign(.newAPIBalance, to: 3)
        loadedState.setNewAPIBalanceBaseURL("api.example.com", for: 3)
        loadedState.setNewAPIBalanceAPIKey("sk-token", for: 3)
        loadedState.setNewAPIBalanceLastResult(.success(remaining: 8.75), for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            newAPIBalanceFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        try await Task.sleep(nanoseconds: 150_000_000)

        #expect(fetcher.requests.isEmpty)
        #expect(
            model.interactionState.newAPIBalanceConfiguration(for: 3).lastResult
                == .success(remaining: 8.75)
        )
    }

    @Test("New API 余额经 H200 按键图标渲染输出可绘制内容")
    func newAPIBalanceRendersThroughH200ButtonPackageOutput() throws {
        var state = DeckGridInteractionState(layout: .h200Prototype)
        state.assign(.newAPIBalance, to: 3)
        state.setNewAPIBalanceServiceName("主站", for: 3)
        state.setNewAPIBalanceUnit("$", for: 3)
        state.setNewAPIBalanceLastResult(.success(remaining: 8.75), for: 3)
        let key = try #require(DeckGridLayout.h200Prototype.keys.first(where: { $0.id == 3 }))
        let successDisplay = state.display(for: key)
        #expect(successDisplay.sub2APIButtonContent?.availableConcurrencyText == "$8.75")

        let successPNG = try H200ButtonIconRenderer().pngData(for: successDisplay)
        #expect(Array(successPNG.prefix(4)) == [0x89, 0x50, 0x4e, 0x47])
        let successImage = try #require(NSBitmapImageRep(data: successPNG))
        #expect(Self.brightPixelBounds(in: successImage) != nil)

        state.setNewAPIBalanceLastResult(.networkError("离线"), for: 3)
        let failedDisplay = state.display(for: key)
        #expect(failedDisplay.sub2APIButtonContent?.availableConcurrencyText == "失败")
        let failedPNG = try H200ButtonIconRenderer().pngData(for: failedDisplay)
        let failedImage = try #require(NSBitmapImageRep(data: failedPNG))
        #expect(Self.brightPixelBounds(in: failedImage) != nil)
    }

    @MainActor
    @Test func sharedSub2APIDataSourceUsesOneRequestForMultipleTargetGroups() async throws {
        let firstItem = Self.sub2APICapacityItem(groupID: 101, groupName: "一号池", availableConcurrency: 11)
        let secondItem = Self.sub2APICapacityItem(groupID: 102, groupName: "二号池", availableConcurrency: 22)
        let thirdItem = Self.sub2APICapacityItem(groupID: 103, groupName: "三号池", availableConcurrency: 33)
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [.success(items: [firstItem, secondItem, thirdItem])]
        )
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        for keyID in [3, 4, 5] {
            _ = loadedState.assign(.sub2API, to: keyID)
        }
        _ = loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        _ = loadedState.setSub2APIBearerKey(
            Self.sub2APIAuthJSON(accessToken: "shared-token"),
            for: 3
        )
        _ = loadedState.setSub2APITargetGroupID(101, for: 3)
        let sourceInstanceID = loadedState.sub2APIConfiguration(for: 3).instanceID
        _ = loadedState.setSub2APIDataSourceInstanceID(sourceInstanceID, for: 4)
        _ = loadedState.setSub2APITargetGroupID(102, for: 4)
        _ = loadedState.setSub2APIDataSourceInstanceID(sourceInstanceID, for: 5)
        _ = loadedState.setSub2APITargetGroupID(103, for: 5)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).lastResult == .success(item: firstItem)
                && model.interactionState.sub2APIConfiguration(for: 4).lastResult == .success(item: secondItem)
                && model.interactionState.sub2APIConfiguration(for: 5).lastResult == .success(item: thirdItem)
        }

        #expect(fetcher.requests.isEmpty)
        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "shared-token"),
        ])
    }

    @MainActor
    @Test func sub2APIRequestsUseReferencedDataSourceAndFollowBearerUpdates() async throws {
        let item = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLUS共享号池", availableConcurrency: 3078)
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [.success(items: [item]), .success(items: [item])]
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher,
            sub2APIGroupListMinimumIntervalNanoseconds: 1_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "source-token"))
        let sourceInstanceID = model.interactionState.sub2APIConfiguration(for: 3).instanceID

        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIDataSourceInstanceID(sourceInstanceID)
        model.setSelectedSub2APITargetGroupID(1215)

        try await Self.waitUntil {
            fetcher.groupListRequests.contains(
                FakeSub2APIFetcher.GroupListRequest(
                    baseURL: "api.example.com",
                    bearerKey: "source-token"
                )
            )
        }

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "updated-token"))

        try await Self.waitUntil {
            fetcher.groupListRequests.contains(
                FakeSub2APIFetcher.GroupListRequest(
                    baseURL: "api.example.com",
                    bearerKey: "updated-token"
                )
            )
        }

        #expect(
            model.interactionState.resolvedSub2APIBearerKey(for: 4)
                == Self.sub2APIAuthJSON(accessToken: "updated-token")
        )
    }

    @MainActor
    @Test func refreshedSub2APICredentialWritesBackToSourceRootAndKeepsSharedResult() async throws {
        let item = Self.sub2APICapacityItem(
            groupID: 1215,
            groupName: "PLUS共享号池",
            availableConcurrency: 3078
        )
        let expiredAuth = Sub2APIAuthInfo(
            accessToken: "expired-access",
            refreshToken: "source-refresh",
            tokenExpiresAt: 0
        )
        let refreshedAuth = Sub2APIAuthInfo(
            accessToken: "refreshed-access",
            refreshToken: "rotated-refresh",
            tokenExpiresAt: 4_102_444_800_000
        )
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [.success(items: [item])],
            refreshResults: [refreshedAuth]
        )
        var loadedState = DeckGridInteractionState(layout: .h200Prototype)
        _ = loadedState.assign(.sub2API, to: 3)
        _ = loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        _ = loadedState.setSub2APIBearerKey(try #require(expiredAuth.jsonString()), for: 3)
        let sourceInstanceID = loadedState.sub2APIConfiguration(for: 3).instanceID
        _ = loadedState.assign(.sub2API, to: 4)
        _ = loadedState.setSub2APIDataSourceInstanceID(sourceInstanceID, for: 4)
        _ = loadedState.setSub2APITargetGroupID(1215, for: 4)
        let store = FakeDeckConfigurationStore(loadedState: loadedState)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 4).lastResult == .success(item: item)
        }

        #expect(fetcher.refreshRequests == [
            FakeSub2APIFetcher.RefreshRequest(
                baseURL: "api.example.com",
                refreshToken: "source-refresh"
            ),
        ])
        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(
                baseURL: "api.example.com",
                bearerKey: "refreshed-access"
            ),
        ])
        #expect(model.interactionState.sub2APIConfiguration(for: 3).authInfo == refreshedAuth)
        #expect(model.interactionState.sub2APIConfiguration(for: 4).bearerKey.isEmpty)
        #expect(
            Sub2APIAuthInfo.parse(
                from: model.interactionState.resolvedSub2APIBearerKey(for: 4)
            ) == refreshedAuth
        )
        #expect(store.savedStates.last?.sub2APIConfiguration(for: 3).authInfo == refreshedAuth)
        #expect(store.savedStates.last?.sub2APIConfiguration(for: 4).bearerKey.isEmpty == true)
    }

    @MainActor
    @Test func fetchingSub2APIGroupListPopulatesOptionsAndPersistsSelectedIDOnly() async throws {
        let plusPool = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLUS共享号池", availableConcurrency: 3078)
        let freePool = Self.sub2APICapacityItem(groupID: 1197, groupName: "FREE共享号池", availableConcurrency: 3)
        let fetcher = FakeSub2APIFetcher(
            results: [.success(item: plusPool)],
            groupListResults: [.success(items: [freePool, plusPool])]
        )
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"))

        try await Self.waitUntil {
            fetcher.groupListRequests.count == 1
                && model.interactionState.sub2APIConfiguration(for: 3).groupListState == .success(items: [freePool, plusPool])
        }

        model.setSelectedSub2APITargetGroupID(1215)

        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.sub2APIConfiguration(for: 3).lastResult == .success(item: plusPool)
        }

        let configuration = try #require(model.interactionState.configuration(for: 3))
        #expect(configuration.sub2API.targetGroupID == 1215)
        #expect(configuration.sub2API.displayName == "PLUS共享号池")
        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "token"),
        ])
        #expect(fetcher.requests == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "token"),
        ])
        #expect(store.savedStates.last?.sub2APIConfiguration(for: 3).targetGroupID == 1215)

        let data = try JSONEncoder().encode(configuration)
        let restored = try JSONDecoder().decode(DeckKeyConfiguration.self, from: data)
        #expect(restored.sub2API.targetGroupID == 1215)
        #expect(restored.sub2API.groupListState == .idle)
        #expect(restored.sub2API.lastResult != nil)
    }

    @MainActor
    @Test func sub2APIRankedQueryUsesCurrentResponseIntersectionAndBlocksOutOfRangeRank() async throws {
        let itemA = Self.sub2APICapacityItem(groupID: 1, groupName: "A", availableConcurrency: 9)
        let itemB = Self.sub2APICapacityItem(groupID: 2, groupName: "B", availableConcurrency: 9)
        let itemC = Self.sub2APICapacityItem(groupID: 3, groupName: "C", availableConcurrency: 3)
        // 队列依次服务：启动排序查询（缓存列表 A/B/C）、rank=2 查询、rank=3 查询。
        // 后两次完整响应只含 A/B，rank 边界必须以本次响应为准，而不是缓存总数。
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [
                .success(items: [itemA, itemB, itemC]),
                .success(items: [itemA, itemB]),
                .success(items: [itemA, itemB]),
            ]
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APIPoolSelectionMode(.availableConcurrency, for: 3)
        loadedState.setSub2APISelectedPoolIDs([1, 2, 3], for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).lastResult == .success(item: itemA)
        }

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIPoolRank(2)
        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).lastResult == .success(item: itemB)
        }

        model.setSelectedSub2APIPoolRank(3)
        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).lastResult
                == .networkError("排名 3 超出已选号池数 2")
        }

        // 排序模式只消耗完整号池响应，排名越界时不发起单池摘要查询
        #expect(fetcher.requests.isEmpty)
        #expect(fetcher.groupListRequests.count == 3)
    }

    @MainActor
    @Test func sub2APIPoolSelectionUnlockRequiresManualFetchSuccess() async throws {
        let itemA = Self.sub2APICapacityItem(groupID: 1, groupName: "A", availableConcurrency: 9)
        let itemB = Self.sub2APICapacityItem(groupID: 2, groupName: "B", availableConcurrency: 9)
        let itemC = Self.sub2APICapacityItem(groupID: 3, groupName: "C", availableConcurrency: 3)
        // 队列依次服务：启动自动排序查询、手动获取成功、手动获取失败。
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [
                .success(items: [itemA, itemB, itemC]),
                .success(items: [itemA, itemB, itemC]),
                .networkError("网络中断"),
            ]
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APIPoolSelectionMode(.availableConcurrency, for: 3)
        loadedState.setSub2APISelectedPoolIDs([1, 2], for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        // 启动/自动刷新成功只更新数据，不解锁号池选择按钮
        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).lastResult == .success(item: itemA)
        }
        #expect(model.interactionState.sub2APIConfiguration(for: 3).isPoolSelectionUnlocked == false)

        model.selectKey(keyID: 3)
        model.refreshSelectedSub2APIGroupList()
        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).isPoolSelectionUnlocked == true
        }

        model.refreshSelectedSub2APIGroupList()
        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).groupListState == .networkError("网络中断")
        }
        // 手动获取失败：重新锁定按钮，但保留上次成功列表、已提交选择与排序结果
        let configuration = model.interactionState.sub2APIConfiguration(for: 3)
        #expect(configuration.isPoolSelectionUnlocked == false)
        #expect(configuration.effectiveGroupListItems == [itemA, itemB, itemC])
        #expect(configuration.selectedPoolIDs == [1, 2])
        #expect(configuration.rankedGroupItem?.groupID == 1)
        #expect(model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: itemA))
        #expect(fetcher.groupListRequests.count == 3)
    }

    @MainActor
    @Test func fetchingSub2APIGroupListDistinguishesInvalidAndExpiredBearerKey() async throws {
        let fetcher = FakeSub2APIFetcher(groupListResults: [.invalidToken, .tokenExpired])
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher,
            sub2APIGroupListMinimumIntervalNanoseconds: 1_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"))

        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).groupListState == .invalidToken
        }

        model.refreshSelectedSub2APIGroupList()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "token"),
        ])

        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "new-token"))

        try await Self.waitUntil {
            model.interactionState.sub2APIConfiguration(for: 3).groupListState == .tokenExpired
        }

        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "token"),
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "new-token"),
        ])
    }

    @MainActor
    @Test func sub2APIBaseURLAndBearerChangesThrottleGroupListFetchWithoutRenderingTokenError() async throws {
        let syncer = FakeH200DeckSyncer()
        let fetcher = FakeSub2APIFetcher(groupListResults: [.invalidToken, .tokenExpired])
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher,
            sub2APIGroupListMinimumIntervalNanoseconds: 200_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"))

        try await Self.waitUntil {
            fetcher.groupListRequests.count == 1
                && model.interactionState.sub2APIConfiguration(for: 3).groupListState == .invalidToken
        }

        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.groupListRequests.count == 1)

        try await Self.waitUntil {
            fetcher.groupListRequests.count == 2
                && model.interactionState.sub2APIConfiguration(for: 3).groupListState == .tokenExpired
        }

        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "old-token"),
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "token"),
        ])
        #expect(!syncer.partialDisplays.flatMap { $0 }.contains { $0.title == "令牌" })
        let latestKeyDisplay = try #require(syncer.partialDisplays.flatMap { $0 }.last { $0.id == 3 })
        #expect(latestKeyDisplay.title == "号池")
        #expect(latestKeyDisplay.subtitle == "未配置")
    }

    @MainActor
    @Test func sub2APIRefreshCountdownStartsAfterDisplayPackageFinishes() async throws {
        let firstItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3078)
        let secondItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3060)
        let syncer = FakeH200DeckSyncer(packageDelayNanoseconds: 200_000_000)
        let fetcher = FakeSub2APIFetcher(
            results: [.success(item: firstItem), .success(item: secondItem)],
            defaultResult: .success(item: secondItem)
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01,
            sub2APIGroupListMinimumIntervalNanoseconds: 1_000_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"))
        model.setSelectedSub2APIRefreshInterval(5)
        try await Self.waitUntil {
            syncer.partialDisplays.count >= 3
        }

        model.setSelectedSub2APITargetGroupID(1215)

        try await Self.waitUntil {
            fetcher.requests.count == 1
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(fetcher.requests.count == 1)

        try await Self.waitUntil {
            fetcher.requests.count >= 2
                && model.interactionState.sub2APIConfiguration(for: 3).lastResult == .success(item: secondItem)
        }

        #expect(Array(fetcher.requests.prefix(2)) == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "token"),
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "token"),
        ])
    }

    @MainActor
    @Test func sub2APITokenFailurePausesRequestsUntilBearerKeyChanges() async throws {
        let restoredItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3050)
        let fetcher = FakeSub2APIFetcher(
            results: [.invalidToken, .success(item: restoredItem)],
            defaultResult: .success(item: restoredItem)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .invalidToken
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(fetcher.requests.count == 1)

        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.requests.count == 1)

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.requests.count == 1)

        model.setSelectedSub2APIBaseURL("api2.example.com")
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.requests.count == 1)

        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "new-token"))

        try await Self.waitUntil {
            fetcher.requests.count >= 2
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: restoredItem)
        }

        #expect(Array(fetcher.requests.prefix(2)) == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "old-token"),
            FakeSub2APIFetcher.Request(baseURL: "api2.example.com", targetGroupID: 1215, bearerKey: "new-token"),
        ])
    }

    @MainActor
    @Test func sub2APITokenPauseMovesWithSwappedConfiguration() async throws {
        let restoredItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3050)
        let fetcher = FakeSub2APIFetcher(
            results: [.invalidToken, .success(item: restoredItem)],
            defaultResult: .success(item: restoredItem)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .invalidToken
        }

        model.swapSquareKeyConfigurations(sourceKeyID: 3, targetKeyID: 4)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(fetcher.requests.count == 1)
        #expect(model.interactionState.configuration(for: 3)?.function != .sub2API)
        #expect(model.interactionState.configuration(for: 4)?.function == .sub2API)

        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.requests.count == 1)

        model.selectKey(keyID: 4)
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "new-token"))

        try await Self.waitUntil {
            fetcher.requests.count >= 2
                && model.interactionState.configuration(for: 4)?.sub2API.lastResult == .success(item: restoredItem)
        }

        #expect(Array(fetcher.requests.prefix(2)) == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "old-token"),
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "new-token"),
        ])
    }

    @MainActor
    @Test func sub2APITokenPauseIsClearedWhenInstanceIsDestroyed() async throws {
        let fetcher = FakeSub2APIFetcher(
            results: [.invalidToken, .invalidToken],
            defaultResult: .invalidToken
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "stale-token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .invalidToken
        }

        model.clearKeyFunction(keyID: 3)
        #expect(model.interactionState.configuration(for: 3)?.sub2API.lastResult == nil)
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "stale-token"))
        model.setSelectedSub2APITargetGroupID(1215)

        try await Self.waitUntil {
            fetcher.requests.count == 2
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .invalidToken
        }

        #expect(fetcher.requests == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "stale-token"),
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "stale-token"),
        ])
    }

    @MainActor
    @Test func sub2APITimerKeepsRemainingDelayAfterSwap() async throws {
        let firstItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3050)
        let secondItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3040)
        let fetcher = FakeSub2APIFetcher(
            results: [.success(item: firstItem), .success(item: secondItem)],
            defaultResult: .success(item: secondItem)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.02
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: firstItem)
        }
        try await Task.sleep(nanoseconds: 40_000_000)

        model.swapSquareKeyConfigurations(sourceKeyID: 3, targetKeyID: 4)
        try await Task.sleep(nanoseconds: 80_000_000)

        #expect(fetcher.requests.count >= 2)
        #expect(model.interactionState.configuration(for: 3)?.function != .sub2API)
        #expect(model.interactionState.configuration(for: 4)?.sub2API.lastResult == .success(item: secondItem))
    }

    @MainActor
    @Test func sub2APIDisplaySyncCompletionDoesNotScheduleAfterInstanceIsDestroyed() async throws {
        let item = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3050)
        let fetcher = FakeSub2APIFetcher(
            results: [.success(item: item)],
            defaultResult: .success(item: item)
        )
        let syncer = FakeH200DeckSyncer(packageDelayNanoseconds: 160_000_000)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"))
        model.setSelectedSub2APITargetGroupID(1215)
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: item)
        }

        model.assignSelectedFunction(.tally)
        try await Task.sleep(nanoseconds: 260_000_000)

        #expect(fetcher.requests.count == 1)
        #expect(model.interactionState.configuration(for: 3)?.function == .tally)
    }

    @MainActor
    @Test func sub2APIGroupListDelayedRefreshFollowsInstanceAfterSwap() async throws {
        let oldPool = Self.sub2APICapacityItem(groupID: 1197, groupName: "FREE", availableConcurrency: 10)
        let newPool = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLUS", availableConcurrency: 3050)
        let fetcher = FakeSub2APIFetcher(
            groupListResults: [.success(items: [oldPool]), .success(items: [newPool])],
            defaultGroupListResult: .success(items: [newPool])
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher,
            sub2APIGroupListMinimumIntervalNanoseconds: 120_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"))
        try await Self.waitUntil {
            fetcher.groupListRequests.count == 1
                && model.interactionState.sub2APIConfiguration(for: 3).groupListState == .success(items: [oldPool])
        }

        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "new-token"))
        model.swapSquareKeyConfigurations(sourceKeyID: 3, targetKeyID: 4)

        try await Self.waitUntil {
            fetcher.groupListRequests.count == 2
                && model.interactionState.sub2APIConfiguration(for: 4).groupListState == .success(items: [newPool])
        }

        #expect(fetcher.groupListRequests == [
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "old-token"),
            FakeSub2APIFetcher.GroupListRequest(baseURL: "api.example.com", bearerKey: "new-token"),
        ])
    }

    @MainActor
    @Test func sub2APIPageNavigationPausesTimerAndRefreshesWhenReturningAfterDueTime() async throws {
        let firstItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3050)
        let secondItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3040)
        let fetcher = FakeSub2APIFetcher(
            results: [.success(item: firstItem), .success(item: secondItem)],
            defaultResult: .success(item: secondItem)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        loadedState.assign(.pageFolder, to: 4)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.02
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: firstItem)
        }
        try await Task.sleep(nanoseconds: 40_000_000)

        model.navigateKey(keyID: 4)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(fetcher.requests.count == 1)

        model.navigateKey(keyID: 13)
        try await Self.waitUntil {
            fetcher.requests.count >= 2
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: secondItem)
        }
    }

    @MainActor
    @Test func staleSub2APITokenFailureIsIgnoredAfterSwitchingFunction() async throws {
        let restoredItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3050)
        let fetcher = FakeSub2APIFetcher(
            results: [.invalidToken, .success(item: restoredItem)],
            defaultResult: .success(item: restoredItem),
            fetchDelayNanoseconds: 80_000_000
        )
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.sub2API)
        model.setSelectedSub2APIBaseURL("api.example.com")
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"))
        model.setSelectedSub2APITargetGroupID(1215)
        try await Self.waitUntil {
            fetcher.requests.count == 1
        }

        model.assignSelectedFunction(.tally)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(model.interactionState.configuration(for: 3)?.function == .tally)
        #expect(model.interactionState.configuration(for: 3)?.sub2API.lastResult == nil)

        model.assignSelectedFunction(.sub2API)

        try await Self.waitUntil {
            fetcher.requests.count >= 2
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: restoredItem)
        }

        #expect(Array(fetcher.requests.prefix(2)) == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "old-token"),
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "old-token"),
        ])
    }

    @MainActor
    @Test func sub2APIHighImpactSameValueWritesDoNotPersistOrRequest() {
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        let fetcher = FakeSub2APIFetcher()
        let store = FakeDeckConfigurationStore(loadedState: loadedState)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            sub2APIFetcher: fetcher
        )

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIBaseURL("  api.example.com  ")
        model.setSelectedSub2APITargetGroupID(1215)
        model.setSelectedSub2APIRefreshInterval(1)
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"))

        #expect(store.savedStates.isEmpty)
        #expect(fetcher.requests.isEmpty)
        #expect(fetcher.groupListRequests.isEmpty)
    }

    @MainActor
    @Test func sub2APIBearerKeySaveFailureClearsInMemorySecretAndShowsErrorState() {
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        let store = FakeDeckConfigurationStore(
            loadedState: loadedState,
            saveResult: .credentialFailure("Keychain 不可用")
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store
        )

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIBearerKey("must-not-remain-in-memory")

        let configuration = model.interactionState.sub2APIConfiguration(for: 3)
        #expect(configuration.bearerKey.isEmpty)
        #expect(configuration.groupListState == .networkError("Keychain 不可用"))
        #expect(store.savedStates.count == 2)
        #expect(store.savedStates.last?.sub2APIConfiguration(for: 3).bearerKey.isEmpty == true)
    }

    @MainActor
    @Test func sub2APIBearerKeyUpdateFailureRestoresPreviousCredential() throws {
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBearerKey("old-secret", for: 3)
        let previousCredentialID = try #require(loadedState.sub2APIConfiguration(for: 3).credentialID)
        let store = FakeDeckConfigurationStore(
            loadedState: loadedState,
            saveResult: .credentialFailure("Keychain 不可用")
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store
        )

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIBearerKey("new-secret")

        let configuration = model.interactionState.sub2APIConfiguration(for: 3)
        #expect(configuration.bearerKey == "old-secret")
        #expect(configuration.credentialID == previousCredentialID)
        #expect(configuration.groupListState == .networkError("Keychain 不可用"))
        #expect(store.savedStates.count == 2)
        #expect(store.savedStates.last?.sub2APIConfiguration(for: 3).bearerKey == "old-secret")
    }

    @MainActor
    @Test func sub2APIBearerKeyUpdateFailureKeepsInvalidTokenPaused() async throws {
        let restoredItem = Self.sub2APICapacityItem(
            groupID: 1215,
            groupName: "PLU",
            availableConcurrency: 3050
        )
        let fetcher = FakeSub2APIFetcher(
            results: [.invalidToken, .success(item: restoredItem)],
            defaultResult: .success(item: restoredItem)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "old-token"), for: 3)
        let store = FakeDeckConfigurationStore(
            loadedState: loadedState,
            saveResult: .credentialFailure("Keychain 不可用")
        )
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.sub2APIConfiguration(for: 3).lastResult == .invalidToken
        }

        model.selectKey(keyID: 3)
        model.setSelectedSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "new-token"))

        let configuration = model.interactionState.sub2APIConfiguration(for: 3)
        #expect(configuration.bearerKey == Self.sub2APIAuthJSON(accessToken: "old-token"))
        #expect(configuration.groupListState == .networkError("Keychain 不可用"))

        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        model.refreshSelectedSub2APIGroupList()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(fetcher.requests == [
            FakeSub2APIFetcher.Request(
                baseURL: "api.example.com",
                targetGroupID: 1215,
                bearerKey: "old-token"
            ),
        ])
        #expect(fetcher.groupListRequests.isEmpty)
    }

    @MainActor
    @Test func sub2APINetworkErrorKeepsAutomaticRefreshRunning() async throws {
        let item = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3040)
        let fetcher = FakeSub2APIFetcher(
            results: [.networkError("网络未连接"), .success(item: item)],
            defaultResult: .success(item: item)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            sub2APIRefreshSecondDuration: 0.01
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            fetcher.requests.count >= 2
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: item)
        }

        #expect(Array(fetcher.requests.prefix(2)) == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "token"),
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "token"),
        ])
    }

    @Test func h200ProtocolInterfaceMatchesObservedReportShape() {
        let identity = Self.protocolInterfaceIdentity()

        #expect(identity.isProtocolInterface)
    }

    @Test func h200KeyboardInterfaceIsNotProtocolInterface() {
        let identity = H200DeviceIdentity(
            vendorID: H200DeviceTarget.vendorID,
            productID: H200DeviceTarget.productID,
            locationID: 0x01124300,
            primaryUsagePage: 1,
            primaryUsage: 6,
            maxInputReportSize: 8,
            maxOutputReportSize: 1,
            serialNumber: "70973ca7355917c7",
            manufacturer: "rockchip",
            product: ""
        )

        #expect(!identity.isProtocolInterface)
    }

    @MainActor
    @Test func launchCheckShowsRetryAlertWhenH200IsMissing() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.status == .notConnected
        }

        #expect(model.status == .notConnected)
        #expect(model.alert?.title == "未检测到 H200")
        #expect(syncer.sentDisplays.isEmpty)
    }

    @MainActor
    @Test func managerExclusiveAccessShowsOccupiedPortAlert() async throws {
        let code = Self.exclusiveAccessReturnCode()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.communicationPortOccupied(code)]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.status == .communicationPortOccupied(code)
        }

        #expect(model.status == .communicationPortOccupied(code))
        #expect(model.alert?.title == "H200 通信端口被占用")
        #expect(model.alert?.message.contains("有其他应用正在占用 H200 通信端口") == true)
        #expect(model.alert?.message.contains("kIOReturnExclusiveAccess") == true)
    }

    @Test func exclusiveAccessReturnCodeMeansOccupiedPort() {
        let code = Self.exclusiveAccessReturnCode()

        #expect(code.name == "kIOReturnExclusiveAccess")
        #expect(code.indicatesOccupiedPort)
    }

    @MainActor
    @Test func retryUpdatesStateWhenH200Appears() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer(results: [
            .success(H200DeckSyncSummary(payloadByteCount: 2048, packetCount: 2, displayCount: 14)),
        ])
        let model = H200ConnectionModel(discovery: FakeH200Discovery(results: [
            .notConnected,
            .connected(connectedIdentity),
        ]), syncer: syncer, configurationStore: FakeDeckConfigurationStore())

        model.checkOnLaunch()
        model.retry()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(model.status == .connected(connectedIdentity))
        #expect(model.connectedDevice == connectedIdentity)
        #expect(model.syncSummary?.displayCount == 14)
        #expect(model.alert == nil)
        #expect(syncer.sentDisplays.count == 1)
    }

    @MainActor
    @Test func successfulLaunchSendsDisplaysMatchingTheVisibleGrid() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer(results: [
            .success(H200DeckSyncSummary(payloadByteCount: 4096, packetCount: 4, displayCount: 14)),
        ])
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary?.packetCount == 4
        }
        #expect(syncer.sentDisplays.first?.map(\.title) == Array(repeating: "0", count: 14))
        #expect(syncer.sentDisplays.first?.allSatisfy { $0.subtitle == "默认 0" } == true)
        #expect(syncer.sentDisplays.first?.last?.isWide == true)
        #expect(model.syncSummary?.packetCount == 4)
    }

    @MainActor
    @Test func launchUsesPersistedConfigurationWhenSyncingDevice() async throws {
        let layout = DeckGridLayout.h200Prototype
        var persistedState = DeckGridInteractionState(layout: layout)
        persistedState.setTallyDefaultValue(4, for: 3)
        persistedState.triggerShortPress(keyID: 3)
        persistedState.clearFunction(keyID: 7)
        let store = FakeDeckConfigurationStore(loadedState: persistedState)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        #expect(model.interactionState.tallyDefaultValue(for: 3) == 4)
        #expect(model.interactionState.tallyValue(for: 3) == 5)
        #expect(model.interactionState.configuration(for: 7)?.function == DeckKeyFunction.none)
        #expect(syncer.sentDisplays.first?[2].title == "5")
        #expect(syncer.sentDisplays.first?[2].subtitle == "默认 4")
        #expect(syncer.sentDisplays.first?[6].title == "")
        #expect(syncer.sentDisplays.first?[6].subtitle == "")
    }

    @MainActor
    @Test func launchSyncDoesNotBlockUIAndFinishesLater() async throws {
        let syncer = FakeH200DeckSyncer(packageDelayNanoseconds: 120_000_000)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        let startedAt = DispatchTime.now().uptimeNanoseconds
        model.checkOnLaunch()
        model.selectKey(keyID: 8)
        let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - startedAt

        #expect(elapsedNanoseconds < 60_000_000)
        #expect(model.interactionState.selectedKeyID == 8)
        #expect(syncer.sentDisplays.isEmpty)

        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        #expect(model.syncSummary?.elapsedNanoseconds ?? 0 >= 120_000_000)
    }

    @MainActor
    @Test func displayChangesDuringStartupSyncTriggerFullResyncAfterStartup() async throws {
        let syncer = FakeH200DeckSyncer(packageDelayNanoseconds: 80_000_000)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        model.selectKey(keyID: 7)
        model.setSelectedTallyDefaultValue(9)

        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }
        #expect(syncer.sentDisplays[0][6].title == "0")
        #expect(syncer.sentDisplays[1][6].title == "9")
        #expect(syncer.partialDisplays.isEmpty)
    }

    @MainActor
    @Test func configurationChangesArePersisted() async throws {
        let store = FakeDeckConfigurationStore()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.setSelectedTallyDefaultValue(3)
        syncer.emitInput(H200InputEvent(state: 1, index: 1, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 1, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)
        model.clearKeyFunction(keyID: 2)

        #expect(store.savedStates.count == 3)
        #expect(store.savedStates[0].tallyDefaultValue(for: 2) == 3)
        #expect(store.savedStates[1].tallyValue(for: 2) == 4)
        #expect(store.savedStates[2].configuration(for: 2)?.function == DeckKeyFunction.none)
    }

    @MainActor
    @Test func swappingSquareKeysPersistsAndSendsOnlyChangedDisplays() async throws {
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.openFolder, to: 1)
        loadedState.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 1)
        loadedState.assign(.connectSMBServer, to: 2)
        loadedState.setSMBServerAddress("nas.local/media", for: 2)
        loadedState.setSMBServerName("NAS", for: 2)
        loadedState.select(keyID: 1)
        let store = FakeDeckConfigurationStore(loadedState: loadedState)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }

        model.swapSquareKeyConfigurations(sourceKeyID: 1, targetKeyID: 2)

        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }
        let displays = try #require(syncer.partialDisplays.last)
        #expect(displays.map(\.id) == [1, 2])
        #expect(displays[0].title == "NAS")
        #expect(displays[0].subtitle == "nas.local/media")
        #expect(displays[0].smbServerButtonContent?.displayName == "NAS")
        #expect(displays[1].title == "Documents")
        #expect(displays[1].subtitle == "/Users/ibobby/Documents")
        #expect(displays[1].folderButtonContent?.displayName == "Documents")
        #expect(model.interactionState.selectedKeyID == 2)
        #expect(store.savedStates.count == 1)
        #expect(store.savedStates.last?.configuration(for: 1)?.function == .connectSMBServer)
        #expect(store.savedStates.last?.configuration(for: 2)?.function == .openFolder)
    }

    @MainActor
    @Test func wideKeyBuiltInDisplayModesPreserveFunction() {
        let store = FakeDeckConfigurationStore()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store
        )

        model.selectKey(keyID: 14)
        model.assignSelectedFunction(.openFile)
        model.setKeyDisplayMode(.systemStatus, for: 14)
        model.setKeyDisplayMode(.clock, for: 14)

        #expect(model.interactionState.configuration(for: 14)?.function == .openFile)
        #expect(model.interactionState.configuration(for: 14)?.displayMode == .clock)
        #expect(store.savedStates.contains { $0.configuration(for: 14)?.function == .openFile })
        #expect(store.savedStates.last?.configuration(for: 14)?.displayMode == .clock)
    }

    @MainActor
    @Test func returningWideKeyToFunctionModeSendsPartialPackage() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.setKeyDisplayMode(.systemStatus, for: 14)
        try await Self.waitUntil {
            syncer.smallWindowModes == [.stats]
        }
        model.setKeyDisplayMode(.function, for: 14)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 2
        }

        #expect(model.interactionState.configuration(for: 14)?.function == .tally)
        #expect(syncer.partialDisplays.last?.map(\.id) == [14])
        #expect(syncer.partialDisplays.last?.first?.displayMode == .function)
    }

    @MainActor
    @Test func uiSelectionChangesParameterTargetWithoutSyncingDisplays() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 8)

        #expect(model.interactionState.selectedKeyID == 8)
        #expect(syncer.sentDisplays.count == 1)
    }

    @MainActor
    @Test func clearingFunctionSyncsEmptyDisplayAndIgnoresPhysicalInput() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.clearKeyFunction(keyID: 7)
        syncer.emitInput(H200InputEvent(state: 1, index: 6, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 6, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }

        #expect(model.interactionState.selectedKeyID == 7)
        #expect(model.interactionState.configuration(for: 7)?.function == DeckKeyFunction.none)
        #expect(model.interactionState.tallyValue(for: 7) == 0)
        #expect(model.interactionState.pressedKeyIDs.isEmpty)
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.count == 1)
        #expect(syncer.partialDisplays.last?.map(\.id) == [7])
        #expect(syncer.partialDisplays.last?.first?.title == "")
        #expect(syncer.partialDisplays.last?.first?.subtitle == "")
    }

    @MainActor
    @Test func selectingTheSameSidebarFunctionAgainClearsIt() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 7)
        model.assignSelectedFunction(.tally)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }

        #expect(model.interactionState.configuration(for: 7)?.function == DeckKeyFunction.none)
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.count == 1)
        #expect(syncer.partialDisplays.last?.map(\.id) == [7])
        #expect(syncer.partialDisplays.last?.first?.title == "")
        #expect(syncer.partialDisplays.last?.first?.subtitle == "")
    }

    @MainActor
    @Test func sidebarFunctionCanRestoreClearedKey() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.clearKeyFunction(keyID: 7)
        model.assignSelectedFunction(.tally)

        try await Self.waitUntil {
            syncer.partialDisplays.count == 2
        }
        #expect(model.interactionState.selectedKeyID == 7)
        #expect(model.interactionState.configuration(for: 7)?.function == .tally)
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.count == 2)
        #expect(syncer.partialDisplays.last?.map(\.id) == [7])
        #expect(syncer.partialDisplays.last?.first?.title == "0")
        #expect(syncer.partialDisplays.last?.first?.subtitle == "默认 0")
    }

    @MainActor
    @Test func selectingOpenFolderFunctionSyncsAndPersistsFolderPath() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let backgroundPNGData = Self.solidColorIconPNGData(color: .systemGreen)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        model.setSelectedFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"))
        model.setSelectedFolderName("下载")
        model.setFolderBackgroundPNGData(backgroundPNGData, for: 4)

        try await Self.waitUntil {
            syncer.partialDisplays.count == 4
        }
        #expect(model.interactionState.configuration(for: 4)?.function == DeckKeyFunction.openFolder)
        #expect(model.interactionState.folderPath(for: 4) == "/Users/ibobby/Documents")
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.count == 4)
        #expect(syncer.partialDisplays.last?.map(\.id) == [4])
        #expect(syncer.partialDisplays.last?.first?.title == "下载")
        #expect(syncer.partialDisplays.last?.first?.subtitle == "/Users/ibobby/Documents")
        #expect(syncer.partialDisplays.last?.first?.folderButtonContent?.displayName == "下载")
        #expect(syncer.partialDisplays.last?.first?.folderButtonContent?.backgroundPNGData == backgroundPNGData)
        #expect(store.savedStates.last?.folderPath(for: 4) == "/Users/ibobby/Documents")
        #expect(store.savedStates.last?.configuration(for: 4)?.buttonVisualConfiguration?.name == "下载")
        #expect(store.savedStates.last?.configuration(for: 4)?.buttonVisualConfiguration?.backgroundPNGData == backgroundPNGData)
    }

    @MainActor
    @Test func selectingOpenFileFunctionSyncsAndPersistsFilePath() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let iconPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let blurredIconPNGData = Self.solidColorIconPNGData(color: .systemBlue)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            fileOpener: FakeFinderFileOpener()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFile)
        model.setSelectedFileConfiguration(Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData
        ))
        model.setSelectedFileName("报告")

        try await Self.waitUntil {
            syncer.partialDisplays.count == 3
        }
        #expect(model.interactionState.configuration(for: 4)?.function == DeckKeyFunction.openFile)
        #expect(model.interactionState.filePath(for: 4) == "/Users/ibobby/Documents/report.pdf")
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.count == 3)
        #expect(syncer.partialDisplays.last?.map(\.id) == [4])
        #expect(syncer.partialDisplays.last?.first?.title == "报告")
        #expect(syncer.partialDisplays.last?.first?.subtitle == "/Users/ibobby/Documents/report.pdf")
        #expect(syncer.partialDisplays.last?.first?.fileButtonContent?.displayName == "报告")
        #expect(syncer.partialDisplays.last?.first?.fileButtonContent?.backgroundPNGData == iconPNGData)
        #expect(store.savedStates.last?.filePath(for: 4) == "/Users/ibobby/Documents/report.pdf")
        #expect(store.savedStates.last?.configuration(for: 4)?.buttonVisualConfiguration?.name == "报告")
        #expect(store.savedStates.last?.openFileConfiguration(for: 4).iconPNGData == iconPNGData)
        #expect(store.savedStates.last?.openFileConfiguration(for: 4).blurredIconPNGData == blurredIconPNGData)

        model.setFileIconBlurEnabled(true, for: 4)

        try await Self.waitUntil {
            syncer.partialDisplays.count == 4
        }
        #expect(syncer.partialDisplays.last?.first?.fileButtonContent?.backgroundPNGData == blurredIconPNGData)
        #expect(store.savedStates.last?.configuration(for: 4)?.buttonVisualConfiguration?.usesBlurredBackground == true)
    }

    @MainActor
    @Test func selectingOpenWebPageSavesURLAndFetchesMetadataOnlyAfterSubmit() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let iconSnapshot = FileIconSnapshotData(
            iconPNGData: Self.solidColorIconPNGData(color: .systemRed),
            blurredIconPNGData: Self.solidColorIconPNGData(color: .systemBlue)
        )
        let fetcher = FakeWebPageMetadataFetcher(results: [
            WebPageMetadata(title: "Example Site", iconSnapshot: iconSnapshot),
        ])
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            webPageMetadataFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        model.setSelectedWebPageURLString(" example.com ")

        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(fetcher.requests.isEmpty)
        #expect(model.interactionState.webPageURLString(for: 4) == "example.com")
        #expect(model.interactionState.openWebPageConfiguration(for: 4).title.isEmpty)
        #expect(syncer.partialDisplays.last?.first?.subtitle == "example.com")

        model.submitSelectedWebPageURLString()

        try await Self.waitUntil {
            model.interactionState.openWebPageConfiguration(for: 4).title == "Example Site"
                && syncer.partialDisplays.last?.first?.title == "Example Site"
        }
        #expect(fetcher.requests == ["example.com"])
        #expect(model.interactionState.configuration(for: 4)?.function == DeckKeyFunction.openWebPage)
        #expect(model.interactionState.webPageURLString(for: 4) == "example.com")
        #expect(model.interactionState.configuration(for: 4)?.buttonVisualConfiguration?.name == "")
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.last?.map(\.id) == [4])
        #expect(syncer.partialDisplays.last?.first?.subtitle == "example.com")
        #expect(syncer.partialDisplays.last?.first?.webPageButtonContent?.backgroundPNGData == iconSnapshot.iconPNGData)
        #expect(store.savedStates.last?.openWebPageConfiguration(for: 4).title == "Example Site")
        #expect(store.savedStates.last?.openWebPageConfiguration(for: 4).iconPNGData == iconSnapshot.iconPNGData)
        #expect(store.savedStates.last?.configuration(for: 4)?.buttonVisualConfiguration?.name == "")

        let savedStateCount = store.savedStates.count
        let partialDisplayCount = syncer.partialDisplays.count
        model.setSelectedWebPageURLString("example.com")
        model.submitSelectedWebPageURLString()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(fetcher.requests == ["example.com"])
        #expect(store.savedStates.count == savedStateCount)
        #expect(syncer.partialDisplays.count == partialDisplayCount)
    }

    @MainActor
    @Test func staleWebPageMetadataDoesNotOverrideChangedURL() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let oldIconSnapshot = FileIconSnapshotData(
            iconPNGData: Self.solidColorIconPNGData(color: .systemRed),
            blurredIconPNGData: Self.solidColorIconPNGData(color: .systemBlue)
        )
        let newIconSnapshot = FileIconSnapshotData(
            iconPNGData: Self.solidColorIconPNGData(color: .systemGreen),
            blurredIconPNGData: Self.solidColorIconPNGData(color: .systemOrange)
        )
        let fetcher = FakeWebPageMetadataFetcher(
            results: [
                WebPageMetadata(title: "Old Site", iconSnapshot: oldIconSnapshot),
                WebPageMetadata(title: "New Site", iconSnapshot: newIconSnapshot),
            ],
            fetchDelayNanoseconds: 150_000_000
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            webPageMetadataFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        model.setSelectedWebPageURLString("old.example.com")
        model.submitSelectedWebPageURLString()
        try await Self.waitUntil {
            fetcher.requests == ["old.example.com"]
        }
        model.setSelectedWebPageURLString("new.example.com")
        model.submitSelectedWebPageURLString()

        try await Self.waitUntil {
            model.interactionState.openWebPageConfiguration(for: 4).title == "New Site"
        }
        #expect(fetcher.requests == ["old.example.com", "new.example.com"])
        #expect(model.interactionState.webPageURLString(for: 4) == "new.example.com")
        #expect(model.interactionState.openWebPageConfiguration(for: 4).iconPNGData == newIconSnapshot.iconPNGData)
        #expect(store.savedStates.last?.openWebPageConfiguration(for: 4).title == "New Site")
    }

    @MainActor
    @Test func navigatingPageCancelsPendingWebPageMetadataFetch() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let fetcher = FakeWebPageMetadataFetcher(
            results: [
                WebPageMetadata(title: "Child Site", iconSnapshot: nil),
                WebPageMetadata(title: "Root Site", iconSnapshot: nil),
            ],
            fetchDelaySequenceNanoseconds: [nil, 150_000_000]
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            webPageMetadataFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.pageFolder)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }

        model.navigateKey(keyID: 2)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        model.setSelectedWebPageURLString("example.com")
        model.submitSelectedWebPageURLString()
        try await Self.waitUntil {
            model.interactionState.openWebPageConfiguration(for: 4).title == "Child Site"
        }

        model.navigateKey(keyID: 13)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 3
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        model.setSelectedWebPageURLString("example.com")
        model.submitSelectedWebPageURLString()
        try await Self.waitUntil {
            fetcher.requests == ["example.com", "example.com"]
        }

        model.navigateKey(keyID: 2)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 4
        }
        try await Task.sleep(nanoseconds: 250_000_000)

        #expect(model.interactionState.currentPageDepth == 1)
        #expect(model.interactionState.openWebPageConfiguration(for: 4).title == "Child Site")
    }

    @MainActor
    @Test func selectingConnectSMBServerFunctionSyncsAndPersistsNameAndAddress() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            smbServerConnector: FakeSMBServerConnector()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.connectSMBServer)
        model.setSelectedSMBServerAddress("smb://nas.local/media")
        model.setSelectedSMBServerName("NAS")

        try await Self.waitUntil {
            syncer.partialDisplays.count == 3
        }
        #expect(model.interactionState.configuration(for: 4)?.function == DeckKeyFunction.connectSMBServer)
        #expect(model.interactionState.smbServerAddress(for: 4) == "nas.local/media")
        #expect(model.interactionState.configuration(for: 4)?.buttonVisualConfiguration?.name == "NAS")
        #expect(syncer.sentDisplays.count == 1)
        #expect(syncer.partialDisplays.count == 3)
        #expect(syncer.partialDisplays.last?.map(\.id) == [4])
        #expect(syncer.partialDisplays.last?.first?.title == "NAS")
        #expect(syncer.partialDisplays.last?.first?.subtitle == "nas.local/media")
        #expect(syncer.partialDisplays.last?.first?.smbServerButtonContent?.displayName == "NAS")
        #expect(store.savedStates.last?.smbServerAddress(for: 4) == "nas.local/media")
        #expect(store.savedStates.last?.configuration(for: 4)?.buttonVisualConfiguration?.name == "NAS")
    }

    @MainActor
    @Test func previewingDisplayNamesSyncsTrimmedDisplayWithoutPersisting() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener(),
            fileOpener: FakeFinderFileOpener(),
            smbServerConnector: FakeSMBServerConnector()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        model.setSelectedFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"))
        try await Self.waitUntil {
            syncer.partialDisplays.count == 2
        }

        let folderSavedStateCount = store.savedStates.count
        let folderPartialDisplayCount = syncer.partialDisplays.count
        model.previewFolderName(" 资料 ", for: 4)

        try await Self.waitUntil {
            syncer.partialDisplays.count == folderPartialDisplayCount + 1
        }
        #expect(store.savedStates.count == folderSavedStateCount)
        #expect(model.interactionState.configuration(for: 4)?.buttonVisualConfiguration?.name == "资料")
        #expect(syncer.partialDisplays.last?.first?.title == "资料")

        model.selectKey(keyID: 6)
        model.assignSelectedFunction(.openFile)
        model.setSelectedFileConfiguration(Self.fileConfiguration(path: "/Users/ibobby/Documents/report.pdf"))
        try await Self.waitUntil {
            syncer.partialDisplays.count == folderPartialDisplayCount + 3
        }

        let fileSavedStateCount = store.savedStates.count
        let filePartialDisplayCount = syncer.partialDisplays.count
        model.previewFileName(" 报告 ", for: 6)

        try await Self.waitUntil {
            syncer.partialDisplays.count == filePartialDisplayCount + 1
        }
        #expect(store.savedStates.count == fileSavedStateCount)
        #expect(model.interactionState.configuration(for: 6)?.buttonVisualConfiguration?.name == "报告")
        #expect(syncer.partialDisplays.last?.first?.title == "报告")

        model.selectKey(keyID: 5)
        model.assignSelectedFunction(.connectSMBServer)
        model.setSelectedSMBServerAddress("nas.local/media")
        try await Self.waitUntil {
            syncer.partialDisplays.count == filePartialDisplayCount + 3
        }

        let smbSavedStateCount = store.savedStates.count
        let smbPartialDisplayCount = syncer.partialDisplays.count
        model.previewSMBServerName(" NAS ", for: 5)

        try await Self.waitUntil {
            syncer.partialDisplays.count == smbPartialDisplayCount + 1
        }
        #expect(store.savedStates.count == smbSavedStateCount)
        #expect(model.interactionState.configuration(for: 5)?.buttonVisualConfiguration?.name == "NAS")
        #expect(syncer.partialDisplays.last?.first?.title == "NAS")
    }

    @MainActor
    @Test func launchImmediatelyRefreshesConfiguredSub2APIKey() async throws {
        let item = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3078)
        let fetcher = FakeSub2APIFetcher(results: [.success(item: item)])
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: item)
                && Self.hasSyncedDisplayTitle("3078", for: 3, syncer: syncer)
        }

        #expect(fetcher.requests == [
            FakeSub2APIFetcher.Request(baseURL: "api.example.com", targetGroupID: 1215, bearerKey: "token"),
        ])
    }

    @MainActor
    @Test func sub2APIAutomaticRefreshDoesNotRewriteUnchangedKeychainCredential() async throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let credentials = FakeSub2APICredentialStore()
        let store = UserDefaultsDeckConfigurationStore(
            defaults: defaults,
            storageKey: "deckConfiguration",
            credentialStore: credentials
        )
        let item = Self.sub2APICapacityItem(
            groupID: 1215,
            groupName: "PLU",
            availableConcurrency: 3078
        )
        var storedState = DeckGridInteractionState(layout: .h200Prototype)
        storedState.assign(.sub2API, to: 3)
        storedState.setSub2APIBaseURL("api.example.com", for: 3)
        storedState.setSub2APITargetGroupID(1215, for: 3)
        storedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        #expect(store.saveInteractionState(storedState, for: .h200Prototype) == .success)
        let saveCallCountBeforeRefresh = credentials.saveCallCount
        let fetcher = FakeSub2APIFetcher(results: [.success(item: item)])
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            sub2APIFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count == 1
                && model.interactionState.configuration(for: 3)?.sub2API.lastResult == .success(item: item)
                && Self.hasSyncedDisplayTitle("3078", for: 3, syncer: syncer)
        }

        #expect(saveCallCountBeforeRefresh == 1)
        #expect(credentials.saveCallCount == saveCallCountBeforeRefresh)
    }

    @MainActor
    @Test func topBrightnessSliderSendsLatestValueWithoutPilingUp() async throws {
        let syncer = FakeH200DeckSyncer(brightnessDelayNanoseconds: 100_000_000)
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        let sentDisplayCount = syncer.sentDisplays.count

        model.previewBrightnessPercent(10)
        model.previewBrightnessPercent(20)
        model.previewBrightnessPercent(30)
        model.commitBrightnessPercent(30)

        #expect(model.brightnessPercent == 30)
        #expect(store.savedBrightnessPercents == [30])
        try await Self.waitUntil {
            syncer.brightnessPercents == [10, 30]
                && syncer.sentDisplays.count == sentDisplayCount
        }
    }

    @MainActor
    @Test func topBrightnessSliderLoadsPersistedValue() {
        let store = FakeDeckConfigurationStore(loadedBrightnessPercent: 65)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )

        #expect(model.brightnessPercent == 65)
    }

    @Test func builtInDisplayBrightnessMapsZeroToSeventyPercentAcrossDeckRange() {
        #expect(BuiltInDisplayBrightnessMapping.deckPercent(for: 0) == 0)
        #expect(BuiltInDisplayBrightnessMapping.deckPercent(for: 0.35) == 50)
        #expect(BuiltInDisplayBrightnessMapping.deckPercent(for: 0.7) == 100)
        #expect(BuiltInDisplayBrightnessMapping.deckPercent(for: 1) == 100)
        #expect(BuiltInDisplayBrightnessMapping.deckPercent(for: -0.5) == 0)
    }

    @Test func nightShiftStrengthMapsLinearlyFromSixThousandFiveHundredToTwoThousandFiveHundredKelvin() {
        #expect(NightShiftColorTemperatureMapping.kelvin(
            for: NightShiftState(isEnabled: false, strength: 1)
        ) == nil)
        #expect(NightShiftColorTemperatureMapping.kelvin(
            for: NightShiftState(isEnabled: true, strength: 0)
        ) == 6_500)
        #expect(NightShiftColorTemperatureMapping.kelvin(
            for: NightShiftState(isEnabled: true, strength: 0.5)
        ) == 4_500)
        #expect(NightShiftColorTemperatureMapping.kelvin(
            for: NightShiftState(isEnabled: true, strength: 1)
        ) == 2_500)
    }

    @Test func buttonColorTemperatureFilterWarmsWhitePixels() throws {
        let sourceData = Self.solidColorIconPNGData(color: .white)
        let sourceBitmap = try #require(NSBitmapImageRep(data: sourceData))

        let warmData = try H200ButtonColorTemperatureFilter.pngData(
            from: sourceBitmap,
            colorTemperatureKelvin: 2_500
        )
        let warmBitmap = try #require(NSBitmapImageRep(data: warmData))
        let warmColor = try #require(
            warmBitmap.colorAt(x: 32, y: 32)?.usingColorSpace(.deviceRGB)
        )

        #expect(warmColor.redComponent >= warmColor.greenComponent)
        #expect(warmColor.greenComponent > warmColor.blueComponent)
    }

    @MainActor
    @Test func displayServicesReaderReadsBrightnessInsideApplicationTestHost() {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(
            UInt32(displayIDs.count),
            &displayIDs,
            &displayCount
        ) == .success,
        displayIDs.prefix(Int(displayCount)).contains(where: {
            CGDisplayIsBuiltin($0) != 0
        }) else {
            return
        }

        let result = DisplayServicesBuiltInDisplayBrightnessReader().readResult()

        guard case let .success(brightness) = result else {
            Issue.record("DisplayServices 读取失败：\(result)")
            return
        }
        #expect(brightness >= 0)
        #expect(brightness <= 1)
    }

    @MainActor
    @Test func builtInDisplayBrightnessMonitorOnlyReportsChangesWhileEnabled() {
        let reader = FakeBuiltInDisplayBrightnessReader(brightness: 0.35)
        let monitor = BuiltInDisplayBrightnessMonitor(reader: reader, pollInterval: 3_600)
        var observedBrightness: [Double] = []
        monitor.onBrightnessChange = {
            observedBrightness.append($0)
        }

        monitor.start()
        monitor.refresh()
        reader.brightness = 0.7
        monitor.refresh()
        monitor.stop()
        reader.brightness = 0.2
        monitor.refresh()

        #expect(observedBrightness == [0.35, 0.7])
        #expect(!monitor.isMonitoring)
    }

    @MainActor
    @Test func nightShiftMonitorOnlyReportsStateChangesWhileEnabled() {
        let reader = FakeNightShiftStateReader(
            state: NightShiftState(isEnabled: false, strength: 0.5)
        )
        let monitor = NightShiftMonitor(reader: reader, pollInterval: 3_600)
        var observedStates: [NightShiftState] = []
        monitor.onStateChange = {
            observedStates.append($0)
        }

        monitor.start()
        monitor.refresh()
        reader.state = NightShiftState(isEnabled: true, strength: 0.5)
        monitor.refresh()
        monitor.stop()
        reader.state = NightShiftState(isEnabled: true, strength: 1)
        monitor.refresh()

        #expect(observedStates == [
            NightShiftState(isEnabled: false, strength: 0.5),
            NightShiftState(isEnabled: true, strength: 0.5),
        ])
        #expect(!monitor.isMonitoring)
    }

    @MainActor
    @Test("系统夜览按键独立跟随状态，并向 H200 更新灰底图标")
    func nightShiftButtonTracksSystemWithoutBrightnessFollowing() async throws {
        let layout = DeckGridLayout.h200Prototype
        let key = try #require(layout.keys.first { $0.columnSpan == 1 })
        var state = DeckGridInteractionState(layout: layout)
        let assigned = state.assign(.nightShift, to: key.id)
        #expect(assigned)
        #expect(DeckKeyFunction.nightShift.pressRuntimeAction == .toggleNightShift)
        #expect(ContentView.functionSections.first { $0.title == "系统" }?.functions == [.nightShift])
        let reader = FakeNightShiftStateReader(state: NightShiftState(isEnabled: false, strength: 0.5))
        let monitor = NightShiftMonitor(reader: reader, pollInterval: 3_600)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: state),
            nightShiftMonitor: monitor
        )

        #expect(!model.followsBuiltInDisplayBrightness)
        #expect(monitor.isMonitoring)
        model.checkOnLaunch()
        try await Self.waitUntil { model.syncSummary != nil }
        let off = model.interactionState.display(for: key)
        #expect(off.nightShiftButtonState == .off)

        reader.state = NightShiftState(isEnabled: true, strength: 0.5)
        monitor.refresh()
        let on = model.interactionState.display(for: key)
        #expect(on.nightShiftButtonState == .on)
        #expect(on.renderIdentity != off.renderIdentity)
        try await Self.waitUntil {
            syncer.partialDisplays.last?.first(where: { $0.id == key.id })?.nightShiftButtonState == .on
        }
        #expect(syncer.colorTemperatures.isEmpty)

        let renderer = H200ButtonIconRenderer()
        let black = try #require(NSBitmapImageRep(data: renderer.pngData(for: off)))
        let gray = try #require(NSBitmapImageRep(data: renderer.pngData(for: on, colorTemperatureKelvin: 2_500)))
        let midX = black.pixelsWide / 2
        let midY = black.pixelsHigh / 2
        for bitmap in [black, gray] {
            let corner = try #require(bitmap.colorAt(x: 0, y: 0))
            let top = try #require(bitmap.colorAt(x: midX, y: 1))
            let left = try #require(bitmap.colorAt(x: 1, y: midY))
            #expect(corner.alphaComponent < 0.02)
            #expect(top.alphaComponent > 0.98)
            #expect(left.alphaComponent > 0.98)
        }
        let blackPixel = try #require(black.colorAt(x: midX, y: 1)?.usingColorSpace(.deviceRGB))
        let grayPixel = try #require(gray.colorAt(x: midX, y: 1)?.usingColorSpace(.deviceRGB))
        #expect(blackPixel.redComponent < 0.02)
        #expect((0.2...0.5).contains(grayPixel.redComponent))
        #expect(abs(grayPixel.redComponent - grayPixel.blueComponent) < 0.02)

        let hasMatchingGlyph = stride(from: 0, to: black.pixelsHigh, by: 2).contains { y in
            stride(from: 0, to: black.pixelsWide, by: 2).contains { x in
                guard let white = black.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let dark = gray.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return white.alphaComponent > 0.95 && min(white.redComponent, white.greenComponent, white.blueComponent) > 0.95
                    && dark.alphaComponent > 0.95 && max(dark.redComponent, dark.greenComponent, dark.blueComponent) < 0.05
            }
        }
        #expect(hasMatchingGlyph)
    }

    @MainActor
    @Test func followingBuiltInDisplayBrightnessPersistsAndUpdatesConnectedDeck() async throws {
        let reader = FakeBuiltInDisplayBrightnessReader(brightness: 0.35)
        let monitor = BuiltInDisplayBrightnessMonitor(reader: reader, pollInterval: 3_600)
        let nightShiftReader = FakeNightShiftStateReader(
            state: NightShiftState(isEnabled: true, strength: 0.5)
        )
        let nightShiftMonitor = NightShiftMonitor(
            reader: nightShiftReader,
            pollInterval: 3_600
        )
        let store = FakeDeckConfigurationStore(loadedFollowsBuiltInDisplayBrightness: true)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            builtInDisplayBrightnessMonitor: monitor,
            nightShiftMonitor: nightShiftMonitor
        )

        #expect(model.followsBuiltInDisplayBrightness)
        #expect(model.brightnessPercent == 50)
        #expect(monitor.isMonitoring)
        #expect(nightShiftMonitor.isMonitoring)
        #expect(syncer.colorTemperatures == [4_500])
        #expect(store.savedBrightnessPercents == [50])

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.brightnessPercents == [50]
        }

        reader.brightness = 0.7
        monitor.refresh()
        try await Self.waitUntil {
            syncer.brightnessPercents == [50, 100]
        }
        #expect(model.brightnessPercent == 100)

        nightShiftReader.state = NightShiftState(isEnabled: true, strength: 1)
        nightShiftMonitor.refresh()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }
        #expect(syncer.colorTemperatures == [4_500, 2_500])

        model.setFollowsBuiltInDisplayBrightness(false)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 3
        }
        #expect(store.savedFollowsBuiltInDisplayBrightness == [false])
        #expect(!monitor.isMonitoring)
        #expect(!nightShiftMonitor.isMonitoring)
        #expect(syncer.colorTemperatures == [4_500, 2_500, nil])
    }

    @MainActor
    @Test func buttonVisualDimmingChangePersistsAndResyncsDisplay() async throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFolder, to: 2)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 2)
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore(loadedState: state)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        #expect(syncer.sentDisplays.last?.first(where: { $0.id == 2 })?.folderButtonContent?.dimsBackground == true)

        model.setButtonVisualDimmingEnabled(false, for: 2)

        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }
        #expect(store.savedStates.last?.configuration(for: 2)?.buttonVisualConfiguration?.dimsBackground == false)
        #expect(syncer.partialDisplays.last?.first?.folderButtonContent?.dimsBackground == false)
    }

    @MainActor
    @Test func successfulLaunchSendsPersistedBrightnessAfterStartup() async throws {
        let store = FakeDeckConfigurationStore(loadedBrightnessPercent: 65)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            syncer.brightnessPercents == [65]
        }
        #expect(model.brightnessPercent == 65)
        #expect(syncer.sentDisplays.count == 1)
    }

    @MainActor
    @Test func topBrightnessSliderFailureShowsAlert() async throws {
        let code = Self.exclusiveAccessReturnCode()
        let syncer = FakeH200DeckSyncer(brightnessFailures: [.communicationPortOccupied(code)])
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            folderOpener: FakeFinderFolderOpener()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.commitBrightnessPercent(25)
        try await Self.waitUntil {
            model.alert?.title == "H200 通信端口被占用"
        }

        #expect(syncer.brightnessPercents == [25])
        #expect(model.alert?.message.contains("有其他应用正在占用 H200 通信端口") == true)
    }

    @MainActor
    @Test func brightnessAdjustmentRequiresRunningAdjuster() {
        let adjuster = FakeBrightnessAdjuster()

        BrightnessAdjustmentRuntime.shared.register(adjuster)
        BrightnessAdjustmentRuntime.shared.unregister(adjuster)

        #expect(BrightnessAdjustmentRuntime.shared.adjustBrightness(to: 25) == .appNotRunning)
        #expect(adjuster.appliedPercents.isEmpty)
    }

    @MainActor
    @Test func brightnessAdjustmentRequiresConnectedAndSyncedModel() {
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )
        BrightnessAdjustmentRuntime.shared.register(model)
        defer {
            BrightnessAdjustmentRuntime.shared.unregister(model)
        }

        #expect(BrightnessAdjustmentRuntime.shared.adjustBrightness(to: 25) == .deviceNotReady)
        #expect(model.brightnessPercent == DeckBrightnessConfiguration.defaultPercent)
        #expect(store.savedBrightnessPercents.isEmpty)
    }

    @MainActor
    @Test func brightnessAdjustmentSendsWithoutPersisting() async throws {
        let store = FakeDeckConfigurationStore()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )
        BrightnessAdjustmentRuntime.shared.register(model)
        defer {
            BrightnessAdjustmentRuntime.shared.unregister(model)
        }

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        let result = BrightnessAdjustmentRuntime.shared.adjustBrightness(to: 35)

        #expect(result == .sent(35))
        #expect(model.brightnessPercent == 35)
        #expect(store.savedBrightnessPercents.isEmpty)
        try await Self.waitUntil {
            syncer.brightnessPercents == [35]
        }
    }

    @MainActor
    @Test func brightnessZeroPausesInternalRefreshAndRestoringBrightnessRefetches() async throws {
        let sub2APIItem = Self.sub2APICapacityItem(groupID: 1215, groupName: "PLU", availableConcurrency: 3078)
        let gameStatus = Self.mihoyoStatus(game: .genshin, currentStamina: 180, maxStamina: 200)
        let fetcher = FakeSub2APIFetcher(defaultResult: .success(item: sub2APIItem))
        let mihoyoService = FakeMihoyoGameService(defaultFetchResult: .success(gameStatus))
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.sub2API, to: 3)
        loadedState.setSub2APIBaseURL("api.example.com", for: 3)
        loadedState.setSub2APITargetGroupID(1215, for: 3)
        loadedState.setSub2APIBearerKey(Self.sub2APIAuthJSON(accessToken: "token"), for: 3)
        loadedState.setSub2APIRefreshInterval(5, for: 3)
        loadedState.assign(.genshinStatus, to: 4)
        loadedState.setMihoyoGameRefreshIntervalMinutes(1, for: 4)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            sub2APIFetcher: fetcher,
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: FakeMihoyoSessionStore(loadedSession: Self.mihoyoSession()),
            sub2APIRefreshSecondDuration: 0.02,
            mihoyoGameRefreshMinuteDuration: 0.1
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requests.count >= 1 && mihoyoService.fetchRequests.count >= 1
        }

        model.commitBrightnessPercent(0)
        try await Self.waitUntil {
            syncer.internalRefreshPausedValues.contains(true)
                && syncer.brightnessPercents.contains(0)
        }
        let pausedSub2APIRequestCount = fetcher.requests.count
        let pausedGameRequestCount = mihoyoService.fetchRequests.count
        try await Task.sleep(nanoseconds: 160_000_000)

        #expect(fetcher.requests.count == pausedSub2APIRequestCount)
        #expect(mihoyoService.fetchRequests.count == pausedGameRequestCount)

        model.commitBrightnessPercent(20)

        try await Self.waitUntil {
            syncer.internalRefreshPausedValues.contains(false)
                && fetcher.requests.count > pausedSub2APIRequestCount
                && mihoyoService.fetchRequests.count > pausedGameRequestCount
        }
    }

    @MainActor
    @Test func shortcutsBrightnessZeroPausesInternalRefreshWithoutPersisting() async throws {
        let store = FakeDeckConfigurationStore()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: FakeFinderFolderOpener()
        )
        BrightnessAdjustmentRuntime.shared.register(model)
        defer {
            BrightnessAdjustmentRuntime.shared.unregister(model)
        }

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }

        let result = BrightnessAdjustmentRuntime.shared.adjustBrightness(to: 0)

        #expect(result == .sent(0))
        #expect(model.brightnessPercent == 0)
        #expect(store.savedBrightnessPercents.isEmpty)
        try await Self.waitUntil {
            syncer.brightnessPercents == [0]
                && syncer.internalRefreshPausedValues.contains(true)
        }
    }

    @Test func fakeDeckSyncerReturnsElapsedTimeAfterBlockingPackageSend() {
        let syncer = FakeH200DeckSyncer(packageDelayNanoseconds: 25_000_000)
        let layout = DeckGridLayout.h200Prototype
        let display = DeckGridInteractionState(layout: layout).display(for: layout.keys[0])

        let result = syncer.sendStartupPackage(displays: [display])

        #expect(syncer.sentDisplays.count == 1)
        #expect(result.elapsedNanoseconds >= 25_000_000)
        #expect(result.elapsedMilliseconds >= 25)
    }

    @MainActor
    @Test func physicalButtonPageFolderNavigatesAndSendsFullPagePackage() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.pageFolder)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }

        syncer.emitInput(H200InputEvent(state: 1, index: 1, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 1, type: .button, action: .release))

        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }
        #expect(model.interactionState.currentPageDepth == 1)
        #expect(model.interactionState.configuration(for: 13)?.function == .pageBack)
        #expect(syncer.sentDisplays.last?.count == 14)
        #expect(syncer.sentDisplays.last?[12].pageBackButtonContent?.displayName == "")
        #expect(syncer.sentDisplays.last?[12].buttonVisualContent.dimsBackground == false)
        #expect(store.savedStates.last?.currentPageID == DeckGridInteractionState.rootPageID)
    }

    @MainActor
    @Test func physicalButtonPageBackReturnsAndSendsFullPagePackage() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.pageFolder)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }
        model.navigateKey(keyID: 2)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }

        syncer.emitInput(H200InputEvent(state: 1, index: 12, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 12, type: .button, action: .release))

        try await Self.waitUntil {
            syncer.sentDisplays.count == 3
        }
        #expect(model.interactionState.currentPageID == DeckGridInteractionState.rootPageID)
        #expect(syncer.sentDisplays.last?.count == 14)
        #expect(syncer.sentDisplays.last?[1].pageFolderButtonContent?.displayName == "功能夹")
    }

    @MainActor
    @Test func hiddenPageNameCommitPersistsWithoutRenamingVisibleFolder() async throws {
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }

        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.pageFolder)
        let childPageID = try #require(model.interactionState.pageID(for: 3))
        model.navigateKey(keyID: 3)
        try await Self.waitUntil {
            model.interactionState.currentPageID == childPageID
                && syncer.sentDisplays.count == 2
        }

        model.selectKey(keyID: 3)
        model.previewButtonVisualName("子页名称", for: 3, pageID: childPageID)
        model.navigateKey(keyID: 13)
        try await Self.waitUntil {
            model.interactionState.currentPageID == DeckGridInteractionState.rootPageID
                && syncer.sentDisplays.count == 3
        }
        let partialDisplayCountBeforeCommit = syncer.partialDisplays.count

        model.setButtonVisualName("子页名称", for: 3, pageID: childPageID)

        let folderKey = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        #expect(model.interactionState.display(for: folderKey).pageFolderButtonContent?.displayName == "功能夹")
        #expect(
            model.interactionState.persistedPages
                .first { $0.id == childPageID }?
                .configurations[3]?
                .buttonVisualConfiguration?.name == "子页名称"
        )
        #expect(syncer.partialDisplays.count == partialDisplayCountBeforeCommit)
        #expect(
            store.savedStates.last?.persistedPages
                .first { $0.id == childPageID }?
                .configurations[3]?
                .buttonVisualConfiguration?.name == "子页名称"
        )
    }

    @MainActor
    @Test func pageFolderAutomaticallyReturnsToParentAfterIdleTimeout() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            pageFolderAutoReturnDurationNanoseconds: 250_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.pageFolder)
        model.navigateKey(keyID: 2)

        try await Self.waitUntil {
            model.interactionState.currentPageDepth == 1 && syncer.sentDisplays.count == 2
        }
        try await Self.waitUntil {
            model.interactionState.isOnRootPage && syncer.sentDisplays.count == 3
        }

        #expect(syncer.sentDisplays.last?[1].pageFolderButtonContent?.displayName == "功能夹")
    }

    @MainActor
    @Test func physicalButtonPressResetsPageFolderIdleTimeout() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            pageFolderAutoReturnDurationNanoseconds: 500_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.pageFolder)
        model.navigateKey(keyID: 2)
        try await Self.waitUntil {
            model.interactionState.currentPageDepth == 1 && syncer.sentDisplays.count == 2
        }

        try await Task.sleep(nanoseconds: 300_000_000)
        syncer.emitInput(H200InputEvent(state: 1, index: 0, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 0, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(model.interactionState.currentPageDepth == 1)
        #expect(syncer.sentDisplays.count == 2)
        try await Self.waitUntil {
            model.interactionState.isOnRootPage && syncer.sentDisplays.count == 3
        }
    }

    @MainActor
    @Test func selectingRootPageByLabelSendsFullPagePackage() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.openFolder)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }
        model.addRootPageAfterCurrent()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }
        let firstPageID = model.interactionState.rootPageNavigationItems[0].id

        model.selectRootPage(pageID: firstPageID)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 3
        }

        #expect(model.interactionState.currentRootPageIndex == 0)
        #expect(model.interactionState.configuration(for: 2)?.function == .openFolder)
        #expect(syncer.sentDisplays.last?.count == 14)
        #expect(syncer.sentDisplays.last?[1].folderButtonContent?.displayName == "选择文件夹")
    }

    @MainActor
    @Test func physicalButtonRootPageTurnSendsFullPagePackageOnlyOnRootPages() async throws {
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }

        model.selectKey(keyID: 2)
        model.assignSelectedFunction(.nextPage)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 1
        }
        model.addRootPageAfterCurrent()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 2
        }
        model.selectKey(keyID: 1)
        model.assignSelectedFunction(.previousPage)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 2
        }

        syncer.emitInput(H200InputEvent(state: 1, index: 0, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 0, type: .button, action: .release))
        try await Self.waitUntil {
            syncer.sentDisplays.count == 3
        }
        #expect(model.interactionState.currentRootPageIndex == 0)

        syncer.emitInput(H200InputEvent(state: 1, index: 1, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 1, type: .button, action: .release))
        try await Self.waitUntil {
            syncer.sentDisplays.count == 4
        }
        #expect(model.interactionState.currentRootPageIndex == 1)

        model.selectKey(keyID: 3)
        model.assignSelectedFunction(.pageFolder)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 3
        }
        model.navigateKey(keyID: 3)
        try await Self.waitUntil {
            syncer.sentDisplays.count == 5
        }
        let folderPageID = model.interactionState.currentPageID
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.previousPage)
        try await Self.waitUntil {
            syncer.partialDisplays.count == 4
        }

        let sentDisplayCountBeforeFolderPageTurn = syncer.sentDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))

        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(model.interactionState.currentPageID == folderPageID)
        #expect(syncer.sentDisplays.count == sentDisplayCountBeforeFolderPageTurn)
    }

    @MainActor
    @Test func noOpRootPageTurnDoesNotCancelPendingWebPageMetadata() async throws {
        let syncer = FakeH200DeckSyncer()
        let fetcher = FakeWebPageMetadataFetcher(
            results: [
                WebPageMetadata(title: "No-op Site", iconSnapshot: nil),
            ],
            fetchDelayNanoseconds: 120_000_000
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            webPageMetadataFetcher: fetcher
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        model.setSelectedWebPageURLString("example.com")
        model.submitSelectedWebPageURLString()
        try await Self.waitUntil {
            fetcher.requests == ["example.com"]
        }

        model.selectKey(keyID: 1)
        model.assignSelectedFunction(.previousPage)
        try await Self.waitUntil {
            syncer.partialDisplays.count >= 2
        }
        let sentDisplayCountBeforeNoOpTurn = syncer.sentDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 0, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 0, type: .button, action: .release))

        try await Self.waitUntil {
            model.interactionState.openWebPageConfiguration(for: 4).title == "No-op Site"
        }
        #expect(model.interactionState.currentRootPageIndex == 0)
        #expect(syncer.sentDisplays.count == sentDisplayCountBeforeNoOpTurn)
        #expect(fetcher.requests == ["example.com"])
    }

    @MainActor
    @Test func physicalButtonShortPressIncrementsTallyWithoutChangingUISelection() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 3)
        syncer.emitInput(H200InputEvent(state: 1, index: 6, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 6, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 1, index: 6, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 6, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(model.interactionState.selectedKeyID == 3)
        #expect(model.interactionState.tallyValue(for: 7) == 2)
    }

    @MainActor
    @Test func physicalButtonShortPressOpensConfiguredFolderWithoutSyncingDisplay() async throws {
        let opener = FakeFinderFolderOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            folderOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        model.setSelectedFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"))
        let sentDisplayCount = syncer.sentDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths == ["/Users/ibobby/Documents"])
        #expect(syncer.sentDisplays.count == sentDisplayCount)
        #expect(model.interactionState.selectedKeyID == 4)
    }

    @MainActor
    @Test func physicalButtonOpenFolderPersistsRefreshedBookmarkWithoutSyncingDisplay() async throws {
        let opener = FakeFinderFolderOpener()
        let refreshedBookmarkData = try #require("refreshed-bookmark".data(using: .utf8))
        opener.result = .opened(refreshedConfiguration: Self.folderConfiguration(
            path: "/Users/ibobby/Documents",
            bookmarkData: refreshedBookmarkData
        ))
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            folderOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        let backgroundPNGData = Self.solidColorIconPNGData(color: .systemBlue)
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        model.setSelectedFolderConfiguration(Self.folderConfiguration(
            path: "/Users/ibobby/Documents",
            bookmarkData: Data("old-bookmark".utf8),
            backgroundPNGData: backgroundPNGData
        ))
        try await Self.waitUntil {
            syncer.partialDisplays.count >= 2
        }
        let sentDisplayCount = syncer.sentDisplays.count
        let partialDisplayCount = syncer.partialDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))

        try await Self.waitUntil {
            store.savedStates.last?.openFolderConfiguration(for: 4).bookmarkData == refreshedBookmarkData
        }

        #expect(opener.openedPaths == ["/Users/ibobby/Documents"])
        #expect(model.interactionState.openFolderConfiguration(for: 4).bookmarkData == refreshedBookmarkData)
        #expect(model.interactionState.buttonVisualConfiguration(for: 4)?.backgroundPNGData == backgroundPNGData)
        #expect(store.savedStates.last?.buttonVisualConfiguration(for: 4)?.backgroundPNGData == backgroundPNGData)
        #expect(syncer.sentDisplays.count == sentDisplayCount)
        #expect(syncer.partialDisplays.count == partialDisplayCount)
        #expect(model.interactionState.selectedKeyID == 4)
    }

    @MainActor
    @Test func physicalButtonOpenFolderWithoutFolderDoesNothing() async throws {
        let opener = FakeFinderFolderOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            folderOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths.isEmpty)
    }

    @MainActor
    @Test func physicalButtonOpenFolderWithLegacyPathOnlyConfigurationDoesNothing() async throws {
        let opener = FakeFinderFolderOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            folderOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        model.setSelectedFolderConfiguration(Self.folderConfiguration(
            path: "/Users/ibobby/Documents",
            bookmarkData: nil
        ))
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths.isEmpty)
        #expect(opener.openedConfigurations.isEmpty)
    }

    @MainActor
    @Test func physicalButtonShortPressOpensConfiguredFileWithoutSyncingDisplay() async throws {
        let opener = FakeFinderFileOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            fileOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFile)
        model.setSelectedFileConfiguration(Self.fileConfiguration(path: "/Users/ibobby/Documents/report.pdf"))
        let sentDisplayCount = syncer.sentDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths == ["/Users/ibobby/Documents/report.pdf"])
        #expect(syncer.sentDisplays.count == sentDisplayCount)
        #expect(model.interactionState.selectedKeyID == 4)
    }

    @MainActor
    @Test func physicalButtonOpenFilePersistsRefreshedBookmarkWithoutSyncingDisplay() async throws {
        let opener = FakeFinderFileOpener()
        let refreshedBookmarkData = try #require("refreshed-bookmark".data(using: .utf8))
        let iconPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let blurredIconPNGData = Self.solidColorIconPNGData(color: .systemBlue)
        opener.result = .opened(refreshedConfiguration: Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            bookmarkData: refreshedBookmarkData
        ))
        let syncer = FakeH200DeckSyncer()
        let store = FakeDeckConfigurationStore()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: store,
            fileOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFile)
        model.setSelectedFileConfiguration(Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            bookmarkData: Data("old-bookmark".utf8),
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData,
            usesBlurredIcon: true
        ))
        try await Self.waitUntil {
            syncer.partialDisplays.count >= 2
        }
        let sentDisplayCount = syncer.sentDisplays.count
        let partialDisplayCount = syncer.partialDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))

        try await Self.waitUntil {
            store.savedStates.last?.openFileConfiguration(for: 4).bookmarkData == refreshedBookmarkData
        }

        #expect(opener.openedPaths == ["/Users/ibobby/Documents/report.pdf"])
        #expect(model.interactionState.openFileConfiguration(for: 4).bookmarkData == refreshedBookmarkData)
        #expect(model.interactionState.openFileConfiguration(for: 4).iconPNGData == iconPNGData)
        #expect(model.interactionState.openFileConfiguration(for: 4).blurredIconPNGData == blurredIconPNGData)
        #expect(model.interactionState.openFileConfiguration(for: 4).usesBlurredIcon)
        #expect(store.savedStates.last?.openFileConfiguration(for: 4).iconPNGData == iconPNGData)
        #expect(store.savedStates.last?.openFileConfiguration(for: 4).blurredIconPNGData == blurredIconPNGData)
        #expect(syncer.sentDisplays.count == sentDisplayCount)
        #expect(syncer.partialDisplays.count == partialDisplayCount)
        #expect(model.interactionState.selectedKeyID == 4)
    }

    @MainActor
    @Test func physicalButtonOpenFileWithoutFileDoesNothing() async throws {
        let opener = FakeFinderFileOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            fileOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFile)
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths.isEmpty)
    }

    @MainActor
    @Test func physicalButtonOpenFileWithLegacyPathOnlyConfigurationDoesNothing() async throws {
        let opener = FakeFinderFileOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            fileOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFile)
        model.setSelectedFileConfiguration(Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            bookmarkData: nil
        ))
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths.isEmpty)
        #expect(opener.openedConfigurations.isEmpty)
    }

    @MainActor
    @Test func physicalButtonShortPressOpensConfiguredWebPageWithoutSyncingDisplay() async throws {
        let opener = FakeWebPageOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            webPageOpener: opener,
            webPageMetadataFetcher: FakeWebPageMetadataFetcher()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        model.setSelectedWebPageURLString("example.com")
        let sentDisplayCount = syncer.sentDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedURLs.map(\.absoluteString) == ["https://example.com"])
        #expect(opener.openedConfigurations.map(\.urlString) == ["example.com"])
        #expect(syncer.sentDisplays.count == sentDisplayCount)
        #expect(model.interactionState.selectedKeyID == 4)
    }

    @MainActor
    @Test func physicalButtonOpenWebPageWithoutURLDoesNothing() async throws {
        let opener = FakeWebPageOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            webPageOpener: opener
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openWebPage)
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedURLs.isEmpty)
        #expect(opener.openedConfigurations.isEmpty)
    }

    @MainActor
    @Test func physicalButtonShortPressConnectsConfiguredSMBServerWithoutSyncingDisplay() async throws {
        let connector = FakeSMBServerConnector()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            smbServerConnector: connector
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.connectSMBServer)
        model.setSelectedSMBServerAddress("nas.local/media")
        model.setSelectedSMBServerName("NAS")
        let sentDisplayCount = syncer.sentDisplays.count
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(connector.connectedAddresses == ["nas.local/media"])
        #expect(syncer.sentDisplays.count == sentDisplayCount)
        #expect(model.interactionState.selectedKeyID == 4)
    }

    @MainActor
    @Test func physicalButtonConnectSMBServerWithoutAddressDoesNothing() async throws {
        let connector = FakeSMBServerConnector()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            smbServerConnector: connector
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.connectSMBServer)
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(connector.connectedAddresses.isEmpty)
    }

    @MainActor
    @Test func longPressOpenFolderIsNotSuppressedByTallyResetLogic() async throws {
        let opener = FakeFinderFolderOpener()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            folderOpener: opener,
            longPressDurationNanoseconds: 10_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.openFolder)
        model.setSelectedFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"))
        syncer.emitInput(H200InputEvent(state: 1, index: 3, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 30_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 3, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(opener.openedPaths == ["/Users/ibobby/Documents"])
    }

    @MainActor
    @Test func physicalReleaseAndEncoderEventsDoNotTriggerGridPresses() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        syncer.emitInput(H200InputEvent(state: 1, index: 6, type: .button, action: .release))
        syncer.emitInput(H200InputEvent(state: 1, index: 17, type: .encoder, action: .press))
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(model.interactionState.selectedKeyID == 1)
        #expect(model.interactionState.configurations.values.allSatisfy { $0.tally.value == 0 })
    }

    @MainActor
    @Test func longPressResetsTallyToConfiguredDefault() async throws {
        let connectedIdentity = Self.protocolInterfaceIdentity()
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(connectedIdentity)]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            longPressDurationNanoseconds: 10_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.setSelectedTallyDefaultValue(5)
        syncer.emitInput(H200InputEvent(state: 1, index: 0, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 5_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 0, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 20_000_000)
        syncer.emitInput(H200InputEvent(state: 1, index: 0, type: .button, action: .press))
        try await Task.sleep(nanoseconds: 30_000_000)
        syncer.emitInput(H200InputEvent(state: 0, index: 0, type: .button, action: .release))
        try await Task.sleep(nanoseconds: 20_000_000)

        #expect(model.interactionState.tallyDefaultValue(for: 1) == 5)
        #expect(model.interactionState.tallyValue(for: 1) == 5)
        #expect(model.interactionState.pressedKeyIDs.isEmpty)
    }

    @MainActor
    @Test func syncFailureShowsPackageNotSentAlert() async throws {
        let code = Self.exclusiveAccessReturnCode()
        let syncer = FakeH200DeckSyncer(results: [.failure(.communicationPortOccupied(code), elapsedNanoseconds: 0)])
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore()
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            model.alert?.title == "H200 通信端口被占用"
        }

        #expect(model.alert?.title == "H200 通信端口被占用")
        #expect(model.alert?.message.contains("按键包尚未发送") == true)
        #expect(model.syncSummary == nil)
    }

    @MainActor
    @Test func buttonPackageManifestMatchesDisplays() throws {
        let displays = DeckGridInteractionState(layout: .h200Prototype).displays(for: .h200Prototype)
        let builder = H200ButtonPackageBuilder(renderer: FakeH200ButtonIconRenderer())

        let package = try builder.buildPackage(displays: displays)
        let manifest = try JSONSerialization.jsonObject(with: package.manifestData) as? [String: Any] ?? [:]
        let firstEntry = manifest["0_0"] as? [String: Any]
        let firstViewParam = (firstEntry?["ViewParam"] as? [[String: Any]])?.first
        let smallEntry = manifest["3_2"] as? [String: Any]
        let smallViewParam = (smallEntry?["ViewParam"] as? [[String: Any]])?.first

        #expect(package.displayCount == 14)
        #expect(Array(package.payload.prefix(4)) == [0x50, 0x4b, 0x03, 0x04])
        #expect(H200PacketBuilder.isPayloadSafe(package.payload))
        #expect(manifest.count == 14)
        #expect(firstViewParam?["Icon"] as? String == "Images/key_1.png")
        #expect(firstViewParam?["Text"] as? String == "")
        #expect(smallEntry?["SmallViewMode"] as? Int == 2)
        #expect(smallViewParam?["Icon"] as? String == "Images/key_14.png")
    }

    @Test func buttonPackageManifestUsesSelectedSmallWindowMode() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.setDisplayMode(.systemStatus, for: 14)
        let builder = H200ButtonPackageBuilder(renderer: FakeH200ButtonIconRenderer())

        let package = try builder.buildPackage(displays: state.displays(for: layout))
        let manifest = try JSONSerialization.jsonObject(with: package.manifestData) as? [String: Any] ?? [:]
        let smallEntry = manifest["3_2"] as? [String: Any]

        #expect(smallEntry?["SmallViewMode"] as? Int == H200SmallWindowMode.stats.rawValue)
    }

    @Test func buttonPackageUsesTransparentImageWhenClearingBuiltInSmallWindowMode() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.setDisplayMode(.clock, for: 14)
        let display = state.display(for: layout.keys[13])
        let builder = H200ButtonPackageBuilder(renderer: FailingH200ButtonIconRenderer())

        let package = try builder.buildPackage(displays: [display])
        let manifest = try JSONSerialization.jsonObject(with: package.manifestData) as? [String: Any] ?? [:]
        let smallEntry = manifest["3_2"] as? [String: Any]

        #expect(package.displayCount == 1)
        #expect(smallEntry?["SmallViewMode"] as? Int == H200SmallWindowMode.dial.rawValue)
        #expect(H200PacketBuilder.isPayloadSafe(package.payload))
    }

    @Test func realButtonPackageBuilderCreatesSafePayload() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.triggerShortPress(keyID: 7)
        state.triggerShortPress(keyID: 7)
        state.setTallyDefaultValue(12, for: 14)

        let package = try H200ButtonPackageBuilder().buildPackage(displays: state.displays(for: layout))

        #expect(package.displayCount == 14)
        #expect(H200PacketBuilder.isPayloadSafe(package.payload))
    }

    @Test func realIconRendererCreatesPNGForWideDisplay() throws {
        let display = DeckGridInteractionState(layout: .h200Prototype)
            .displays(for: .h200Prototype)
            .last!

        let png = try H200ButtonIconRenderer().pngData(for: display)

        #expect(Array(png.prefix(4)) == [0x89, 0x50, 0x4e, 0x47])
        #expect(!png.isEmpty)
    }

    @Test func autoSizedSingleLineTextFitsAllowedWidthAndHeight() {
        let text = AutoSizedSingleLineText(
            text: "8888",
            fontStyle: .monospacedDigitSystem,
            weight: .heavy,
            maxFontSize: 80,
            minFontSize: 12
        )

        let generousFont = text.fittedFont(allowedWidth: 500, allowedHeight: 500)
        let widthLimitedFont = text.fittedFont(allowedWidth: 72, allowedHeight: 500)
        let heightLimitedFont = text.fittedFont(allowedWidth: 500, allowedHeight: 18)

        #expect(abs(generousFont.pointSize - 80) < 0.001)
        #expect(widthLimitedFont.pointSize < generousFont.pointSize)
        #expect(heightLimitedFont.pointSize < generousFont.pointSize)
        #expect(widthLimitedFont.pointSize >= 12)
        #expect(heightLimitedFont.pointSize >= 12)
    }

    @Test func autoSizedSingleLineTextUsesSampleTextForReservedWidth() {
        let maxFont = NSFont.monospacedDigitSystemFont(ofSize: 80, weight: .heavy)
        let threeDigitWidth = ("000" as NSString).size(withAttributes: [.font: maxFont]).width
        let text = AutoSizedSingleLineText(
            text: "7",
            sampleText: "0000",
            fontStyle: .monospacedDigitSystem,
            weight: .heavy,
            maxFontSize: 80,
            minFontSize: 12
        )

        let fittedFont = text.fittedFont(allowedWidth: threeDigitWidth, allowedHeight: 500)

        #expect(fittedFont.pointSize < 80)
    }

    @Test func autoSizedSingleLineTextBuildsVerticallyCenteredLineRect() {
        let font = NSFont.systemFont(ofSize: 42, weight: .heavy)
        let outerRect = NSRect(x: 12, y: 30, width: 180, height: 92)
        let lineRect = AutoSizedSingleLineText.verticallyCenteredLineRect(font: font, in: outerRect)

        #expect(lineRect.minX == outerRect.minX)
        #expect(lineRect.width == outerRect.width)
        #expect(lineRect.height > 0)
        #expect(lineRect.height <= outerRect.height)
        #expect(abs(lineRect.midY - outerRect.midY) < 0.001)
    }

    @Test func shortcutSingleLineTextRendersNearButtonVerticalCenter() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFile, to: 2)
        state.setFileConfiguration(Self.fileConfiguration(path: "/Users/ibobby/Documents/report.pdf"), for: 2)
        state.setFileName("报告", for: 2)
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let textBounds = try #require(Self.brightPixelBounds(in: image))
        let buttonMidY = CGFloat(image.pixelsHigh) / 2

        #expect(abs(textBounds.midY - buttonMidY) < 10)
    }

    @Test func iconRendererUsesBlackButtonBackground() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.clearFunction(keyID: 4)
        let display = state.display(for: layout.keys[3])

        try Self.expectBlackButtonBackground(for: display)
    }

    @Test func iconRendererUsesBlackBackgroundForPlainFunctions() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.sub2API, to: 3)
        state.setSub2APITargetGroupID(1215, for: 3)
        state.setSub2APILastResult(.success(item: Sub2APICapacityItem(
            groupID: 1215,
            groupName: "PLU",
            groupPlatform: "claude",
            concurrencyUsed: 10,
            concurrencyMax: 3188,
            sessionsUsed: 0,
            sessionsMax: 0,
            rpmUsed: 0,
            rpmMax: 0
        )), for: 3)
        state.setTallyDefaultValue(7, for: 4)

        for key in [layout.keys[0], layout.keys[2], layout.keys[3]] {
            try Self.expectBlackButtonBackground(for: state.display(for: key))
        }
    }

    @Test func iconRendererUsesFolderBackgroundAndCenteredName() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFolder, to: 2)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 2)
        state.setFolderName("下载", for: 2)
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let color = try #require(image.colorAt(x: 50, y: 50)?.usingColorSpace(.deviceRGB))

        #expect(display.title == "下载")
        #expect(display.subtitle == "/Users/ibobby/Documents")
        #expect(display.folderButtonContent?.displayName == "下载")
        #expect(color.redComponent + color.greenComponent + color.blueComponent > 0.12)
        #expect(color.alphaComponent > 0.999)
    }

    @Test func iconRendererUsesCustomFolderBackgroundWhenPresent() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let backgroundPNGData = Self.solidColorIconPNGData(color: .systemRed)
        state.assign(.openFolder, to: 2)
        state.setFolderConfiguration(Self.folderConfiguration(
            path: "/Users/ibobby/Documents",
            backgroundPNGData: backgroundPNGData
        ), for: 2)
        state.setFolderName("下载", for: 2)
        state.setButtonVisualDimmingEnabled(false, for: 2)
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let color = try #require(image.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB))

        #expect(display.folderButtonContent?.backgroundPNGData == backgroundPNGData)
        #expect(color.redComponent > 0.9)
        #expect(color.redComponent > color.greenComponent * 2)
        #expect(color.redComponent > color.blueComponent * 2)
        #expect(color.alphaComponent > 0.999)
    }

    @Test func iconRendererDoesNotDrawFallbackNameWhenDisplayNameIsEmpty() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFolder, to: 2)
        state.setFolderConfiguration(Self.folderConfiguration(
            path: "/Users/ibobby/Documents",
            backgroundPNGData: Self.solidColorIconPNGData(color: .black)
        ), for: 2)
        state.setButtonVisualDimmingEnabled(false, for: 2)
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))

        #expect(display.folderButtonContent?.displayName == "Documents")
        #expect(display.buttonVisualContent.hasCustomDisplayName == false)
        #expect(Self.brightPixelBounds(in: image) == nil)
    }

    @Test func iconRendererDoesNotDrawFallbackNextPageNameWhenDisplayNameIsEmpty() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.nextPage, to: 2)
        state.setButtonVisualConfiguration(
            DeckKeyVisualConfiguration(
                backgroundPNGData: Self.solidColorIconPNGData(color: .black),
                dimsBackground: false
            ),
            for: 2
        )
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))

        #expect(display.title == "下一页")
        #expect(display.buttonVisualContent.hasCustomDisplayName == false)
        #expect(Self.brightPixelBounds(in: image) == nil)
    }

    @Test func iconRendererUsesPageFolderBackgroundAndDisplayName() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.pageFolder, to: 2)
        state.setButtonVisualDimmingEnabled(false, for: 2)
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let cornerColor = try #require(image.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB))
        let visibleBounds = try #require(Self.brightPixelBounds(in: image))

        #expect(display.title == "功能夹")
        #expect(display.pageFolderButtonContent?.displayName == "功能夹")
        #expect(display.pageFolderButtonContent?.backgroundPNGData != nil)
        #expect(cornerColor.alphaComponent > 0.999)
        #expect(cornerColor.redComponent < 0.01)
        #expect(cornerColor.greenComponent < 0.01)
        #expect(cornerColor.blueComponent < 0.01)
        #expect(visibleBounds.width > 20)
        #expect(visibleBounds.height > 20)
    }

    @Test func iconRendererUsesDefaultBackIconWithoutTextOrDimming() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.pageFolder, to: 2)
        state.enterPageFolder(keyID: 2)
        let display = state.display(for: layout.keys[12])
        let configuration = try #require(state.configuration(for: 13))

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let iconBounds = try #require(Self.brightPixelBounds(in: image))

        #expect(display.title.isEmpty)
        #expect(display.pageBackButtonContent?.displayName == "")
        #expect(configuration.function.systemImageName == "arrow.uturn.left")
        #expect(configuration.defaultButtonBackgroundPNGData != nil)
        #expect(display.buttonVisualContent.backgroundPNGData == configuration.defaultButtonBackgroundPNGData)
        #expect(display.buttonVisualContent.dimsBackground == false)
        #expect(iconBounds.width > 20)
        #expect(iconBounds.height > 20)
    }

    @Test func iconRendererUsesFileNameContentOnBlackBackground() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let iconPNGData = Self.solidColorIconPNGData(color: .systemRed)
        let blurredIconPNGData = Self.solidColorIconPNGData(color: .systemBlue)
        state.assign(.openFile, to: 2)
        state.setFileConfiguration(Self.fileConfiguration(
            path: "/Users/ibobby/Documents/report.pdf",
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData
        ), for: 2)
        state.setFileName("报告", for: 2)
        state.setButtonVisualDimmingEnabled(false, for: 2)
        let display = state.display(for: layout.keys[1])

        #expect(display.title == "报告")
        #expect(display.subtitle == "/Users/ibobby/Documents/report.pdf")
        #expect(display.fileButtonContent?.displayName == "报告")
        #expect(display.fileButtonContent?.backgroundPNGData == iconPNGData)

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let brightCornerColor = try #require(image.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB))
        #expect(brightCornerColor.redComponent > 0.7)
        #expect(brightCornerColor.redComponent > brightCornerColor.greenComponent + 0.25)
        #expect(brightCornerColor.redComponent > brightCornerColor.blueComponent + 0.25)
        #expect(brightCornerColor.alphaComponent > 0.999)

        state.setButtonVisualDimmingEnabled(true, for: 2)
        let dimmedDisplay = state.display(for: layout.keys[1])
        let dimmedPNG = try H200ButtonIconRenderer().pngData(for: dimmedDisplay)
        let dimmedImage = try #require(NSBitmapImageRep(data: dimmedPNG))
        let dimmedCornerColor = try #require(dimmedImage.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB))
        let brightLuma = brightCornerColor.redComponent + brightCornerColor.greenComponent + brightCornerColor.blueComponent
        let dimmedLuma = dimmedCornerColor.redComponent + dimmedCornerColor.greenComponent + dimmedCornerColor.blueComponent
        #expect(brightLuma > dimmedLuma)

        state.setButtonVisualDimmingEnabled(false, for: 2)
        state.setFileIconBlurEnabled(true, for: 2)
        let blurredDisplay = state.display(for: layout.keys[1])
        let blurredPNG = try H200ButtonIconRenderer().pngData(for: blurredDisplay)
        let blurredImage = try #require(NSBitmapImageRep(data: blurredPNG))
        let blurredCornerColor = try #require(blurredImage.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB))
        #expect(blurredDisplay.fileButtonContent?.backgroundPNGData == blurredIconPNGData)
        #expect(blurredCornerColor.blueComponent > 0.7)
        #expect(blurredCornerColor.blueComponent > blurredCornerColor.redComponent + 0.25)
    }

    @Test func iconRendererCanDisableShortcutBackgroundDimmingPerKey() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.openFolder, to: 2)
        state.setFolderConfiguration(Self.folderConfiguration(path: "/Users/ibobby/Documents"), for: 2)
        state.setFolderName("下载", for: 2)
        let dimmedDisplay = state.display(for: layout.keys[1])
        state.setButtonVisualDimmingEnabled(false, for: 2)
        let brightDisplay = state.display(for: layout.keys[1])
        let renderer = H200ButtonIconRenderer()

        let dimmedPNG = try renderer.pngData(for: dimmedDisplay)
        let brightPNG = try renderer.pngData(for: brightDisplay)
        let dimmedImage = try #require(NSBitmapImageRep(data: dimmedPNG))
        let brightImage = try #require(NSBitmapImageRep(data: brightPNG))
        let dimmedColor = try #require(dimmedImage.colorAt(x: 50, y: 50)?.usingColorSpace(.deviceRGB))
        let brightColor = try #require(brightImage.colorAt(x: 50, y: 50)?.usingColorSpace(.deviceRGB))

        let dimmedLuma = dimmedColor.redComponent + dimmedColor.greenComponent + dimmedColor.blueComponent
        let brightLuma = brightColor.redComponent + brightColor.greenComponent + brightColor.blueComponent
        #expect(brightDisplay.renderIdentity != dimmedDisplay.renderIdentity)
        #expect(brightLuma > dimmedLuma)
    }

    @Test func iconRendererUsesSMBBackgroundAndCenteredName() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.connectSMBServer, to: 2)
        state.setSMBServerAddress("server/share", for: 2)
        state.setSMBServerName("NAS", for: 2)
        let display = state.display(for: layout.keys[1])

        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let color = try #require(image.colorAt(x: 50, y: 50)?.usingColorSpace(.deviceRGB))

        #expect(display.title == "NAS")
        #expect(display.subtitle == "server/share")
        #expect(display.smbServerButtonContent?.displayName == "NAS")
        #expect(color.redComponent + color.greenComponent + color.blueComponent > 0.12)
        #expect(color.alphaComponent > 0.999)
    }

    @Test func iconRendererUsesMihoyoDefaultBackgrounds() throws {
        let layout = DeckGridLayout.h200Prototype
        let cases: [(DeckKeyFunction, MihoyoGame, Int, Int, Int, Int, MihoyoGameMetricColor)] = [
            (.genshinStatus, .genshin, 119, 200, 4, 4, .green),
            (.starRailStatus, .starRail, 240, 240, 500, 500, .red),
            (.zenlessZoneStatus, .zenlessZoneZero, 320, 240, 400, 400, .red),
        ]

        for (function, game, currentStamina, maxStamina, dailyCurrent, dailyMax, staminaColor) in cases {
            let status = Self.mihoyoStatus(
                game: game,
                currentStamina: currentStamina,
                maxStamina: maxStamina,
                dailyCurrent: dailyCurrent,
                dailyMax: dailyMax
            )
            var state = DeckGridInteractionState(layout: layout)
            state.assign(function, to: 4)
            state.setMihoyoGameLastResult(.success(status), for: 4)
            let display = state.display(for: layout.keys[3])

            let png = try H200ButtonIconRenderer().pngData(for: display)
            let image = try #require(NSBitmapImageRep(data: png))
            let color = try #require(image.colorAt(x: 12, y: 12)?.usingColorSpace(.deviceRGB))

            #expect(display.mihoyoGame == game)
            #expect(display.mihoyoGameButtonContent?.staminaValue == "\(currentStamina)/\(maxStamina)")
            #expect(display.mihoyoGameButtonContent?.staminaColor == staminaColor)
            #expect(display.mihoyoGameButtonContent?.dailyValue == "\(dailyCurrent)/\(dailyMax)")
            #expect(display.mihoyoGameButtonContent?.dailyColor == .green)
            #expect(color.redComponent + color.greenComponent + color.blueComponent > 0.12)
            #expect(color.alphaComponent > 0.999)
        }
    }

    @Test func iconRendererDoesNotTintSelectedDisplay() throws {
        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let selectedDisplay = state.display(for: layout.keys[0])
        state.select(keyID: 2)
        let unselectedDisplay = state.display(for: layout.keys[0])
        let renderer = H200ButtonIconRenderer()

        #expect(selectedDisplay.isSelected)
        #expect(!unselectedDisplay.isSelected)
        #expect(try renderer.pngData(for: selectedDisplay) == renderer.pngData(for: unselectedDisplay))
    }

    @Test func chunkedPacketsUseTheObservedH200FrameFormat() {
        let payload = Data(repeating: 0xab, count: H200PacketBuilder.firstChunkDataSize + 2)

        let packets = H200PacketBuilder.buildChunkedPackets(command: H200Command.outSetButtons, payload: payload)

        #expect(packets.count == 2)
        #expect(packets.allSatisfy { $0.count == H200PacketBuilder.packetSize })
        #expect(Array(packets[0].prefix(4)) == [0x7c, 0x7c, 0x00, 0x01])
        #expect(packets[0][4] == UInt8(payload.count & 0xff))
        #expect(packets[0][5] == UInt8((payload.count >> 8) & 0xff))
        #expect(packets[1][0] == 0xab)
        #expect(packets[1][1] == 0xab)
        #expect(packets[1][2] == 0x00)
    }

    @Test func startupPacketsSetButtonsThenSmallWindowBackgroundMode() {
        let package = H200ButtonPackage(
            payload: Data(repeating: 0xab, count: H200PacketBuilder.firstChunkDataSize + 2),
            manifestData: Data(),
            displayCount: 14
        )

        let packets = H200StartupPacketBuilder.buildStartupPackets(package: package)
        let smallWindowPacket = packets.last!
        let smallWindowLength = Self.payloadLength(in: smallWindowPacket)
        let smallWindowPayload = smallWindowPacket.subdata(in: H200PacketBuilder.headerSize..<(H200PacketBuilder.headerSize + smallWindowLength))

        #expect(packets.count == 3)
        #expect(Array(packets[0].prefix(4)) == [0x7c, 0x7c, 0x00, 0x01])
        #expect(Array(smallWindowPacket.prefix(4)) == [0x7c, 0x7c, 0x00, 0x06])
        #expect(smallWindowPayload == H200SmallWindowDataPacketBuilder.backgroundModePayload)
        #expect(String(data: smallWindowPayload, encoding: .utf8) == "2|0|0|00:00:00|0|24H|")
    }

    @Test func smallWindowDataPacketsUseSelectedModePayload() throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(
            timeZone: .current,
            year: 2026,
            month: 6,
            day: 18,
            hour: 12,
            minute: 34,
            second: 56
        )))

        let clockPayload = H200SmallWindowDataPacketBuilder.payload(mode: .dial, date: date)
        let statsPayload = H200SmallWindowDataPacketBuilder.payload(
            mode: .stats,
            date: date,
            systemStats: H200SystemStats(cpuPercent: 37, memoryPercent: 62, gpuPercent: 18)
        )

        #expect(String(data: clockPayload, encoding: .utf8) == "1|0|0|12:34:56|0|24H|")
        #expect(String(data: statsPayload, encoding: .utf8) == "0|37|62|12:34:56|18|24H|")
    }

    @Test func systemStatsPayloadClampsPercentValues() throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(
            timeZone: .current,
            year: 2026,
            month: 6,
            day: 18,
            hour: 12,
            minute: 34,
            second: 56
        )))

        let payload = H200SmallWindowDataPacketBuilder.payload(
            mode: .stats,
            date: date,
            systemStats: H200SystemStats(cpuPercent: -1, memoryPercent: 101, gpuPercent: 42)
        )

        #expect(String(data: payload, encoding: .utf8) == "0|0|100|12:34:56|42|24H|")
    }

    @Test func partialUpdatePacketsUsePartialUpdateCommand() {
        let package = H200ButtonPackage(
            payload: Data(repeating: 0xab, count: H200PacketBuilder.firstChunkDataSize + 2),
            manifestData: Data(),
            displayCount: 1
        )

        let packets = H200PartialUpdatePacketBuilder.buildPartialUpdatePackets(package: package)

        #expect(packets.count == 2)
        #expect(Array(packets[0].prefix(4)) == [0x7c, 0x7c, 0x00, 0x0d])
    }

    @Test func partialUpdateCanAppendSmallWindowModePacket() {
        let package = H200ButtonPackage(
            payload: Data(repeating: 0xab, count: H200PacketBuilder.firstChunkDataSize + 2),
            manifestData: Data(),
            displayCount: 1
        )

        let packets = H200PartialUpdatePacketBuilder.buildPartialUpdatePackets(
            package: package,
            smallWindowMode: .stats,
            systemStats: H200SystemStats(cpuPercent: 37, memoryPercent: 62, gpuPercent: 18)
        )
        let smallWindowPacket = packets.last!
        let smallWindowLength = Self.payloadLength(in: smallWindowPacket)
        let smallWindowPayload = smallWindowPacket.subdata(in: H200PacketBuilder.headerSize..<(H200PacketBuilder.headerSize + smallWindowLength))
        let smallWindowPayloadText = String(data: smallWindowPayload, encoding: .utf8)

        #expect(packets.count == 3)
        #expect(Array(packets[0].prefix(4)) == [0x7c, 0x7c, 0x00, 0x0d])
        #expect(Array(smallWindowPacket.prefix(4)) == [0x7c, 0x7c, 0x00, 0x06])
        #expect(smallWindowPayloadText?.hasPrefix("0|37|62|") == true)
        #expect(smallWindowPayloadText?.hasSuffix("|18|24H|") == true)
    }

    @MainActor
    @Test func partialButtonPackageManifestContainsOnlyRequestedDisplay() throws {
        let layout = DeckGridLayout.h200Prototype
        let state = DeckGridInteractionState(layout: layout)
        let display = state.display(for: layout.keys[6])
        let builder = H200ButtonPackageBuilder(renderer: FakeH200ButtonIconRenderer())

        let package = try builder.buildPackage(displays: [display])
        let manifest = try JSONSerialization.jsonObject(with: package.manifestData) as? [String: Any] ?? [:]
        let entry = manifest["1_1"] as? [String: Any]
        let viewParam = (entry?["ViewParam"] as? [[String: Any]])?.first

        #expect(package.displayCount == 1)
        #expect(manifest.count == 1)
        #expect(viewParam?["Icon"] as? String == "Images/key_7.png")
    }

    @Test func brightnessPacketUsesObservedSimpleFrame() {
        let packet = H200BrightnessPacketBuilder.packet(percent: 140)
        let payloadLength = Self.payloadLength(in: packet)
        let payload = packet.subdata(in: H200PacketBuilder.headerSize..<(H200PacketBuilder.headerSize + payloadLength))

        #expect(packet.count == H200PacketBuilder.packetSize)
        #expect(Array(packet.prefix(4)) == [0x7c, 0x7c, 0x00, 0x0a])
        #expect(String(data: payload, encoding: .utf8) == "100")
    }

    @Test func inputReportParserRecognizesButtonPressReports() {
        let report = Self.inputReport(state: 0x01, index: 13, type: 0x01, action: 0x01)

        let event = H200InputReportParser.parse(report)

        #expect(event == H200InputEvent(state: 0x01, index: 13, type: .button, action: .press))
        #expect(H200DeckInputMapper.keyID(for: event!, layout: .h200Prototype) == 14)
    }

    @Test func inputReportParserIgnoresUnknownReportsAndMapsRelease() {
        var wrongCommand = Self.inputReport(state: 0x01, index: 0, type: 0x01, action: 0x01)
        wrongCommand[3] = 0x02
        let release = Self.inputReport(state: 0x00, index: 0, type: 0x01, action: 0x00)

        let releaseEvent = H200InputReportParser.parse(release)

        #expect(H200InputReportParser.parse(wrongCommand) == nil)
        #expect(releaseEvent == H200InputEvent(state: 0x00, index: 0, type: .button, action: .release))
        #expect(H200DeckInputMapper.keyID(for: releaseEvent!, layout: .h200Prototype) == 1)
    }

    @MainActor
    @Test func smbConnectorFallsBackToWorkspaceWhenNetFSReturnsPermissionError() {
        let mounter = FakeNetFSMounter(status: Int(EPERM))
        let opener = FakeSMBURLOpener()
        let connector = SMBServerConnector(netFSMounter: mounter, urlOpener: opener)

        let didConnect = connector.connect(to: "smb://ibobby-nas.local")

        #expect(didConnect)
        #expect(mounter.mountedURLs.map { $0.absoluteString } == ["smb://ibobby-nas.local"])
        #expect(opener.openedURLs.map { $0.absoluteString } == ["smb://ibobby-nas.local"])
    }

    @MainActor
    @Test func smbConnectorFallsBackToWorkspaceWhenAsyncNetFSCompletionReturnsPermissionError() {
        let mounter = FakeNetFSMounter(status: 0, completionStatus: Int(EPERM))
        let opener = FakeSMBURLOpener()
        let connector = SMBServerConnector(netFSMounter: mounter, urlOpener: opener)

        let didConnect = connector.connect(to: "smb://ibobby-nas.local")
        mounter.completePendingMount()

        #expect(didConnect)
        #expect(mounter.mountedURLs.map { $0.absoluteString } == ["smb://ibobby-nas.local"])
        #expect(opener.openedURLs.map { $0.absoluteString } == ["smb://ibobby-nas.local"])
    }

    @MainActor
    @Test func smbConnectorDoesNotFallbackForOtherNetFSErrors() {
        let mounter = FakeNetFSMounter(status: Int(ENOENT))
        let opener = FakeSMBURLOpener()
        let connector = SMBServerConnector(netFSMounter: mounter, urlOpener: opener)

        let didConnect = connector.connect(to: "ibobby-nas.local")

        #expect(!didConnect)
        #expect(mounter.mountedURLs.map { $0.absoluteString } == ["smb://ibobby-nas.local"])
        #expect(opener.openedURLs.isEmpty)
    }

    @MainActor
    @Test func smbConnectorRejectsUserinfoBeforeMountAndLogFormatterRedactsIt() throws {
        let mounter = FakeNetFSMounter(status: 0)
        let opener = FakeSMBURLOpener()
        let connector = SMBServerConnector(netFSMounter: mounter, urlOpener: opener)
        let credentialURL = try #require(URL(string: "smb://alice:secret@nas.local/media?token=hidden"))

        let didConnect = connector.connect(to: credentialURL.absoluteString)
        let logDescription = SMBServerLogFormatter.redactedDescription(for: credentialURL)

        #expect(!didConnect)
        #expect(mounter.mountedURLs.isEmpty)
        #expect(opener.openedURLs.isEmpty)
        #expect(logDescription == "smb://nas.local/media")
        #expect(!logDescription.contains("alice"))
        #expect(!logDescription.contains("secret"))
        #expect(!logDescription.contains("hidden"))
    }

    @MainActor
    @Test func smbConnectorRejectsEncodedUserinfoAndLogFormatterDoesNotExposeIt() throws {
        let mounter = FakeNetFSMounter(status: 0)
        let opener = FakeSMBURLOpener()
        let connector = SMBServerConnector(netFSMounter: mounter, urlOpener: opener)
        let credentialURL = try #require(URL(string: "smb://alice%3Asecret%40nas.local/media"))

        let didConnect = connector.connect(to: credentialURL.absoluteString)
        let logDescription = SMBServerLogFormatter.redactedDescription(for: credentialURL)

        #expect(!didConnect)
        #expect(mounter.mountedURLs.isEmpty)
        #expect(opener.openedURLs.isEmpty)
        #expect(logDescription == "smb://<invalid>")
        #expect(!logDescription.localizedCaseInsensitiveContains("alice"))
        #expect(!logDescription.localizedCaseInsensitiveContains("secret"))
        #expect(!logDescription.contains("%3A"))
        #expect(!logDescription.contains("%40"))

        let doubleEncodedURL = try #require(URL(string: "smb://alice%253Asecret%2540nas.local/media"))
        let doubleEncodedLogDescription = SMBServerLogFormatter.redactedDescription(for: doubleEncodedURL)
        #expect(doubleEncodedLogDescription == "smb://<invalid>")
    }

    @Test func zzzStatusUsesVitalityAndDoesNotClampOverCapEnergy() {
        let role = Self.mihoyoRole(game: .zenlessZoneZero)
        let status = MihoyoGameStatusMapper.dailyStatus(
            for: .zenlessZoneZero,
            role: role,
            data: [
                "energy": [
                    "progress": [
                        "current": 320,
                        "max": 240,
                    ],
                    "restore": 0,
                ],
                "vitality": [
                    "current": 400,
                    "max": 400,
                ],
                "bounty_commission": [
                    "num": 2,
                    "total": 4,
                ],
            ],
            source: .record
        )

        #expect(status.staminaName == "电量")
        #expect(status.currentStamina == 320)
        #expect(status.maxStamina == 240)
        #expect(status.staminaValueText == "320/240")
        #expect(status.dailyName == "活跃度")
        #expect(status.dailyCurrent == 400)
        #expect(status.dailyMax == 400)
        #expect(status.dailyDone == true)
        #expect(status.buttonTitle == "电量 320/240")
        #expect(status.buttonSubtitle == "每日活跃度 400/400")
        #expect(status.buttonContent == MihoyoGameButtonContent(
            game: .zenlessZoneZero,
            staminaLabel: "电量",
            staminaValue: "320/240",
            staminaColor: .red,
            dailyLabel: "每日活跃度",
            dailyValue: "400/400",
            dailyColor: .green
        ))
    }

    @Test func mihoyoStaminaDisplayColorUsesCapacityThresholds() {
        for game in MihoyoGame.allCases {
            #expect(Self.mihoyoStatus(
                game: game,
                currentStamina: 79,
                maxStamina: 100
            ).buttonContent.staminaColor == .green)
            #expect(Self.mihoyoStatus(
                game: game,
                currentStamina: 80,
                maxStamina: 100
            ).buttonContent.staminaColor == .yellow)
            #expect(Self.mihoyoStatus(
                game: game,
                currentStamina: 99,
                maxStamina: 100
            ).buttonContent.staminaColor == .yellow)
            #expect(Self.mihoyoStatus(
                game: game,
                currentStamina: 100,
                maxStamina: 100
            ).buttonContent.staminaColor == .red)
            #expect(Self.mihoyoStatus(
                game: game,
                currentStamina: 120,
                maxStamina: 100
            ).buttonContent.staminaColor == .red)
        }
    }

    @Test func mihoyoDailyDisplayColorUsesGameSpecificRules() {
        #expect(Self.mihoyoStatus(
            game: .genshin,
            dailyCurrent: 0,
            dailyMax: 4
        ).buttonContent.dailyColor == .red)
        #expect(Self.mihoyoStatus(
            game: .genshin,
            dailyCurrent: 2,
            dailyMax: 4
        ).buttonContent.dailyColor == .yellow)
        #expect(Self.mihoyoStatus(
            game: .genshin,
            dailyCurrent: 4,
            dailyMax: 4
        ).buttonContent.dailyColor == .green)

        #expect(Self.mihoyoStatus(
            game: .starRail,
            dailyCurrent: 100,
            dailyMax: 500
        ).buttonContent.dailyColor == .red)
        #expect(Self.mihoyoStatus(
            game: .starRail,
            dailyCurrent: 101,
            dailyMax: 500
        ).buttonContent.dailyColor == .yellow)
        #expect(Self.mihoyoStatus(
            game: .starRail,
            dailyCurrent: 200,
            dailyMax: 500
        ).buttonContent.dailyColor == .yellow)
        #expect(Self.mihoyoStatus(
            game: .starRail,
            dailyCurrent: 500,
            dailyMax: 500
        ).buttonContent.dailyColor == .green)

        #expect(Self.mihoyoStatus(
            game: .zenlessZoneZero,
            dailyCurrent: 99,
            dailyMax: 400
        ).buttonContent.dailyColor == .red)
        #expect(Self.mihoyoStatus(
            game: .zenlessZoneZero,
            dailyCurrent: 100,
            dailyMax: 400
        ).buttonContent.dailyColor == .red)
        #expect(Self.mihoyoStatus(
            game: .zenlessZoneZero,
            dailyCurrent: 101,
            dailyMax: 400
        ).buttonContent.dailyColor == .yellow)
        #expect(Self.mihoyoStatus(
            game: .zenlessZoneZero,
            dailyCurrent: 200,
            dailyMax: 400
        ).buttonContent.dailyColor == .yellow)
        #expect(Self.mihoyoStatus(
            game: .zenlessZoneZero,
            dailyCurrent: 400,
            dailyMax: 400
        ).buttonContent.dailyColor == .green)
    }

    @Test func mihoyoJSONParsesNumericRetcodeWithoutTreatingItAsBool() throws {
        let rawData = try #require(
            """
            {"retcode":0,"data":{"code":200},"success":false}
            """.data(using: .utf8)
        )
        let payload = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        let data = try #require(payload["data"] as? [String: Any])

        #expect(MihoyoJSON.int(payload["retcode"]) == 0)
        #expect(MihoyoJSON.int(data["code"]) == 200)
        #expect(MihoyoJSON.int(NSNumber(value: 0)) == 0)
        #expect(MihoyoJSON.int(payload["success"]) == nil)
        #expect(MihoyoJSON.int(NSNumber(value: false)) == nil)
    }

    @Test func gameFunctionDisplaysLatestStatusAndErrorStates() {
        let layout = DeckGridLayout.h200Prototype
        let status = Self.mihoyoStatus(
            game: .zenlessZoneZero,
            currentStamina: 320,
            maxStamina: 240,
            dailyCurrent: 400,
            dailyMax: 400
        )
        var state = DeckGridInteractionState(layout: layout)

        state.assign(.zenlessZoneStatus, to: 5)
        var display = state.display(for: layout.keys[4])

        #expect(display.title == "绝区零")
        #expect(display.subtitle == "未查询")
        #expect(display.mihoyoGame == .zenlessZoneZero)
        #expect(display.mihoyoGameButtonContent == nil)

        state.setMihoyoGameLastResult(.success(status), for: 5)
        display = state.display(for: layout.keys[4])

        #expect(display.title == "电量 320/240")
        #expect(display.subtitle == "每日活跃度 400/400")
        #expect(display.mihoyoGame == .zenlessZoneZero)
        #expect(display.mihoyoGameButtonContent == MihoyoGameButtonContent(
            game: .zenlessZoneZero,
            staminaLabel: "电量",
            staminaValue: "320/240",
            staminaColor: .red,
            dailyLabel: "每日活跃度",
            dailyValue: "400/400",
            dailyColor: .green
        ))

        state.setMihoyoGameLastResult(.loginExpired("登录已失效"), for: 5)
        display = state.display(for: layout.keys[4])

        #expect(display.title == "绝区零")
        #expect(display.subtitle == "需重登")
    }

    @Test func gameRuntimeSuccessSnapshotPersistsWithDeckConfiguration() throws {
        let (defaults, cleanupTestDefaults) = try makeIsolatedTestDefaults()
        defer { cleanupTestDefaults() }

        let layout = DeckGridLayout.h200Prototype
        let store = UserDefaultsDeckConfigurationStore(defaults: defaults, storageKey: "deckConfiguration")
        var state = DeckGridInteractionState(layout: layout)
        state.assign(.genshinStatus, to: 3)
        state.setMihoyoGameRefreshIntervalMinutes(45, for: 3)
        state.setMihoyoGameLastResult(.success(Self.mihoyoStatus(game: .genshin)), for: 3)

        store.saveInteractionState(state, for: layout)

        let restored = try #require(store.loadInteractionState(for: layout))
        #expect(restored.configuration(for: 3)?.function == .genshinStatus)
        #expect(restored.configuration(for: 3)?.mihoyoGame.refreshIntervalMinutes == 45)
        #expect(restored.configuration(for: 3)?.mihoyoGame.lastResult != nil)
    }

    @MainActor
    @Test func assigningGameFunctionUsesSharedStoredLoginSession() async throws {
        let session = Self.mihoyoSession()
        let status = Self.mihoyoStatus(game: .genshin, currentStamina: 180, maxStamina: 200)
        let mihoyoService = FakeMihoyoGameService(fetchResults: [.success(status)])
        let sessionStore = FakeMihoyoSessionStore(loadedSession: session)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.genshinStatus)

        try await Self.waitUntil {
            syncer.partialDisplays.last?.first?.title == "树脂 180/200"
        }

        #expect(model.mihoyoLoginState == .loggedIn(accountID: session.accountID))
        #expect(mihoyoService.fetchRequests.map(\.game) == [.genshin])
        #expect(model.interactionState.configuration(for: 4)?.mihoyoGame.lastResult == .success(status))
        #expect(syncer.partialDisplays.last?.first?.subtitle == "每日委托 4/4")
    }

    @MainActor
    @Test func gameRefreshIntervalAutomaticallyRefetchesStatus() async throws {
        let session = Self.mihoyoSession()
        let firstStatus = Self.mihoyoStatus(game: .starRail, currentStamina: 94, maxStamina: 300, dailyCurrent: 200, dailyMax: 500)
        let secondStatus = Self.mihoyoStatus(game: .starRail, currentStamina: 120, maxStamina: 300, dailyCurrent: 500, dailyMax: 500)
        let mihoyoService = FakeMihoyoGameService(
            fetchResults: [.success(firstStatus), .success(secondStatus)],
            defaultFetchResult: .success(secondStatus)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.starRailStatus, to: 6)
        loadedState.setMihoyoGameRefreshIntervalMinutes(1, for: 6)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: FakeMihoyoSessionStore(loadedSession: session),
            mihoyoGameRefreshMinuteDuration: 0.01
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            mihoyoService.fetchRequests.count >= 2
                && model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .success(secondStatus)
        }

        #expect(Array(mihoyoService.fetchRequests.prefix(2).map(\.game)) == [.starRail, .starRail])
        #expect(model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .success(secondStatus))
        model.clearKeyFunction(keyID: 6)
        #expect(model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == nil)
    }

    @MainActor
    @Test func mihoyoGameTimerKeepsRemainingDelayAfterSwap() async throws {
        let session = Self.mihoyoSession()
        let firstStatus = Self.mihoyoStatus(game: .starRail, currentStamina: 94, maxStamina: 300, dailyCurrent: 200, dailyMax: 500)
        let secondStatus = Self.mihoyoStatus(game: .starRail, currentStamina: 120, maxStamina: 300, dailyCurrent: 500, dailyMax: 500)
        let mihoyoService = FakeMihoyoGameService(
            fetchResults: [.success(firstStatus), .success(secondStatus)],
            defaultFetchResult: .success(secondStatus)
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.starRailStatus, to: 6)
        loadedState.setMihoyoGameRefreshIntervalMinutes(1, for: 6)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: FakeMihoyoSessionStore(loadedSession: session),
            mihoyoGameRefreshMinuteDuration: 0.1
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            mihoyoService.fetchRequests.count == 1
                && model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .success(firstStatus)
        }
        try await Task.sleep(nanoseconds: 40_000_000)

        model.swapSquareKeyConfigurations(sourceKeyID: 6, targetKeyID: 5)
        try await Task.sleep(nanoseconds: 80_000_000)

        #expect(mihoyoService.fetchRequests.count >= 2)
        #expect(model.interactionState.configuration(for: 6)?.function != .starRailStatus)
        #expect(model.interactionState.configuration(for: 5)?.mihoyoGame.lastResult == .success(secondStatus))
    }

    @MainActor
    @Test func mihoyoGameRefreshIntervalSameClampedValueDoesNotPersist() {
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.genshinStatus, to: 4)
        loadedState.setMihoyoGameRefreshIntervalMinutes(1, for: 4)
        let store = FakeDeckConfigurationStore(loadedState: loadedState)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: store
        )

        model.selectKey(keyID: 4)
        model.setSelectedMihoyoGameRefreshIntervalMinutes(0)

        #expect(store.savedStates.isEmpty)
        #expect(model.interactionState.configuration(for: 4)?.mihoyoGame.refreshIntervalMinutes == 1)
    }

    @MainActor
    @Test func expiredGameQueryClearsSharedLoginAndMarksAllGameKeysExpired() async throws {
        let session = Self.mihoyoSession()
        let sessionStore = FakeMihoyoSessionStore(loadedSession: session)
        let mihoyoService = FakeMihoyoGameService(defaultFetchResult: .loginExpired("Cookie 已失效"))
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.genshinStatus, to: 1)
        loadedState.assign(.zenlessZoneStatus, to: 2)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            model.mihoyoLoginState == .expired("Cookie 已失效")
        }

        #expect(sessionStore.clearCount >= 1)
        #expect(model.interactionState.configuration(for: 1)?.mihoyoGame.lastResult == .loginExpired("Cookie 已失效"))
        #expect(model.interactionState.configuration(for: 2)?.mihoyoGame.lastResult == .loginExpired("Cookie 已失效"))
    }

    @MainActor
    @Test func gameLoginRequiredStopsRefreshesUntilQRCodeLoginSucceeds() async throws {
        let oldSession = Self.mihoyoSession(accountID: "100001")
        let newSession = Self.mihoyoSession(accountID: "100002")
        let qrSession = MihoyoQRLoginSession(ticket: "ticket", url: "https://example.com/login", deviceID: "device")
        let status = Self.mihoyoStatus(game: .genshin, currentStamina: 180, maxStamina: 200)
        let sessionStore = FakeMihoyoSessionStore(loadedSession: oldSession)
        let mihoyoService = FakeMihoyoGameService(
            createdQRCode: qrSession,
            qrResults: [.confirmed(newSession)],
            fetchResultsByAccountID: [
                oldSession.accountID: .loginRequired,
                newSession.accountID: .success(status),
            ]
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.genshinStatus, to: 4)
        loadedState.setMihoyoGameRefreshIntervalMinutes(1, for: 4)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore,
            mihoyoLoginPollNanoseconds: 1_000_000,
            mihoyoGameRefreshMinuteDuration: 0.01
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            model.mihoyoLoginState == .notLoggedIn
                && model.interactionState.configuration(for: 4)?.mihoyoGame.lastResult == .loginRequired
        }
        let pausedRequestCount = mihoyoService.fetchRequests.count
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(mihoyoService.fetchRequests.count == pausedRequestCount)

        model.beginMihoyoQRCodeLogin()

        try await Self.waitUntil {
            model.mihoyoLoginState == .loggedIn(accountID: newSession.accountID)
                && model.interactionState.configuration(for: 4)?.mihoyoGame.lastResult == .success(status)
        }

        #expect(sessionStore.clearCount >= 2)
        #expect(sessionStore.savedSessions == [newSession])
        #expect(mihoyoService.fetchRequests.contains {
            $0.session == oldSession && $0.game == .genshin
        })
        #expect(mihoyoService.fetchRequests.contains {
            $0.session == newSession && $0.game == .genshin
        })
    }

    @MainActor
    @Test func gameNetworkErrorKeepsRefreshTimerAndLoginSession() async throws {
        let session = Self.mihoyoSession()
        let sessionStore = FakeMihoyoSessionStore(loadedSession: session)
        let mihoyoService = FakeMihoyoGameService(defaultFetchResult: .networkError("网络未连接"))
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.starRailStatus, to: 6)
        loadedState.setMihoyoGameRefreshIntervalMinutes(1, for: 6)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore,
            mihoyoGameRefreshMinuteDuration: 0.01
        )

        model.checkOnLaunch()

        try await Self.waitUntil {
            mihoyoService.fetchRequests.count >= 2
                && model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .networkError("网络未连接")
        }

        #expect(model.mihoyoLoginState == .loggedIn(accountID: session.accountID))
        #expect(sessionStore.clearCount == 0)
        #expect(mihoyoService.fetchRequests.prefix(2).allSatisfy {
            $0.session == session && $0.game == .starRail
        })
    }

    @MainActor
    @Test func qrLoginStoresSharedSessionAndRefreshesConfiguredGameKeys() async throws {
        let session = Self.mihoyoSession(accountID: "100002")
        let qrSession = MihoyoQRLoginSession(ticket: "ticket", url: "https://example.com/login", deviceID: "device")
        let status = Self.mihoyoStatus(game: .starRail, currentStamina: 94, maxStamina: 300, dailyCurrent: 500, dailyMax: 500)
        let mihoyoService = FakeMihoyoGameService(
            createdQRCode: qrSession,
            qrResults: [.scanned, .confirmed(session)],
            fetchResults: [.success(status)]
        )
        let sessionStore = FakeMihoyoSessionStore()
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.starRailStatus, to: 6)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore,
            mihoyoLoginPollNanoseconds: 1_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.beginMihoyoQRCodeLogin()

        try await Self.waitUntil {
            model.mihoyoLoginState == .loggedIn(accountID: session.accountID)
                && model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .success(status)
        }

        #expect(sessionStore.savedSessions == [session])
        #expect(sessionStore.clearCount == 1)
        #expect(mihoyoService.queryRequests == [qrSession, qrSession])
        #expect(mihoyoService.fetchRequests.map(\.game) == [.starRail])
    }

    @MainActor
    @Test func qrLoginIgnoresStaleGameFetchFromPreviousSession() async throws {
        let oldSession = Self.mihoyoSession(accountID: "100001")
        let newSession = Self.mihoyoSession(accountID: "100002")
        let qrSession = MihoyoQRLoginSession(ticket: "ticket", url: "https://example.com/login", deviceID: "device")
        let status = Self.mihoyoStatus(game: .starRail, currentStamina: 120, maxStamina: 300, dailyCurrent: 500, dailyMax: 500)
        let mihoyoService = FakeMihoyoGameService(
            createdQRCode: qrSession,
            qrResults: [.confirmed(newSession)],
            fetchResultsByAccountID: [
                oldSession.accountID: .loginExpired("旧会话已失效"),
                newSession.accountID: .success(status),
            ],
            fetchDelayNanoseconds: 80_000_000
        )
        let sessionStore = FakeMihoyoSessionStore(loadedSession: oldSession)
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.starRailStatus, to: 6)
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore,
            mihoyoLoginPollNanoseconds: 1_000_000
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 6)
        model.refreshSelectedMihoyoGameStatus()
        try await Self.waitUntil {
            mihoyoService.fetchRequests.count == 1
        }
        model.beginMihoyoQRCodeLogin()

        try await Self.waitUntil {
            model.mihoyoLoginState == .loggedIn(accountID: newSession.accountID)
                && model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .success(status)
        }
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(model.mihoyoLoginState == .loggedIn(accountID: newSession.accountID))
        #expect(model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .success(status))
        #expect(sessionStore.savedSessions == [newSession])
        #expect(mihoyoService.fetchRequests.first?.session == oldSession)
        #expect(mihoyoService.fetchRequests.contains { $0.session == newSession })
    }

    @MainActor
    @Test func qrLoginReportsFailureWhenSessionCannotBeSavedSecurely() async throws {
        let session = Self.mihoyoSession(accountID: "100002")
        let qrSession = MihoyoQRLoginSession(ticket: "ticket", url: "https://example.com/login", deviceID: "device")
        let sessionStore = FakeMihoyoSessionStore(saveSucceeds: false)
        let mihoyoService = FakeMihoyoGameService(
            createdQRCode: qrSession,
            qrResults: [.confirmed(session)]
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.starRailStatus, to: 6)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.notConnected]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: sessionStore,
            mihoyoLoginPollNanoseconds: 1_000_000
        )

        model.beginMihoyoQRCodeLogin()

        try await Self.waitUntil {
            if case let .failed(message) = model.mihoyoLoginState {
                return message.contains("Keychain")
            }
            return false
        }
        #expect(sessionStore.savedSessions.isEmpty)
        #expect(model.interactionState.configuration(for: 6)?.mihoyoGame.lastResult == .loginRequired)
    }

    @MainActor
    @Test func staleGameFetchIsIgnoredAfterKeySwitchesGame() async throws {
        let session = Self.mihoyoSession()
        let genshinStatus = Self.mihoyoStatus(game: .genshin, currentStamina: 160, maxStamina: 200)
        let starRailStatus = Self.mihoyoStatus(game: .starRail, currentStamina: 240, maxStamina: 300)
        let mihoyoService = FakeMihoyoGameService(
            fetchResults: [
                .success(genshinStatus),
                .success(starRailStatus),
            ],
            fetchDelayNanoseconds: 80_000_000
        )
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(),
            mihoyoGameService: mihoyoService,
            mihoyoSessionStore: FakeMihoyoSessionStore(loadedSession: session)
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            syncer.sentDisplays.count == 1 && model.syncSummary != nil
        }
        model.selectKey(keyID: 4)
        model.assignSelectedFunction(.genshinStatus)
        try await Self.waitUntil {
            mihoyoService.fetchRequests.count == 1
        }
        model.assignSelectedFunction(.starRailStatus)

        try await Self.waitUntil {
            model.interactionState.configuration(for: 4)?.mihoyoGame.lastResult == .success(starRailStatus)
        }
        try await Task.sleep(nanoseconds: 120_000_000)

        #expect(model.interactionState.mihoyoGame(for: 4) == .starRail)
        #expect(model.interactionState.configuration(for: 4)?.mihoyoGame.lastResult == .success(starRailStatus))
        #expect(mihoyoService.fetchRequests.map(\.game) == [.genshin, .starRail])
    }

    private static func protocolInterfaceIdentity() -> H200DeviceIdentity {
        H200DeviceIdentity(
            vendorID: H200DeviceTarget.vendorID,
            productID: H200DeviceTarget.productID,
            locationID: 0x01124300,
            primaryUsagePage: H200DeviceTarget.primaryUsagePage,
            primaryUsage: H200DeviceTarget.primaryUsage,
            maxInputReportSize: H200DeviceTarget.reportSize,
            maxOutputReportSize: H200DeviceTarget.reportSize,
            serialNumber: "70973ca7355917c7",
            manufacturer: "rockchip",
            product: ""
        )
    }

    private static func exclusiveAccessReturnCode() -> HIDReturnCode {
        HIDReturnCode(rawValue: Int32(bitPattern: 0xe00002c5))
    }

    private static func payloadLength(in packet: Data) -> Int {
        Int(packet[4])
            | (Int(packet[5]) << 8)
            | (Int(packet[6]) << 16)
            | (Int(packet[7]) << 24)
    }

    private static func expectBlackButtonBackground(for display: DeckKeyDisplay) throws {
        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let samplePoints = [
            (x: 1, y: 1),
            (x: display.devicePixelSize.width / 12, y: display.devicePixelSize.height / 2),
            (x: display.devicePixelSize.width / 2, y: display.devicePixelSize.height / 12),
        ]

        for point in samplePoints {
            let color = try #require(image.colorAt(x: point.x, y: point.y)?.usingColorSpace(.deviceRGB))

            #expect(color.redComponent < 0.001)
            #expect(color.greenComponent < 0.001)
            #expect(color.blueComponent < 0.001)
            #expect(color.alphaComponent > 0.999)
        }
    }

    private static func bitmapContainsPixel(
        in image: NSBitmapImageRep,
        xRange: Range<Int>,
        yRange: Range<Int>,
        matching predicate: (NSColor) -> Bool
    ) -> Bool {
        for x in xRange where x >= 0 && x < image.pixelsWide {
            for y in yRange where y >= 0 && y < image.pixelsHigh {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if predicate(color) {
                    return true
                }
            }
        }

        return false
    }

    /// 圆点节奏三态色的绝对锚定：偏快=红、偏慢=蓝、持平=绿。
    /// 阈值按真实渲染的纯填充值留出余量：红 (0.93,0.34,0.28)、蓝 (0.19,0.61,0.97)、绿 (0.24,0.76,0.44)；
    /// 旧“跟随位置渐变填充”的圆点在中间位置会因通道不足而失败，可检测回归。
    private static func matchesUsagePaceTriState(_ color: NSColor, sign: Double) -> Bool {
        if sign > 0 {
            return color.redComponent > 0.85 && color.greenComponent < 0.45 && color.blueComponent < 0.40
        }
        if sign < 0 {
            return color.blueComponent > 0.90 && color.redComponent < 0.35 && color.greenComponent < 0.70
        }
        return color.greenComponent > 0.70 && color.redComponent < 0.35 && color.blueComponent < 0.55
    }

    private static func brightPixelBounds(in image: NSBitmapImageRep) -> NSRect? {
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min

        for x in 0..<image.pixelsWide {
            for y in 0..<image.pixelsHigh {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      color.alphaComponent > 0.8,
                      color.redComponent > 0.72,
                      color.greenComponent > 0.72,
                      color.blueComponent > 0.72
                else {
                    continue
                }

                minX = Swift.min(minX, x)
                minY = Swift.min(minY, y)
                maxX = Swift.max(maxX, x)
                maxY = Swift.max(maxY, y)
            }
        }

        guard minX <= maxX, minY <= maxY else {
            return nil
        }

        return NSRect(
            x: minX,
            y: minY,
            width: maxX - minX + 1,
            height: maxY - minY + 1
        )
    }

    @Test func codexUsageFetcherUsesAuthTokensAndParsesPrimaryWindow() async throws {
        let usageURL = try #require(URL(string: "https://chatgpt.com/backend-api/wham/usage"))
        let responseData = try JSONSerialization.data(withJSONObject: [
            "rate_limit": [
                "primary_window": [
                    "used_percent": 21.6,
                    "reset_after_seconds": 183_845,
                    "reset_at": 1_800_000_000,
                    "limit_window_seconds": 604_800,
                ],
                "secondary_window": NSNull(),
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: WebPageMetadataURLProtocol.Stub(
                statusCode: 200,
                mimeType: "application/json",
                data: responseData
            ),
        ])
        defer {
            WebPageMetadataURLProtocol.setStubs([:])
        }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let authData = try JSONSerialization.data(withJSONObject: [
            "auth_mode": "chatgpt",
            "tokens": [
                "access_token": "access-token",
                "account_id": "account-id",
            ],
        ])
        let fetcher = CodexUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            authFileLoader: FakeCodexAuthFileLoader(result: .success(authData))
        )

        let result = await fetcher.fetchUsage(configuration: DeckKeyCodexUsageConfiguration(
            authFilePath: "/tmp/auth.json",
            bookmarkData: Data("bookmark".utf8)
        ))

        #expect(result == .success(CodexUsageQuota(
            remainingPercent: 78,
            resetAfterSeconds: 183_845,
            resetAt: 1_800_000_000,
            limitWindowSeconds: 604_800,
            usedPercent: 21.6
        )))
        let request = try #require(WebPageMetadataURLProtocol.receivedRequests.last)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-token")
        #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "account-id")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "codex-cli")
    }

    @Test func zcodeUsageFetcherParsesBothCreditLimitWindowsInStableOrderAndUsesBareAuthorization() async throws {
        let usageURL = try #require(URL(string: "https://api.z.ai/api/monitor/usage/quota/limit"))
        let responseData = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "success": true,
            "data": [
                "limits": [
                    ["type": "OTHER", "unit": 6, "number": 1, "percentage": 99],
                    [
                        "type": "CREDIT_LIMIT",
                        "unit": 6,
                        "number": 1,
                        "percentage": 9,
                        "nextResetTime": 1_789_256_403_998,
                    ],
                    [
                        "type": "CREDIT_LIMIT",
                        "unit": 3,
                        "number": 5,
                        "percentage": 1,
                        "nextResetTime": 1_789_254_603_998,
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let configData = Data(#"{"provider":{"builtin:zai-coding-plan":{"options":{"apiKey":"secret-token","baseURL":"https://api.z.ai/api/anthropic"}}}}"#.utf8)
        let fetcher = ZcodeUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(configData)),
            now: { Date(timeIntervalSince1970: 1_789_252_803.998) }
        )
        let configuration = DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            zcodeConfigFilePath: "/tmp/config.json",
            zcodeBookmarkData: Data("bookmark".utf8)
        )

        #expect(await fetcher.fetchUsage(configuration: configuration) == .success(UsageQuotaSnapshot(quotas: [
            CodexUsageQuota(
                window: .fiveHours,
                remainingPercent: 99,
                resetAfterSeconds: 1_800,
                resetAt: 1_789_254_603,
                limitWindowSeconds: 18_000,
                usedPercent: 1
            ),
            CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: 91,
                resetAfterSeconds: 3_600,
                resetAt: 1_789_256_403,
                limitWindowSeconds: 604_800,
                usedPercent: 9
            ),
        ])))
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        guard case let .success(snapshot) = await fetcher.fetchUsage(configuration: configuration),
              let weeklyQuota = snapshot.quotas.first(where: { $0.window == .sevenDays })
        else {
            Issue.record("有效双窗口重置时间应解析为同一额度结果")
            return
        }
        #expect(snapshot.quotas.map(\.window) == [.fiveHours, .sevenDays])
        #expect(weeklyQuota.resetAtText(timeZone: utc) == "9/12 23:40")

        let afterResetFetcher = ZcodeUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(configData)),
            now: { Date(timeIntervalSince1970: 1_789_256_500) }
        )
        guard case let .success(expiredSnapshot) = await afterResetFetcher.fetchUsage(configuration: configuration),
              let expiredQuota = expiredSnapshot.quotas.first(where: { $0.window == .sevenDays })
        else {
            Issue.record("过期周重置时间仍应保留额度结果")
            return
        }
        #expect(expiredQuota.resetAfterSeconds == 0)
        let request = try #require(WebPageMetadataURLProtocol.receivedRequests.last)
        #expect(request.url == usageURL)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "secret-token")
        #expect(request.value(forHTTPHeaderField: "Authorization") != "Bearer secret-token")
    }

    @Test func antigravityUsageFetcherParsesGeminiDualBucketsInStableOrderAndSendsClientHeaders() async throws {
        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        let nowSeconds = 1_790_000_000.0
        let iso8601 = ISO8601DateFormatter()
        let fiveHourResetAt = nowSeconds + 3_600
        let weeklyResetAt = nowSeconds + 691_200
        let responseData = try JSONSerialization.data(withJSONObject: [
            "groups": [
                [
                    "buckets": [
                        [
                            "bucketId": "gemini-weekly",
                            "displayName": "Weekly Limit Remaining",
                            "remainingFraction": 0.993,
                            "resetTime": iso8601.string(from: Date(timeIntervalSince1970: weeklyResetAt)),
                        ],
                        [
                            "bucketId": "gemini-5h",
                            "displayName": "Five Hour Limit Remaining",
                            "remainingFraction": 0.977,
                            "resetTime": iso8601.string(from: Date(timeIntervalSince1970: fiveHourResetAt)),
                        ],
                    ],
                ],
                [
                    "buckets": [
                        [
                            "bucketId": "3p-weekly",
                            "remainingFraction": 0.99,
                            "resetTime": iso8601.string(from: Date(timeIntervalSince1970: weeklyResetAt)),
                        ],
                        [
                            "bucketId": "3p-5h",
                            "remainingFraction": 0.989,
                            "resetTime": iso8601.string(from: Date(timeIntervalSince1970: fiveHourResetAt)),
                        ],
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(AntigravityStoredToken(accessToken: "access-token"))),
            tokenStore: FakeAntigravityTokenStore(),
            now: { Date(timeIntervalSince1970: nowSeconds) }
        )
        let configuration = DeckKeyCodexUsageConfiguration(
            dataSource: .antigravity,
            antigravityModelFamily: .gemini
        )

        let expectedSnapshot = UsageQuotaSnapshot(quotas: [
            CodexUsageQuota(
                window: .fiveHours,
                remainingPercent: 98,
                resetAfterSeconds: 3_600,
                resetAt: Int(fiveHourResetAt),
                limitWindowSeconds: 18_000,
                usedPercent: 2
            ),
            CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: 99,
                resetAfterSeconds: 691_200,
                resetAt: Int(weeklyResetAt),
                limitWindowSeconds: 604_800,
                usedPercent: 1
            ),
        ])
        #expect(await fetcher.fetchUsage(configuration: configuration) == .success(expectedSnapshot))

        let request = try #require(WebPageMetadataURLProtocol.receivedRequests.last)
        #expect(request.url == usageURL)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-token")
        #expect(
            request.value(forHTTPHeaderField: "User-Agent")
                == "antigravity/1.20.5 darwin/arm64 google-api-nodejs-client/10.3.0"
        )
    }

    @Test func antigravityUsageFetcherLimitsThirdPartyFamilyToWeeklyBucket() async throws {
        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        let responseData = try JSONSerialization.data(withJSONObject: [
            "groups": [
                [
                    "buckets": [
                        [
                            "bucketId": "gemini-weekly",
                            "remainingFraction": 0.993,
                            "resetTime": "2026-10-06T01:27:32Z",
                        ],
                        [
                            "bucketId": "gemini-5h",
                            "remainingFraction": 0.977,
                            "resetTime": "2026-09-29T06:27:32Z",
                        ],
                    ],
                ],
                [
                    "buckets": [
                        [
                            "bucketId": "3p-weekly",
                            "remainingFraction": 0.99,
                            "resetTime": "2026-10-06T01:35:29Z",
                        ],
                        [
                            "bucketId": "3p-5h",
                            "remainingFraction": 0.989,
                            "resetTime": "2026-09-29T06:35:29Z",
                        ],
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(AntigravityStoredToken(accessToken: "access-token"))),
            tokenStore: FakeAntigravityTokenStore(),
            now: { Date(timeIntervalSince1970: 1_790_000_000) }
        )
        let configuration = DeckKeyCodexUsageConfiguration(
            dataSource: .antigravity,
            antigravityModelFamily: .thirdParty
        )

        guard case let .success(snapshot) = await fetcher.fetchUsage(configuration: configuration) else {
            Issue.record("第三方分组应返回 7 天额度")
            return
        }
        #expect(snapshot.quotas.map(\.window) == [.sevenDays])
        #expect(snapshot.quotas.first?.remainingPercent == 99)
    }

    @Test func antigravityUsageFetcherMapsCredentialAndHTTPFailures() async throws {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]

        let missingCredentialFetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .notLoggedIn),
            tokenStore: FakeAntigravityTokenStore()
        )
        #expect(
            await missingCredentialFetcher.fetchUsage(
                configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
            ) == .authFileNotSelected
        )

        let invalidCredentialFetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .invalid),
            tokenStore: FakeAntigravityTokenStore()
        )
        #expect(
            await invalidCredentialFetcher.fetchUsage(
                configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
            ) == .invalidAuthFile
        )

        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 401, mimeType: "application/json", data: Data("{}".utf8)),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }
        let unauthorizedFetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(AntigravityStoredToken(accessToken: "access-token"))),
            tokenStore: FakeAntigravityTokenStore()
        )
        #expect(
            await unauthorizedFetcher.fetchUsage(
                configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
            ) == .unauthorized
        )
    }

    @Test func antigravityUsageConfigurationDecodesLegacyPayloadWithDefaultFamily() throws {
        let legacyJSON = try JSONSerialization.data(withJSONObject: [
            "dataSource": "antigravity",
            "refreshIntervalMinutes": 5,
        ])
        let configuration = try JSONDecoder().decode(
            DeckKeyCodexUsageConfiguration.self,
            from: legacyJSON
        )
        #expect(configuration.antigravityModelFamily == .gemini)

        let encoded = try JSONEncoder().encode(
            DeckKeyCodexUsageConfiguration(
                dataSource: .antigravity,
                antigravityModelFamily: .thirdParty
            )
        )
        let roundTrip = try JSONDecoder().decode(DeckKeyCodexUsageConfiguration.self, from: encoded)
        #expect(roundTrip.antigravityModelFamily == .thirdParty)
    }

    @Test func antigravityUsageFetcherRefreshesExpiredAccessTokenBeforeQuotaRequest() async throws {
        let tokenRefreshURL = try #require(URL(string: "https://oauth2.googleapis.com/token"))
        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        let nowSeconds = 1_790_000_000.0
        let refreshData = try JSONSerialization.data(withJSONObject: [
            "access_token": "refreshed-token",
            "expires_in": 3_600,
            "token_type": "Bearer",
        ])
        let responseData = try JSONSerialization.data(withJSONObject: [
            "groups": [
                [
                    "buckets": [
                        [
                            "bucketId": "gemini-5h",
                            "remainingFraction": 0.5,
                            "resetTime": "2026-10-06T01:27:32Z",
                        ],
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            tokenRefreshURL: .init(statusCode: 200, mimeType: "application/json", data: refreshData),
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let tokenStore = FakeAntigravityTokenStore()
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(AntigravityStoredToken(
                accessToken: "expired-token",
                refreshToken: "stored-refresh-token",
                expiry: Date(timeIntervalSince1970: nowSeconds - 60)
            ))),
            tokenStore: tokenStore,
            now: { Date(timeIntervalSince1970: nowSeconds) }
        )

        guard case .success = await fetcher.fetchUsage(
            configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
        ) else {
            Issue.record("过期 token 刷新后应返回额度")
            return
        }

        let requests = WebPageMetadataURLProtocol.receivedRequests
        #expect(requests.map(\.url) == [tokenRefreshURL, usageURL])
        #expect(tokenStore.saved == [
            AntigravityStoredToken(
                accessToken: "refreshed-token",
                refreshToken: "stored-refresh-token",
                expiry: Date(timeIntervalSince1970: nowSeconds + 3_600)
            )
        ])

        let refreshRequest = try #require(requests.first)
        #expect(refreshRequest.httpMethod == "POST")
        #expect(
            refreshRequest.value(forHTTPHeaderField: "Content-Type")
                == "application/x-www-form-urlencoded"
        )
        let bodyString = String(
            decoding: try #require(recordedRequestBody(of: refreshRequest)),
            as: UTF8.self
        )
        var bodyComponents = URLComponents()
        bodyComponents.query = bodyString
        let formValues = Dictionary(
            uniqueKeysWithValues: (bodyComponents.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            }
        )
        #expect(formValues["grant_type"] == "refresh_token")
        #expect(
            formValues["client_id"]
                == "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
        )
        #expect(formValues["client_secret"] == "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")
        #expect(formValues["refresh_token"] == "stored-refresh-token")

        let quotaRequest = try #require(requests.last)
        #expect(quotaRequest.value(forHTTPHeaderField: "Authorization") == "Bearer refreshed-token")
    }

    @Test func antigravityUsageFetcherUsesStoredAccessTokenWhileFresh() async throws {
        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        let nowSeconds = 1_790_000_000.0
        let responseData = try JSONSerialization.data(withJSONObject: [
            "groups": [
                [
                    "buckets": [
                        [
                            "bucketId": "gemini-5h",
                            "remainingFraction": 0.5,
                            "resetTime": "2026-10-06T01:27:32Z",
                        ],
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let tokenStore = FakeAntigravityTokenStore(initial: AntigravityStoredToken(
            accessToken: "fresh-token",
            refreshToken: "stored-refresh-token",
            expiry: Date(timeIntervalSince1970: nowSeconds + 3_600)
        ))
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .notLoggedIn),
            tokenStore: tokenStore,
            now: { Date(timeIntervalSince1970: nowSeconds) }
        )

        guard case .success = await fetcher.fetchUsage(
            configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
        ) else {
            Issue.record("未过期 token 应直接返回额度")
            return
        }

        let requests = WebPageMetadataURLProtocol.receivedRequests
        #expect(requests.map(\.url) == [usageURL])
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer fresh-token")
        // 副本有效时不应回读 agy CLI 的条目（loader 返回 notLoggedIn 会让本用例失败），
        // 也不需要写回副本。
        #expect(tokenStore.saved.isEmpty)
        #expect(tokenStore.deletes == 0)
    }

    @Test func antigravityUsageFetcherMapsRefreshInvalidGrantToUnauthorized() async throws {
        let tokenRefreshURL = try #require(URL(string: "https://oauth2.googleapis.com/token"))
        let nowSeconds = 1_790_000_000.0
        let errorData = try JSONSerialization.data(withJSONObject: [
            "error": "invalid_grant",
            "error_description": "Token has been expired or revoked.",
        ])
        WebPageMetadataURLProtocol.setStubs([
            tokenRefreshURL: .init(statusCode: 400, mimeType: "application/json", data: errorData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let tokenStore = FakeAntigravityTokenStore(initial: AntigravityStoredToken(
            accessToken: "expired-token",
            refreshToken: "revoked-refresh-token",
            expiry: Date(timeIntervalSince1970: nowSeconds - 60)
        ))
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .notLoggedIn),
            tokenStore: tokenStore,
            now: { Date(timeIntervalSince1970: nowSeconds) }
        )

        #expect(
            await fetcher.fetchUsage(
                configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
            ) == .unauthorized
        )
        #expect(WebPageMetadataURLProtocol.receivedRequests.map(\.url) == [tokenRefreshURL])
        // 副本 refresh_token 失效且 agy 条目不可用时，应删除失效副本等待重新登录。
        #expect(tokenStore.deletes == 1)
        #expect(tokenStore.saved.isEmpty)
    }

    @Test func antigravityUsageFetcherFallsBackToStoredTokenWithoutRefreshToken() async throws {
        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        let responseData = try JSONSerialization.data(withJSONObject: [
            "groups": [
                [
                    "buckets": [
                        [
                            "bucketId": "gemini-5h",
                            "remainingFraction": 0.5,
                            "resetTime": "2026-10-06T01:27:32Z",
                        ],
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(
                AntigravityStoredToken(accessToken: "legacy-token")
            )),
            tokenStore: FakeAntigravityTokenStore()
        )

        guard case .success = await fetcher.fetchUsage(
            configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
        ) else {
            Issue.record("没有 refresh_token 时应退回存量 token 查询")
            return
        }

        let requests = WebPageMetadataURLProtocol.receivedRequests
        #expect(requests.map(\.url) == [usageURL])
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer legacy-token")
    }

    @Test func antigravityUsageFetcherResyncsOwnStoreFromSourceAfterInvalidGrant() async throws {
        let tokenRefreshURL = try #require(URL(string: "https://oauth2.googleapis.com/token"))
        let usageURL = try #require(
            URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")
        )
        let nowSeconds = 1_790_000_000.0
        let errorData = try JSONSerialization.data(withJSONObject: [
            "error": "invalid_grant",
            "error_description": "Token has been expired or revoked.",
        ])
        let responseData = try JSONSerialization.data(withJSONObject: [
            "groups": [
                [
                    "buckets": [
                        [
                            "bucketId": "gemini-5h",
                            "remainingFraction": 0.5,
                            "resetTime": "2026-10-06T01:27:32Z",
                        ],
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            tokenRefreshURL: .init(statusCode: 400, mimeType: "application/json", data: errorData),
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let sourceToken = AntigravityStoredToken(
            accessToken: "source-access-token",
            refreshToken: "new-refresh-token",
            expiry: Date(timeIntervalSince1970: nowSeconds + 3_600)
        )
        let tokenStore = FakeAntigravityTokenStore(initial: AntigravityStoredToken(
            accessToken: "expired-token",
            refreshToken: "revoked-refresh-token",
            expiry: Date(timeIntervalSince1970: nowSeconds - 60)
        ))
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(sourceToken)),
            tokenStore: tokenStore,
            now: { Date(timeIntervalSince1970: nowSeconds) }
        )

        guard case .success = await fetcher.fetchUsage(
            configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
        ) else {
            Issue.record("副本失效后应从 agy 条目重新同步并返回额度")
            return
        }

        let requests = WebPageMetadataURLProtocol.receivedRequests
        #expect(requests.map(\.url) == [tokenRefreshURL, usageURL])
        #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer source-access-token")
        #expect(tokenStore.deletes == 1)
        #expect(tokenStore.saved == [sourceToken])
    }

    @Test func antigravityUsageFetcherKeepsUnauthorizedWhenSourceRefreshTokenUnchanged() async throws {
        let tokenRefreshURL = try #require(URL(string: "https://oauth2.googleapis.com/token"))
        let nowSeconds = 1_790_000_000.0
        let errorData = try JSONSerialization.data(withJSONObject: [
            "error": "invalid_grant",
            "error_description": "Token has been expired or revoked.",
        ])
        WebPageMetadataURLProtocol.setStubs([
            tokenRefreshURL: .init(statusCode: 400, mimeType: "application/json", data: errorData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        // agy 条目里仍是同一个 refresh_token，重新读取也不会让授权恢复，
        // 不应对同一失效授权反复刷新。
        let tokenStore = FakeAntigravityTokenStore(initial: AntigravityStoredToken(
            accessToken: "expired-token",
            refreshToken: "shared-refresh-token",
            expiry: Date(timeIntervalSince1970: nowSeconds - 60)
        ))
        let fetcher = AntigravityUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            tokenLoader: FakeAntigravityTokenLoader(result: .success(AntigravityStoredToken(
                accessToken: "renewed-access-token",
                refreshToken: "shared-refresh-token",
                expiry: Date(timeIntervalSince1970: nowSeconds + 3_600)
            ))),
            tokenStore: tokenStore,
            now: { Date(timeIntervalSince1970: nowSeconds) }
        )

        #expect(
            await fetcher.fetchUsage(
                configuration: DeckKeyCodexUsageConfiguration(dataSource: .antigravity)
            ) == .unauthorized
        )
        #expect(WebPageMetadataURLProtocol.receivedRequests.map(\.url) == [tokenRefreshURL])
        #expect(tokenStore.deletes == 1)
        #expect(tokenStore.saved.isEmpty)
    }

    @Test func antigravityStoredTokenCodableRoundTripsThroughISO8601Expiry() throws {
        let token = AntigravityStoredToken(
            accessToken: "access-token",
            refreshToken: "refresh-token",
            expiry: AntigravityISO8601Parsing.date(from: "2026-10-06T01:27:32Z")
        )
        let data = try JSONEncoder().encode(token)
        #expect(try JSONDecoder().decode(AntigravityStoredToken.self, from: data) == token)

        let legacyToken = AntigravityStoredToken(accessToken: "legacy-token")
        let legacyData = try JSONEncoder().encode(legacyToken)
        #expect(try JSONDecoder().decode(AntigravityStoredToken.self, from: legacyData) == legacyToken)

        // 手工修复副本时写入 Go 风格的小数秒时间也应能解析。
        let goTimeJSON = Data(
            #"{"accessToken":"a","refreshToken":"r","expiry":"2026-09-29T11:30:43.27941-06:00"}"#.utf8
        )
        let goTimeToken = try JSONDecoder().decode(AntigravityStoredToken.self, from: goTimeJSON)
        #expect(goTimeToken.expiry != nil)
    }

    @Test func antigravityISO8601ParsingAcceptsGoTimeFormats() throws {
        let fractional = try #require(
            AntigravityISO8601Parsing.date(from: "2026-09-29T11:30:43.27941-06:00")
        )
        let reference = try #require(ISO8601DateFormatter().date(from: "2026-09-29T17:30:43Z"))
        #expect(abs(fractional.timeIntervalSince(reference) - 0.27941) < 0.001)

        #expect(AntigravityISO8601Parsing.date(from: "2026-10-06T01:27:32Z") != nil)
        #expect(AntigravityISO8601Parsing.date(from: "not-a-date") == nil)
    }

    @Test func zcodeUsageFetcherParsesObservedThreeAndNinePercentDualWindowShape() async throws {
        let usageURL = try #require(URL(string: "https://api.z.ai/api/monitor/usage/quota/limit"))
        let responseData = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "success": true,
            "data": [
                "limits": [
                    [
                        "type": "CREDIT_LIMIT",
                        "unit": 3,
                        "number": 5,
                        "usage": 2_000,
                        "currentValue": 66,
                        "remaining": 1_933,
                        "percentage": 3,
                        "nextResetTime": 1_788_836_586_193,
                    ],
                    [
                        "type": "CREDIT_LIMIT",
                        "unit": 6,
                        "number": 1,
                        "usage": 10_000,
                        "currentValue": 961,
                        "remaining": 9_038,
                        "percentage": 9,
                        "nextResetTime": 1_789_256_403_998,
                    ],
                ],
            ],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
        ])
        defer { WebPageMetadataURLProtocol.setStubs([:]) }
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let configData = Data(#"{"provider":{"builtin:zai-coding-plan":{"options":{"apiKey":"token","baseURL":"https://api.z.ai/api/anthropic"}}}}"#.utf8)
        let fetcher = ZcodeUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(configData)),
            now: { Date(timeIntervalSince1970: 1_788_830_000) }
        )
        let result = await fetcher.fetchUsage(configuration: DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            zcodeConfigFilePath: "/tmp/config.json",
            zcodeBookmarkData: Data("bookmark".utf8)
        ))

        guard case let .success(snapshot) = result else {
            Issue.record("实测响应形状应产生双窗口成功快照")
            return
        }
        #expect(snapshot.quotas.map(\.window) == [.fiveHours, .sevenDays])
        #expect(snapshot.quotas.map(\.remainingPercent) == [97, 91])
        #expect(snapshot.quotas.map(\.limitWindowSeconds) == [18_000, 604_800])
        #expect(snapshot.quotas.allSatisfy { $0.resetAt != nil })
    }

    @Test func zcodeUsageFetcherDistinguishesConfigurationAuthenticationNetworkAndMissingWeek() async throws {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        let baseConfiguration = DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            zcodeConfigFilePath: "/tmp/config.json",
            zcodeBookmarkData: Data("bookmark".utf8)
        )

        let notSelected = ZcodeUsageFetcher(
            urlSession: session,
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .notSelected)
        )
        #expect(await notSelected.fetchUsage(configuration: baseConfiguration) == .authFileNotSelected)

        let needsReselection = ZcodeUsageFetcher(
            urlSession: session,
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .needsReselection)
        )
        #expect(await needsReselection.fetchUsage(configuration: baseConfiguration) == .authFileNeedsReselection)

        let invalidJSON = ZcodeUsageFetcher(
            urlSession: session,
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(Data("{".utf8)))
        )
        #expect(await invalidJSON.fetchUsage(configuration: baseConfiguration) == .invalidAuthFile)

        let missingProvider = ZcodeUsageFetcher(
            urlSession: session,
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(Data("{}".utf8)))
        )
        #expect(await missingProvider.fetchUsage(configuration: baseConfiguration) == .invalidConfiguration)

        let configData = Data(#"{"provider":{"builtin:zai-coding-plan":{"options":{"apiKey":"token","baseURL":"https://api.z.ai/api/anthropic"}}}}"#.utf8)
        let usageURL = try #require(ZcodeUsageFetcher.usageURL(from: "https://api.z.ai/api/anthropic"))
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 401, mimeType: "application/json", data: Data()),
        ])
        let fetcher = ZcodeUsageFetcher(
            urlSession: session,
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(configData))
        )
        #expect(await fetcher.fetchUsage(configuration: baseConfiguration) == .unauthorized)

        let fiveHourOnly = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "success": true,
            "data": ["limits": [["type": "CREDIT_LIMIT", "unit": 3, "number": 5, "percentage": 1]]],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: fiveHourOnly),
        ])
        #expect(await fetcher.fetchUsage(configuration: baseConfiguration) == .success(CodexUsageQuota(
            window: .fiveHours,
            remainingPercent: 99,
            resetAfterSeconds: 0,
            resetAt: nil,
            limitWindowSeconds: 18_000,
            usedPercent: 1
        )))

        let noSupportedWindow = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "success": true,
            "data": ["limits": [["type": "OTHER", "unit": 6, "number": 1, "percentage": 1]]],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: noSupportedWindow),
        ])
        #expect(await fetcher.fetchUsage(configuration: baseConfiguration) == .missingWeeklyQuota)

        WebPageMetadataURLProtocol.setStubs([:])
        guard case .networkError = await fetcher.fetchUsage(configuration: baseConfiguration) else {
            Issue.record("无响应时应返回网络错误")
            return
        }
    }

    @Test func zcodeUsageFetcherKeepsWeeklyPercentageWhenResetTimeIsMissingOrInvalid() async throws {
        let usageURL = try #require(URL(string: "https://api.z.ai/api/monitor/usage/quota/limit"))
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let configData = Data(#"{"provider":{"builtin:zai-coding-plan":{"options":{"apiKey":"token","baseURL":"https://api.z.ai/api/anthropic"}}}}"#.utf8)
        let fetcher = ZcodeUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(configData)),
            now: { Date(timeIntervalSince1970: 1_789_252_803.998) }
        )
        let configuration = DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            zcodeConfigFilePath: "/tmp/config.json",
            zcodeBookmarkData: Data("bookmark".utf8)
        )
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        for weeklyLimit in [
            ["type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 9],
            ["type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 9, "nextResetTime": "invalid"],
            ["type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 9, "nextResetTime": true],
            ["type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 9, "nextResetTime": false],
            ["type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 9, "nextResetTime": "9223372036854775808000"],
            ["type": "CREDIT_LIMIT", "unit": 6, "number": 1, "percentage": 9, "nextResetTime": -1],
        ] as [[String: Any]] {
            let responseData = try JSONSerialization.data(withJSONObject: [
                "code": 200,
                "success": true,
                "data": ["limits": [weeklyLimit]],
            ])
            WebPageMetadataURLProtocol.setStubs([
                usageURL: .init(statusCode: 200, mimeType: "application/json", data: responseData),
            ])
            #expect(await fetcher.fetchUsage(configuration: configuration) == .success(CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: 91,
                resetAfterSeconds: 0,
                resetAt: nil,
                limitWindowSeconds: 604_800,
                usedPercent: 9
            )))
        }

        let epochResetData = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "success": true,
            "data": ["limits": [[
                "type": "CREDIT_LIMIT",
                "unit": 6,
                "number": 1,
                "percentage": 9,
                "nextResetTime": 0,
            ]]],
        ])
        WebPageMetadataURLProtocol.setStubs([
            usageURL: .init(statusCode: 200, mimeType: "application/json", data: epochResetData),
        ])
        #expect(await fetcher.fetchUsage(configuration: configuration) == .success(CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 91,
            resetAfterSeconds: 0,
            resetAt: 0,
            limitWindowSeconds: 604_800,
            usedPercent: 9
        )))
    }

    @Test func zcodeUsageFetcherRejectsBooleanNumericFieldsButAcceptsZeroAndHundredPercent() async throws {
        let usageURL = try #require(URL(string: "https://api.z.ai/api/monitor/usage/quota/limit"))
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WebPageMetadataURLProtocol.self]
        let configData = Data(#"{"provider":{"builtin:zai-coding-plan":{"options":{"apiKey":"token","baseURL":"https://api.z.ai/api/anthropic"}}}}"#.utf8)
        let fetcher = ZcodeUsageFetcher(
            urlSession: URLSession(configuration: sessionConfiguration),
            configurationFileLoader: FakeZcodeConfigurationFileLoader(result: .success(configData))
        )
        let configuration = DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            zcodeConfigFilePath: "/tmp/config.json",
            zcodeBookmarkData: Data("bookmark".utf8)
        )
        defer { WebPageMetadataURLProtocol.setStubs([:]) }

        for booleanPercentage in [true, false] {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": 200,
                "success": true,
                "data": ["limits": [[
                    "type": "CREDIT_LIMIT",
                    "unit": 6,
                    "number": 1,
                    "percentage": booleanPercentage,
                ]]],
            ])
            WebPageMetadataURLProtocol.setStubs([
                usageURL: .init(statusCode: 200, mimeType: "application/json", data: data),
            ])
            #expect(await fetcher.fetchUsage(configuration: configuration) == .missingWeeklyQuota)
        }

        for (unit, number) in [(true, 1 as Any), (6 as Any, false)] {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": 200,
                "success": true,
                "data": ["limits": [[
                    "type": "CREDIT_LIMIT",
                    "unit": unit,
                    "number": number,
                    "percentage": 9,
                ]]],
            ])
            WebPageMetadataURLProtocol.setStubs([
                usageURL: .init(statusCode: 200, mimeType: "application/json", data: data),
            ])
            #expect(await fetcher.fetchUsage(configuration: configuration) == .missingWeeklyQuota)
        }

        for (percentage, remaining) in [(0, 100), (1, 99), (100, 0)] {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": 200,
                "success": true,
                "data": ["limits": [[
                    "type": "CREDIT_LIMIT",
                    "unit": 6,
                    "number": 1,
                    "percentage": percentage,
                ]]],
            ])
            WebPageMetadataURLProtocol.setStubs([
                usageURL: .init(statusCode: 200, mimeType: "application/json", data: data),
            ])
            #expect(await fetcher.fetchUsage(configuration: configuration) == .success(CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: remaining,
                resetAfterSeconds: 0,
                resetAt: nil,
                limitWindowSeconds: 604_800,
                usedPercent: Double(percentage)
            )))
        }
    }

    @Test func zcodeUsagePresentationShowsWeeklyRemainingWithoutResetTime() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        configuration.codexUsage.accountNickname = " 工作账号 "
        configuration.codexUsage.lastResult = .success(CodexUsageQuota(
            remainingPercent: 91,
            resetAfterSeconds: 0,
            limitWindowSeconds: 604_800,
            usedPercent: 9
        ))
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        let display = DeckKeyDisplay(key: key, configuration: configuration, isSelected: false, isPressed: false)

        #expect(display.title == "91%")
        #expect(display.subtitle == "周额度")
        #expect(display.codexUsageButtonContent == UsageButtonContent(
            accountNickname: "工作账号",
            percentageText: "91%",
            detailLabelText: "周额度",
            detailValueText: nil,
            percentageColor: .yellow,
            detailValueColor: .yellow
        ))
    }

    @Test func zcodeUsagePresentationUsesBothResetDisplayModesWhenWeeklyResetExists() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        let quota = CodexUsageQuota(
            remainingPercent: 91,
            resetAfterSeconds: 3_600,
            resetAt: 1_789_256_403,
            limitWindowSeconds: 604_800,
            usedPercent: 9
        )
        configuration.codexUsage.lastResult = .success(quota)
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })

        let remainingDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(remainingDisplay.subtitle == "周额度 · 1:00")
        #expect(remainingDisplay.codexUsageButtonContent?.detailLabelText == "周额度 · 下次重设")
        #expect(remainingDisplay.codexUsageButtonContent?.detailValueText == "1:00")
        #expect(remainingDisplay.codexUsageButtonContent?.detailValueColor == .red)

        configuration.codexUsage.resetDisplayMode = .resetTime
        let absoluteDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(absoluteDisplay.codexUsageButtonContent?.detailValueText == quota.resetAtText())
        #expect(absoluteDisplay.subtitle == "周额度 · \(quota.resetAtText() ?? "")")
    }

    @Test func zcodeUsagePresentationBuildsNamedFiveLineDualWindowContentInStableOrder() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        configuration.codexUsage.accountNickname = " 工作账号 "
        let fiveHourQuota = CodexUsageQuota(
            window: .fiveHours,
            remainingPercent: 99,
            resetAfterSeconds: 1_800,
            resetAt: 1_789_254_603,
            limitWindowSeconds: 18_000,
            usedPercent: 1
        )
        let sevenDayQuota = CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 91,
            resetAfterSeconds: 3_600,
            resetAt: 1_789_256_403,
            limitWindowSeconds: 604_800,
            usedPercent: 9
        )
        configuration.codexUsage.lastResult = .success(UsageQuotaSnapshot(
            quotas: [sevenDayQuota, fiveHourQuota]
        ))
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })

        let remainingDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(remainingDisplay.title == "99% / 91%")
        #expect(remainingDisplay.subtitle == "5h / 7d")
        let expectedQuotaBar = try #require(UsageQuotaBar(quota: sevenDayQuota))
        let expectedFiveHourPaceBar = try #require(UsageQuotaBar(quota: fiveHourQuota))
        let expectedSevenDayPaceBar = try #require(UsageQuotaBar(quota: sevenDayQuota))
        #expect(remainingDisplay.codexUsageButtonContent == UsageButtonContent(
            accountNickname: "工作账号",
            metrics: [
                UsageButtonMetric(
                    percentageText: "5h 99%",
                    detailLabelText: nil,
                    detailValueText: "0:30",
                    percentageColor: .red,
                    detailValueColor: .green,
                    paceBar: expectedFiveHourPaceBar
                ),
                UsageButtonMetric(
                    percentageText: "7d 91%",
                    detailLabelText: nil,
                    detailValueText: "1:00",
                    percentageColor: .yellow,
                    detailValueColor: .red,
                    paceBar: expectedSevenDayPaceBar
                ),
            ],
            quotaBar: expectedQuotaBar
        ))

        configuration.codexUsage.resetDisplayMode = .resetTime
        let resetTimeDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(resetTimeDisplay.codexUsageButtonContent?.metrics.map(\.detailValueText) == [
            fiveHourQuota.resetAtText(),
            sevenDayQuota.resetAtText(),
        ])
    }

    @Test func zcodeUsagePresentationKeepsOnlyValidWindowAndOmitsMissingWindowTime() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        configuration.codexUsage.lastResult = .success(UsageQuotaSnapshot(quotas: [
            CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: 91,
                resetAfterSeconds: 0,
                resetAt: nil,
                limitWindowSeconds: 604_800,
                usedPercent: 9
            ),
            CodexUsageQuota(
                window: .fiveHours,
                remainingPercent: 97,
                resetAfterSeconds: 900,
                resetAt: 1_800_000_000,
                limitWindowSeconds: 18_000,
                usedPercent: 3
            ),
        ]))
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        let dualDisplay = DeckKeyDisplay(key: key, configuration: configuration, isSelected: false, isPressed: false)

        #expect(dualDisplay.codexUsageButtonContent?.metrics.map(\.percentageText) == ["5h 97%", "7d 91%"])
        #expect(dualDisplay.codexUsageButtonContent?.metrics.map(\.detailValueText) == ["0:15", nil])

        configuration.codexUsage.lastResult = .success(CodexUsageQuota(
            window: .fiveHours,
            remainingPercent: 97,
            resetAfterSeconds: 0,
            resetAt: nil,
            limitWindowSeconds: 18_000,
            usedPercent: 3
        ))
        let singleDisplay = DeckKeyDisplay(key: key, configuration: configuration, isSelected: false, isPressed: false)
        #expect(singleDisplay.codexUsageButtonContent?.percentageText == "97%")
        #expect(singleDisplay.codexUsageButtonContent?.detailLabelText == "5h")
        #expect(singleDisplay.codexUsageButtonContent?.detailValueText == nil)
    }

    @Test func usageQuotaBarUsesLongestPeriodAndComparesUsagePaceWithElapsedFraction() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        let fiveHourQuota = CodexUsageQuota(
            window: .fiveHours,
            remainingPercent: 10,
            resetAfterSeconds: 900,
            resetAt: 1_800_000_000,
            limitWindowSeconds: 18_000,
            usedPercent: 90
        )
        let sevenDayQuota = CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 50,
            resetAfterSeconds: 302_400,
            resetAt: 1_800_000_000,
            limitWindowSeconds: 604_800,
            usedPercent: 50
        )
        configuration.codexUsage.lastResult = .success(UsageQuotaSnapshot(
            quotas: [fiveHourQuota, sevenDayQuota]
        ))
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        let display = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )

        let quotaBar = try #require(display.codexUsageButtonContent?.quotaBar)
        #expect(quotaBar.window == .sevenDays)
        #expect(abs(quotaBar.balance) < 0.000_001)
        #expect(abs(sevenDayQuota.elapsedWindowFraction - 0.5) < 0.000_001)
        #expect(abs(sevenDayQuota.periodBalance) < 0.000_001)

        let oneDayAverageQuota = CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 86,
            resetAfterSeconds: 6 * 86_400,
            limitWindowSeconds: 604_800,
            usedPercent: 100.0 / 7.0
        )
        #expect(abs(oneDayAverageQuota.periodBalance) < 0.000_001)

        let oneDayFastQuota = CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 70,
            resetAfterSeconds: 6 * 86_400,
            limitWindowSeconds: 604_800,
            usedPercent: 30
        )
        #expect(abs(oneDayFastQuota.periodBalance - (0.30 - 1.0 / 7.0)) < 0.000_001)
        #expect(oneDayFastQuota.periodBalance > 0)

        let oneDaySlowQuota = CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 95,
            resetAfterSeconds: 6 * 86_400,
            limitWindowSeconds: 604_800,
            usedPercent: 5
        )
        #expect(oneDaySlowQuota.periodBalance < 0)
    }

    @Test func usageQuotaBarLogMappingAmplifiesSmallOffsetsWithoutChangingBalance() {
        let cases: [(Double, Double)] = [
            (-1, -1), (-0.5, -0.740_362_689_494),
            (-0.2, -0.447_158_031_342), (-0.1, -0.278_753_600_953),
            (-0.05, -0.161_368_002_235), (0, 0),
            (0.05, 0.161_368_002_235), (0.1, 0.278_753_600_953),
            (0.2, 0.447_158_031_342), (0.5, 0.740_362_689_494), (1, 1)
        ]
        for (balance, expectedOffset) in cases {
            let bar = UsageQuotaBar(balance: balance, window: .sevenDays)
            #expect(bar.balance == balance, "显示映射不应改变原始额度偏差")
            #expect(abs((bar.markerProgress * 2 - 1) - expectedOffset) < 0.000_001)
        }
        var previousProgress = -1.0
        for step in -100...100 {
            let progress = UsageQuotaBar(balance: Double(step) / 100, window: .sevenDays).markerProgress
            #expect(progress > previousProgress, "圆点应从左到右连续单调移动")
            #expect((0...1).contains(progress))
            previousProgress = progress
        }
        let tinyOffset = UsageQuotaBar(balance: 0.000_001, window: .sevenDays).markerProgress - 0.5
        #expect(tinyOffset > 0 && tinyOffset < 0.000_002, "零点附近不应跳变")
    }

    @Test(arguments: [DeckKeyFunction.codexUsage, .zcodeUsage, .antigravityUsage])
    func usageRendererShowsLogMappedMarkerColorAndFixedCenterTick(function: DeckKeyFunction) throws {
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        for name in ["", "额度"] {
            for balance in [-0.1, 0, 0.1] {
                var configuration = DeckKeyConfiguration(function: function)
                configuration.visual.name = name
                configuration.codexUsage.lastResult = .success(CodexUsageQuota(
                    window: .sevenDays,
                    remainingPercent: Int((0.5 - balance) * 100),
                    resetAfterSeconds: 302_400,
                    resetAt: 1_800_000_000,
                    limitWindowSeconds: 604_800,
                    usedPercent: (0.5 + balance) * 100
                ))
                let display = DeckKeyDisplay(key: key, configuration: configuration, isSelected: false, isPressed: false)
                let image = try #require(NSBitmapImageRep(data: H200ButtonIconRenderer().pngData(for: display)))
                // 从实际设备像素尺寸定位；±10 个百分点应移动半条长度的约 28%。
                let width = Double(image.pixelsWide)
                let height = Double(image.pixelsHigh)
                let radius = max(2, height * 0.035) * 1.5
                let topMargin = height * 0.018
                let barWidth = width * 0.84 - radius * 2
                let offset = balance < 0 ? -0.278_753_600_953 : (balance > 0 ? 0.278_753_600_953 : 0)
                let markerX = Int((width / 2 + offset * barWidth / 2).rounded())
                let markerY = Int(topMargin + radius * 0.8)
                let markerColor = try #require(image.colorAt(x: markerX, y: markerY)?.usingColorSpace(.deviceRGB))
                // 三态绝对锚定：偏快=红、偏慢=蓝、持平=绿，与位置无关；
                // 旧“填充所在位置渐变色”的做法在 0.36/0.64 这类中间位置会失败。
                #expect(
                    Self.matchesUsagePaceTriState(markerColor, sign: balance),
                    "圆点应为三态色（偏快红、偏慢蓝、持平绿），不随位置渐变"
                )
                // 验证三倍条厚的圆点在条上下均有足够填色，防止只改测试定位而未放大圆点。
                for sampleY in [Int(topMargin + radius * 0.6), Int(topMargin + radius * 2.2)] {
                    let bodyColor = try #require(image.colorAt(x: markerX, y: sampleY)?.usingColorSpace(.deviceRGB))
                    #expect(abs(bodyColor.redComponent - markerColor.redComponent) < 0.015)
                    #expect(abs(bodyColor.greenComponent - markerColor.greenComponent) < 0.015)
                    #expect(abs(bodyColor.blueComponent - markerColor.blueComponent) < 0.015)
                }
                let centerX = Int(width / 2)
                let tickRows = [Int(ceil(topMargin)), Int(floor(topMargin + radius * 2.8 - 1))]
                for tickY in tickRows {
                    // 刻度细线位于像素边界，抗锯齿后仍应明显亮于黑色描边。
                    #expect(Self.bitmapContainsPixel(in: image, xRange: (centerX - 1)..<(centerX + 1), yRange: tickY..<(tickY + 1)) { color in
                        color.redComponent > 0.65 && color.greenComponent > 0.65 && color.blueComponent > 0.65
                    }, "中心刻度应固定并露出圆点上下边缘")
                }
            }
        }
    }

    @Test(arguments: [DeckKeyFunction.codexUsage, .zcodeUsage, .antigravityUsage])
    func usageRendererTimeColorsFollowEachWindowPace(function: DeckKeyFunction) throws {
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        for dualWindow in [false, true] {
            for balance in [-0.5, 0, 0.5] {
                let longestQuota = CodexUsageQuota(
                    window: .sevenDays, remainingPercent: Int((0.5 - balance) * 100),
                    resetAfterSeconds: 302_400, resetAt: 1_800_000_000,
                    limitWindowSeconds: 604_800, usedPercent: (0.5 + balance) * 100
                )
                // 短周期故意与长周期反向：两行时间必须各自跟随自己周期的节奏，
                // 而不是统一跟随最长周期的圆点。
                let shorterQuota = CodexUsageQuota(
                    window: .fiveHours, remainingPercent: Int((0.5 + balance) * 100),
                    resetAfterSeconds: 9_000, resetAt: 1_800_000_000,
                    limitWindowSeconds: 18_000, usedPercent: (0.5 - balance) * 100
                )
                // 期望色采样自“真正居中”的渲染：偏差为 0 时三态圆点在正中且为绿色，
                // 只覆盖正中，不影响两侧 0.13/0.87 位置的采样；balance 为 0 时时间行同样取绿色。
                // 不能复用 ±0.5 配置采样：那时三态圆点恰好在自身映射位置，会盖住期望的渐变色。
                let centeredShorterQuota = CodexUsageQuota(
                    window: .fiveHours, remainingPercent: 50,
                    resetAfterSeconds: 9_000, resetAt: 1_800_000_000,
                    limitWindowSeconds: 18_000, usedPercent: 50
                )
                let centeredLongestQuota = CodexUsageQuota(
                    window: .sevenDays, remainingPercent: 50,
                    resetAfterSeconds: 302_400, resetAt: 1_800_000_000,
                    limitWindowSeconds: 604_800, usedPercent: 50
                )
                // 被测渲染使用 ±0.5 的真实节奏；期望采样用真正居中的渲染，两者分开。
                var testConfiguration = DeckKeyConfiguration(function: function)
                testConfiguration.codexUsage.lastResult = .success(UsageQuotaSnapshot(
                    quotas: dualWindow ? [shorterQuota, longestQuota] : [longestQuota]
                ))
                var centeredConfiguration = DeckKeyConfiguration(function: function)
                centeredConfiguration.codexUsage.lastResult = .success(UsageQuotaSnapshot(
                    quotas: dualWindow ? [centeredShorterQuota, centeredLongestQuota] : [centeredLongestQuota]
                ))
                let centeredDisplay = DeckKeyDisplay(
                    key: key, configuration: centeredConfiguration, isSelected: false, isPressed: false
                )
                let centeredImage = try #require(NSBitmapImageRep(data: H200ButtonIconRenderer().pngData(for: centeredDisplay)))
                let barRowY = Int(Double(centeredImage.pixelsHigh) * 0.018 + max(2, Double(centeredImage.pixelsHigh) * 0.035) * 1.5 * 1.4)
                for colorMode in CodexUsageColorMode.allCases {
                    for resetMode in CodexUsageResetDisplayMode.allCases {
                        var configuration = testConfiguration
                        configuration.codexUsage.colorMode = colorMode
                        configuration.codexUsage.resetDisplayMode = resetMode
                        let display = DeckKeyDisplay(key: key, configuration: configuration, isSelected: false, isPressed: false)
                        let image = try #require(NSBitmapImageRep(data: H200ButtonIconRenderer().pngData(for: display)))
                        let width = Double(image.pixelsWide)
                        let height = Double(image.pixelsHigh)
                        let radius = max(2, height * 0.035) * 1.5
                        let barWidth = width * 0.84 - radius * 2
                        let longestOffset = balance < 0 ? -0.740_362_689_494 : (balance > 0 ? 0.740_362_689_494 : 0)
                        func expectedColor(atProgressOffset offset: Double) throws -> NSColor {
                            let x = Int((width / 2 + offset * barWidth / 2).rounded())
                            return try #require(centeredImage.colorAt(x: x, y: barRowY)?.usingColorSpace(.deviceRGB))
                        }
                        let longestExpected = try expectedColor(atProgressOffset: longestOffset)
                        let shorterExpected = try expectedColor(atProgressOffset: -longestOffset)
                        // 单周期：唯一时间行跟随该周期（即最长）节奏；双周期：第一行 5h、第二行 7d 各自跟随。
                        // 时间行按该周期映射位置取渐变色，不跟随圆点的三态色。
                        let timeRows: [(rows: Range<Int>, expected: NSColor)] = dualWindow
                            ? [(Int(height * 0.32)..<Int(height * 0.49), shorterExpected),
                               (Int(height * 0.71)..<Int(height * 0.88), longestExpected)]
                            : [(Int(height * 0.67)..<Int(height * 0.82), longestExpected)]
                        for rowExpectation in timeRows {
                            #expect(Self.bitmapContainsPixel(in: image, xRange: 20..<(image.pixelsWide - 20), yRange: rowExpectation.rows) { color in
                                abs(color.redComponent - rowExpectation.expected.redComponent) < 0.02
                                    && abs(color.greenComponent - rowExpectation.expected.greenComponent) < 0.02
                                    && abs(color.blueComponent - rowExpectation.expected.blueComponent) < 0.02
                            }, "每行时间应与该周期自身映射位置的渐变色同色（不跟随圆点三态色），双周期各自独立")
                        }
                    }
                }
            }
        }
    }

    @Test func usagePresentationAttachesEachWindowPaceToItsOwnMetric() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        // 5h 用量偏慢、7d 用量偏快：两个周期的节奏数据应各自挂到自己的 metric 上。
        let fiveHourQuota = CodexUsageQuota(
            window: .fiveHours, remainingPercent: 90,
            resetAfterSeconds: 9_000, resetAt: 1_800_000_000,
            limitWindowSeconds: 18_000, usedPercent: 10
        )
        let sevenDayQuota = CodexUsageQuota(
            window: .sevenDays, remainingPercent: 20,
            resetAfterSeconds: 302_400, resetAt: 1_800_000_000,
            limitWindowSeconds: 604_800, usedPercent: 80
        )
        configuration.codexUsage.lastResult = .success(UsageQuotaSnapshot(quotas: [fiveHourQuota, sevenDayQuota]))
        let content = try #require(
            UsagePresentationFormatter.presentation(for: configuration.codexUsage).buttonContent
        )

        #expect(content.metrics.map(\.paceBar?.window) == [.fiveHours, .sevenDays])
        #expect(try #require(content.metrics.first?.paceBar).balance < 0)
        #expect(try #require(content.metrics.last?.paceBar).balance > 0)
        // 顶部周期条仍只取最长周期。
        #expect(content.quotaBar?.window == .sevenDays)
    }

    @Test func usageQuotaBarOmitsUnknownResetTiming() throws {
        let quota = CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 91,
            resetAfterSeconds: 0,
            resetAt: nil,
            limitWindowSeconds: 604_800,
            usedPercent: 9
        )
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        configuration.codexUsage.lastResult = .success(quota)
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        let display = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )

        #expect(UsageQuotaBar(quota: quota) == nil)
        #expect(display.codexUsageButtonContent?.quotaBar == nil)
    }

    @Test func usageRendererDrawsBlueGreenYellowRedQuotaBarAtButtonTop() throws {
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        configuration.codexUsage.lastResult = .success(CodexUsageQuota(
            window: .sevenDays,
            remainingPercent: 50,
            resetAfterSeconds: 302_400,
            resetAt: 1_800_000_000,
            limitWindowSeconds: 604_800,
            usedPercent: 50
        ))
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })
        let display = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))
        let topBarYRange = 0..<22

        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 22..<50,
            yRange: topBarYRange
        ) { color in
            color.blueComponent > 0.7
                && color.greenComponent < 0.7
                && color.redComponent < 0.5
        })
        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 88..<108,
            yRange: topBarYRange
        ) { color in
            color.greenComponent > 0.6
                && color.redComponent < 0.5
                && color.blueComponent < 0.5
        })
        // 绿、红之间必须经过鲜艳的黄色（R、G 同高而 B 低）；
        // 绿→红直连时该位置是低饱和土黄色（R≈G≈0.52），会因红色分量不足而失败。
        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 126..<140,
            yRange: topBarYRange
        ) { color in
            color.redComponent > 0.7
                && color.greenComponent > 0.65
                && color.blueComponent < 0.4
        })
        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 150..<175,
            yRange: topBarYRange
        ) { color in
            color.redComponent > 0.7
                && color.greenComponent < 0.4
                && color.blueComponent < 0.4
        })
    }

    @Test func newCodexUsageComponentDirectlySelectsDefaultAuthFileOnlyFromEmptyKey() throws {
        let homeDirectory = FileManager.default.temporaryDirectory
            .appending(path: "UlanziDeckSwiftCodexHome-\(UUID().uuidString)", directoryHint: .isDirectory)
        let codexDirectory = homeDirectory.appending(path: ".codex", directoryHint: .isDirectory)
        let authFileURL = codexDirectory.appending(path: "auth.json")
        try FileManager.default.createDirectory(
            at: codexDirectory,
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: authFileURL)
        defer {
            try? FileManager.default.removeItem(at: homeDirectory)
        }

        #expect(
            DeckKeyCodexUsageConfiguration.defaultAuthFileURL(homeDirectory: homeDirectory).path
                == authFileURL.path
        )
        let configuration = try DeckKeyCodexUsageConfiguration.defaultAuthFileConfiguration(
            homeDirectory: homeDirectory
        )
        #expect(configuration.authFilePath == authFileURL.path)
        #expect(configuration.bookmarkData != nil)
        #expect(!configuration.needsReselection)

        #expect(ContentView.shouldAutomaticallySelectDefaultCodexAuthFile(
            currentFunction: DeckKeyFunction.none,
            selectedFunction: .codexUsage
        ))
        #expect(!ContentView.shouldAutomaticallySelectDefaultCodexAuthFile(
            currentFunction: .tally,
            selectedFunction: .codexUsage
        ))
        #expect(!ContentView.shouldAutomaticallySelectDefaultCodexAuthFile(
            currentFunction: DeckKeyFunction.none,
            selectedFunction: .openFile
        ))
    }

    @Test func newZcodeUsageComponentDirectlySelectsDefaultConfigWithoutCodexAuth() throws {
        let homeDirectory = FileManager.default.temporaryDirectory
            .appending(path: "UlanziDeckSwiftZcodeHome-\(UUID().uuidString)", directoryHint: .isDirectory)
        let zcodeDirectory = homeDirectory
            .appending(path: ".zcode", directoryHint: .isDirectory)
            .appending(path: "v2", directoryHint: .isDirectory)
        let configFileURL = zcodeDirectory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: zcodeDirectory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: configFileURL)
        defer { try? FileManager.default.removeItem(at: homeDirectory) }

        let previousSnapshot = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 70,
            resetAfterSeconds: 600,
            limitWindowSeconds: 18_000,
            usedPercent: 30
        ))
        let existingConfiguration = DeckKeyCodexUsageConfiguration(
            authSource: .manualJSON,
            authFilePath: "/Users/test/.codex/auth.json",
            bookmarkData: Data("codex-bookmark".utf8),
            manualAuthData: "{\"tokens\":{}}",
            accountNickname: "共同昵称",
            refreshIntervalMinutes: 30,
            colorMode: .lowIsRed,
            resetDisplayMode: .resetTime,
            lastResult: previousSnapshot
        )
        let configuration = try existingConfiguration.updatingToDefaultZcodeConfigFile(
            homeDirectory: homeDirectory
        )
        #expect(configuration.dataSource == .zcode)
        #expect(configuration.zcodeConfigFilePath == configFileURL.path)
        #expect(configuration.zcodeBookmarkData != nil)
        #expect(configuration.authSource == .manualJSON)
        #expect(configuration.authFilePath == existingConfiguration.authFilePath)
        #expect(configuration.bookmarkData == existingConfiguration.bookmarkData)
        #expect(configuration.manualAuthData == existingConfiguration.manualAuthData)
        #expect(configuration.accountNickname == "共同昵称")
        #expect(configuration.refreshIntervalMinutes == 30)
        #expect(configuration.colorMode == .lowIsRed)
        #expect(configuration.resetDisplayMode == .resetTime)
        #expect(configuration.lastResult == nil)
        #expect(configuration.lastSuccessfulSnapshot == nil)
        #expect(!configuration.needsReselection)

        let layout = DeckGridLayout.h200Prototype
        var state = DeckGridInteractionState(layout: layout)
        let didAssignCodex = state.assign(.codexUsage, to: 3)
        let didSetCodex = state.setCodexUsageConfiguration(existingConfiguration, for: 3)
        let didAssignZcode = state.assign(.zcodeUsage, to: 3)
        let didSetZcode = state.setCodexUsageConfiguration(configuration, for: 3)
        let didReturnToCodex = state.assign(.codexUsage, to: 3)
        #expect(didAssignCodex)
        #expect(didSetCodex)
        #expect(didAssignZcode)
        #expect(didSetZcode)
        #expect(didReturnToCodex)
        let restoredCodex = state.codexUsageConfiguration(for: 3)
        #expect(state.configuration(for: 3)?.function == .codexUsage)
        #expect(restoredCodex.dataSource == .codex)
        #expect(restoredCodex.authFilePath == existingConfiguration.authFilePath)
        #expect(restoredCodex.bookmarkData == existingConfiguration.bookmarkData)
        #expect(restoredCodex.manualAuthData == existingConfiguration.manualAuthData)
        #expect(restoredCodex.accountNickname == existingConfiguration.accountNickname)
        #expect(restoredCodex.refreshIntervalMinutes == existingConfiguration.refreshIntervalMinutes)
        #expect(restoredCodex.colorMode == existingConfiguration.colorMode)
        #expect(restoredCodex.resetDisplayMode == existingConfiguration.resetDisplayMode)

        #expect(ContentView.shouldAutomaticallySelectDefaultZcodeConfigFile(
            currentFunction: .none,
            selectedFunction: .zcodeUsage,
            currentZcodeConfigFilePath: nil
        ))
        #expect(!ContentView.shouldAutomaticallySelectDefaultZcodeConfigFile(
            currentFunction: .tally,
            selectedFunction: .zcodeUsage,
            currentZcodeConfigFilePath: "/tmp/custom-config.json"
        ))
        #expect(!ContentView.shouldAutomaticallySelectDefaultZcodeConfigFile(
            currentFunction: .zcodeUsage,
            selectedFunction: .zcodeUsage,
            currentZcodeConfigFilePath: nil
        ))
    }

    @Test func reselectingCodexAuthFilePreservesCustomZcodeConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "UlanziDeckSwiftUsageFiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let zcodeURL = directory.appending(path: "zcode-config.json")
        let codexURL = directory.appending(path: "codex-auth.json")
        try Data("{}".utf8).write(to: zcodeURL)
        try Data("{}".utf8).write(to: codexURL)

        var configuration = try DeckKeyCodexUsageConfiguration()
            .updatingZcodeConfigFileURL(zcodeURL)
        let zcodePath = configuration.zcodeConfigFilePath
        let zcodeBookmark = configuration.zcodeBookmarkData
        configuration.dataSource = .codex
        configuration.lastResult = .success(CodexUsageQuota(
            remainingPercent: 70,
            resetAfterSeconds: 60,
            limitWindowSeconds: 300,
            usedPercent: 30
        ))
        configuration.lastSuccessfulSnapshot = configuration.lastResult
        configuration.lastSuccessfulRefreshAt = Date()

        configuration = try configuration.updatingCodexAuthFileURL(codexURL)
        #expect(configuration.authFilePath == codexURL.path)
        #expect(configuration.bookmarkData != nil)
        #expect(configuration.zcodeConfigFilePath == zcodePath)
        #expect(configuration.zcodeBookmarkData == zcodeBookmark)
        #expect(configuration.lastResult == nil)
        #expect(configuration.lastSuccessfulSnapshot == nil)
        #expect(configuration.lastSuccessfulRefreshAt == nil)

        configuration.dataSource = .zcode
        #expect(configuration.selectedConfigurationFilePath == zcodeURL.path)
        #expect(configuration.selectedConfigurationBookmarkData == zcodeBookmark)
    }

    @Test func codexUsageConfigurationPersistsFileAccessButNotRuntimeResult() throws {
        let configuration = DeckKeyCodexUsageConfiguration(
            authFilePath: "/Users/test/.codex/auth.json",
            bookmarkData: Data("bookmark".utf8),
            accountNickname: "工作账号",
            refreshIntervalMinutes: 30,
            colorMode: .highIsRed,
            resetDisplayMode: .resetTime,
            lastResult: .success(CodexUsageQuota(
                remainingPercent: 80,
                resetAfterSeconds: 90_000,
                limitWindowSeconds: 604_800,
                usedPercent: 20
            ))
        )

        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(DeckKeyCodexUsageConfiguration.self, from: data)

        #expect(decoded.authFilePath == configuration.authFilePath)
        #expect(decoded.bookmarkData == configuration.bookmarkData)
        #expect(decoded.accountNickname == "工作账号")
        #expect(decoded.refreshIntervalMinutes == 30)
        #expect(decoded.colorMode == .highIsRed)
        #expect(decoded.resetDisplayMode == .resetTime)
        #expect(decoded.lastResult != nil)
        #expect(DeckKeyCodexUsageConfiguration.defaultRefreshIntervalMinutes == 10)
        #expect(DeckKeyCodexUsageConfiguration.refreshIntervalOptionsMinutes == [1, 5, 10, 30, 60])
        let defaultConfiguration = DeckKeyCodexUsageConfiguration(refreshIntervalMinutes: 7)
        #expect(defaultConfiguration.refreshIntervalMinutes == 10)
        #expect(defaultConfiguration.colorMode == .highIsRed)

        let legacyData = Data(#"{"refreshIntervalMinutes":10}"#.utf8)
        let legacyConfiguration = try JSONDecoder().decode(
            DeckKeyCodexUsageConfiguration.self,
            from: legacyData
        )
        #expect(legacyConfiguration.colorMode == .highIsRed)
        #expect(legacyConfiguration.accountNickname.isEmpty)
        #expect(legacyConfiguration.resetDisplayMode == .remainingTime)
        #expect(legacyConfiguration.dataSource == .codex)

        let wholeKeyData = try JSONEncoder().encode(DeckKeyConfiguration(function: .codexUsage))
        let wholeKeyObject = try #require(JSONSerialization.jsonObject(with: wholeKeyData) as? [String: Any])
        #expect(wholeKeyObject["function"] as? String == "codexUsage")
    }

    @Test func codexUsageConfigurationReadsLegacySingleWindowSnapshotAndRoundTripsDualWindows() throws {
        let legacyConfigurationData = Data(#"""
        {
          "dataSource": "zcode",
          "accountNickname": "旧账号",
          "refreshIntervalMinutes": 10,
          "colorMode": "highIsRed",
          "resetDisplayMode": "remainingTime",
          "lastSuccessfulSnapshot": {
            "success": {
              "_0": {
                "remainingPercent": 64,
                "resetAfterSeconds": 3600,
                "limitWindowSeconds": 604800,
                "usedPercent": 36
              }
            }
          }
        }
        """#.utf8)
        let legacy = try JSONDecoder().decode(
            DeckKeyCodexUsageConfiguration.self,
            from: legacyConfigurationData
        )
        guard case let .success(legacySnapshot) = legacy.lastResult else {
            Issue.record("旧单窗口成功快照应恢复为可显示结果")
            return
        }
        #expect(legacySnapshot.quotas == [CodexUsageQuota(
            window: .primary,
            remainingPercent: 64,
            resetAfterSeconds: 3_600,
            resetAt: nil,
            limitWindowSeconds: 604_800,
            usedPercent: 36
        )])
        #expect(legacy.accountNickname == "旧账号")

        let dualSnapshot = CodexUsageResult.success(UsageQuotaSnapshot(quotas: [
            CodexUsageQuota(
                window: .fiveHours,
                remainingPercent: 97,
                resetAfterSeconds: 900,
                resetAt: 1_800_000_000,
                limitWindowSeconds: 18_000,
                usedPercent: 3
            ),
            CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: 91,
                resetAfterSeconds: 3_600,
                resetAt: 1_800_003_600,
                limitWindowSeconds: 604_800,
                usedPercent: 9
            ),
        ]))
        let current = DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            accountNickname: "当前账号",
            lastResult: dualSnapshot
        )
        let restored = try JSONDecoder().decode(
            DeckKeyCodexUsageConfiguration.self,
            from: JSONEncoder().encode(current)
        )
        #expect(restored.lastResult == dualSnapshot)
        #expect(restored.lastSuccessfulSnapshot == dualSnapshot)
    }

    @Test func legacyZcodeSourceMigratesToIndependentFunctionAndRoundTrips() throws {
        let snapshot = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 64,
            resetAfterSeconds: 3_600,
            limitWindowSeconds: 604_800,
            usedPercent: 36
        ))
        let defaultVisual = DeckKeyVisualConfiguration(
            name: "Zcode 工作账号",
            backgroundPNGData: Data("default-background".utf8),
            blurredBackgroundPNGData: Data("default-blurred".utf8)
        )
        let customVisual = DeckKeyVisualConfiguration(
            name: "自定义名称",
            backgroundPNGData: Data("custom-background".utf8)
        )
        let usage = DeckKeyCodexUsageConfiguration(
            dataSource: .zcode,
            zcodeConfigFilePath: "/Users/test/.zcode/v2/config.json",
            zcodeBookmarkData: Data("zcode-bookmark".utf8),
            accountNickname: "工作账号",
            refreshIntervalMinutes: 30,
            colorMode: .lowIsRed,
            resetDisplayMode: .resetTime,
            visual: defaultVisual,
            lastResult: snapshot,
            lastSuccessfulRefreshAt: Date(timeIntervalSince1970: 123)
        )
        var legacy = DeckKeyConfiguration(
            function: .zcodeUsage,
            codexUsage: usage,
            visual: customVisual
        )
        legacy.function = .codexUsage

        let migrated = try JSONDecoder().decode(
            DeckKeyConfiguration.self,
            from: JSONEncoder().encode(legacy)
        )
        #expect(migrated.function == .zcodeUsage)
        #expect(migrated.codexUsage.dataSource == .zcode)
        #expect(migrated.codexUsage.zcodeConfigFilePath == usage.zcodeConfigFilePath)
        #expect(migrated.codexUsage.zcodeBookmarkData == usage.zcodeBookmarkData)
        #expect(migrated.codexUsage.accountNickname == usage.accountNickname)
        #expect(migrated.codexUsage.visual == defaultVisual)
        #expect(migrated.visual == customVisual)
        #expect(migrated.codexUsage.lastResult == snapshot)
        #expect(migrated.codexUsage.lastSuccessfulRefreshAt == usage.lastSuccessfulRefreshAt)

        let roundTripped = try JSONDecoder().decode(
            DeckKeyConfiguration.self,
            from: JSONEncoder().encode(migrated)
        )
        #expect(roundTripped.function == .zcodeUsage)
        #expect(roundTripped.codexUsage.dataSource == .zcode)

        let layout = DeckGridLayout.h200Prototype
        let normalizedState = DeckGridInteractionState(layout: layout, configurations: [3: legacy])
        #expect(normalizedState.configuration(for: 3)?.function == .zcodeUsage)
        #expect(normalizedState.codexUsageConfiguration(for: 3).zcodeBookmarkData == usage.zcodeBookmarkData)
    }

    @MainActor
    @Test func usageFunctionSwitchClearsCodexSnapshotAndIgnoresItsLateResult() async throws {
        let delayedCodex = DelayedCodexUsageFetcher()
        let zcodeResult = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 91,
            resetAfterSeconds: 0,
            limitWindowSeconds: 1,
            usedPercent: 9
        ))
        let zcodeFetcher = FakeZcodeUsageFetcher(result: zcodeResult)
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.codexUsage, to: 3)
        loadedState.setCodexUsageConfiguration(
            DeckKeyCodexUsageConfiguration(
                authFilePath: "/tmp/auth.json",
                bookmarkData: Data("bookmark".utf8),
                zcodeConfigFilePath: "/tmp/zcode-config.json",
                zcodeBookmarkData: Data("zcode-bookmark".utf8),
                lastResult: .success(CodexUsageQuota(
                    remainingPercent: 25,
                    resetAfterSeconds: 600,
                    limitWindowSeconds: 18_000,
                    usedPercent: 75
                ))
            ),
            for: 3
        )
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: FakeH200DeckSyncer(),
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            codexUsageFetcher: delayedCodex,
            zcodeUsageFetcher: zcodeFetcher,
            codexUsageRefreshMinuteDuration: 60
        )

        model.checkOnLaunch()
        try await Self.waitUntil { delayedCodex.requestCount == 1 }
        model.assignSelectedFunction(.zcodeUsage)
        #expect(model.interactionState.configuration(for: 3)?.function == .zcodeUsage)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).lastResult == nil)
        try await Self.waitUntil {
            zcodeFetcher.requestCount == 1
                && model.interactionState.codexUsageConfiguration(for: 3).lastResult == zcodeResult
        }

        delayedCodex.complete(with: .success(CodexUsageQuota(
            remainingPercent: 12,
            resetAfterSeconds: 60,
            limitWindowSeconds: 18_000,
            usedPercent: 88
        )))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).dataSource == .zcode)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).lastResult == zcodeResult)
    }

    @MainActor
    @Test func zcodeUsageRefreshesOnPressAndAutomaticTimerWithoutCallingCodex() async throws {
        let result = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 91,
            resetAfterSeconds: 3_600,
            limitWindowSeconds: 604_800,
            usedPercent: 9
        ))
        let codexFetcher = FakeCodexUsageFetcher(results: [], defaultResult: .networkError("测试错误"))
        let zcodeFetcher = FakeZcodeUsageFetcher(result: result)
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.zcodeUsage, to: 3)
        loadedState.setCodexUsageConfiguration(
            DeckKeyCodexUsageConfiguration(
                dataSource: .codex,
                zcodeConfigFilePath: "/Users/test/.zcode/v2/config.json",
                zcodeBookmarkData: Data("bookmark".utf8),
                refreshIntervalMinutes: 1
            ),
            for: 3
        )
        let syncer = FakeH200DeckSyncer()
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: FakeDeckConfigurationStore(loadedState: loadedState),
            codexUsageFetcher: codexFetcher,
            zcodeUsageFetcher: zcodeFetcher,
            codexUsageRefreshMinuteDuration: 0.2
        )

        model.checkOnLaunch()
        try await Self.waitUntil { zcodeFetcher.requestCount >= 1 }
        #expect(zcodeFetcher.requestCount == 1)
        #expect(codexFetcher.requestCount == 0)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).dataSource == .zcode)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).lastResult == result)

        model.setSelectedCodexUsageRefreshIntervalMinutes(5)
        model.setSelectedCodexUsageColorMode(.lowIsRed)
        model.setSelectedCodexUsageAccountNickname("Zcode 工作账号")
        model.setSelectedCodexUsageResetDisplayMode(.resetTime)
        let updatedConfiguration = model.interactionState.codexUsageConfiguration(for: 3)
        #expect(updatedConfiguration.refreshIntervalMinutes == 5)
        #expect(updatedConfiguration.colorMode == .lowIsRed)
        #expect(updatedConfiguration.accountNickname == "Zcode 工作账号")
        #expect(updatedConfiguration.resetDisplayMode == .resetTime)
        model.setSelectedCodexUsageRefreshIntervalMinutes(1)

        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Self.waitUntil { zcodeFetcher.requestCount >= 2 }
        try await Self.waitUntil { zcodeFetcher.requestCount >= 3 }
        #expect(codexFetcher.requestCount == 0)
    }

    @Test func codexUsageDisplayShowsRemainingPercentAndFormattedResetTime() throws {
        var configuration = DeckKeyConfiguration(function: .codexUsage)
        let quota = CodexUsageQuota(
            remainingPercent: 74,
            resetAfterSeconds: 593_588,
            limitWindowSeconds: 604_800,
            usedPercent: 26
        )
        configuration.codexUsage.lastResult = .success(quota)
        let key = try #require(DeckGridLayout.h200Prototype.keys.first { $0.id == 3 })

        let display = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )

        #expect(display.title == "74%")
        #expect(display.subtitle == "6天 20:53")
        let expectedQuotaBar = try #require(UsageQuotaBar(quota: quota))
        #expect(display.codexUsageButtonContent == CodexUsageButtonContent(
            accountNickname: nil,
            percentageText: "74%",
            resetLabelText: "下次重设",
            resetAfterText: "6天 20:53",
            percentageColor: .yellow,
            resetAfterColor: .green,
            quotaBar: expectedQuotaBar
        ))

        configuration.codexUsage.accountNickname = "  主账号  "
        let namedDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(namedDisplay.codexUsageButtonContent?.accountNickname == "主账号")

        configuration.codexUsage.accountNickname = " \n "
        let blankNamedDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(blankNamedDisplay.codexUsageButtonContent?.accountNickname == nil)

        configuration.codexUsage.resetDisplayMode = .resetTime
        let resetTimeQuota = CodexUsageQuota(
            remainingPercent: 74,
            resetAfterSeconds: 593_588,
            resetAt: 1_800_000_000,
            limitWindowSeconds: 604_800,
            usedPercent: 26
        )
        configuration.codexUsage.lastResult = .success(resetTimeQuota)
        let resetTimeDisplay = DeckKeyDisplay(
            key: key,
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        #expect(
            resetTimeDisplay.codexUsageButtonContent?.resetAfterText
                == resetTimeQuota.resetAtText()
        )
    }

    @Test func codexUsageColorModesUseStrictFiveAndNinetyFivePercentThresholds() {
        #expect(CodexUsageColorMode.highIsRed.metricColor(for: 96) == .red)
        #expect(CodexUsageColorMode.highIsRed.metricColor(for: 95) == .yellow)
        #expect(CodexUsageColorMode.highIsRed.metricColor(for: 5) == .yellow)
        #expect(CodexUsageColorMode.highIsRed.metricColor(for: 4) == .green)

        #expect(CodexUsageColorMode.lowIsRed.metricColor(for: 96) == .green)
        #expect(CodexUsageColorMode.lowIsRed.metricColor(for: 95) == .yellow)
        #expect(CodexUsageColorMode.lowIsRed.metricColor(for: 5) == .yellow)
        #expect(CodexUsageColorMode.lowIsRed.metricColor(for: 4) == .red)
    }

    @Test func codexUsageTimeColorsUseRemainingTimeVersusUsageRatio() {
        #expect(CodexUsageColorMode.highIsRed.resetTimeMetricColor(for: 0.89) == .red)
        #expect(CodexUsageColorMode.highIsRed.resetTimeMetricColor(for: 0.9) == .yellow)
        #expect(CodexUsageColorMode.highIsRed.resetTimeMetricColor(for: 1.1) == .yellow)
        #expect(CodexUsageColorMode.highIsRed.resetTimeMetricColor(for: 1.11) == .green)

        #expect(CodexUsageColorMode.lowIsRed.resetTimeMetricColor(for: 0.89) == .green)
        #expect(CodexUsageColorMode.lowIsRed.resetTimeMetricColor(for: 0.9) == .yellow)
        #expect(CodexUsageColorMode.lowIsRed.resetTimeMetricColor(for: 1.1) == .yellow)
        #expect(CodexUsageColorMode.lowIsRed.resetTimeMetricColor(for: 1.11) == .red)

        let quota = CodexUsageQuota(
            remainingPercent: 75,
            resetAfterSeconds: 151_200,
            limitWindowSeconds: 604_800,
            usedPercent: 25
        )
        #expect(quota.remainingTimeVsUsage == 1)
    }

    @Test func codexUsageRendererUsesMetricColorPresetWhenQuotaBarIsUnavailable() throws {
        let layout = DeckGridLayout.h200Prototype
        var configuration = DeckKeyConfiguration(function: .codexUsage)
        configuration.codexUsage.colorMode = .highIsRed
        configuration.codexUsage.lastResult = .success(CodexUsageQuota(
            remainingPercent: 4,
            resetAfterSeconds: 0,
            limitWindowSeconds: 604_800,
            usedPercent: 96
        ))
        let display = DeckKeyDisplay(
            key: layout.keys[0],
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))

        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 0..<image.pixelsWide,
            yRange: 0..<image.pixelsHigh
        ) { color in
            color.redComponent > 0.75
                && color.greenComponent < 0.35
                && color.blueComponent < 0.35
        })
        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 0..<image.pixelsWide,
            yRange: 0..<image.pixelsHigh
        ) { color in
            color.redComponent < 0.35
                && color.greenComponent > 0.65
                && color.blueComponent < 0.45
        })
    }

    @Test func zcodeDualWindowRendererDrawsBothWindowColorsWithLongNickname() throws {
        let layout = DeckGridLayout.h200Prototype
        var configuration = DeckKeyConfiguration(function: .zcodeUsage)
        configuration.codexUsage.accountNickname = "这是一个需要自动缩小字号的很长工作账号名称"
        configuration.codexUsage.colorMode = .lowIsRed
        configuration.codexUsage.lastResult = .success(UsageQuotaSnapshot(quotas: [
            CodexUsageQuota(
                window: .fiveHours,
                remainingPercent: 100,
                resetAfterSeconds: 3_600,
                resetAt: 1_800_000_000,
                limitWindowSeconds: 18_000,
                usedPercent: 0
            ),
            CodexUsageQuota(
                window: .sevenDays,
                remainingPercent: 0,
                resetAfterSeconds: 86_400,
                resetAt: 1_800_086_400,
                limitWindowSeconds: 604_800,
                usedPercent: 100
            ),
        ]))
        let display = DeckKeyDisplay(
            key: layout.keys[0],
            configuration: configuration,
            isSelected: false,
            isPressed: false
        )
        let png = try H200ButtonIconRenderer().pngData(for: display)
        let image = try #require(NSBitmapImageRep(data: png))

        #expect(image.pixelsWide == display.devicePixelSize.width)
        #expect(image.pixelsHigh == display.devicePixelSize.height)
        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 0..<image.pixelsWide,
            yRange: 0..<image.pixelsHigh
        ) { color in
            color.redComponent < 0.35
                && color.greenComponent > 0.65
                && color.blueComponent < 0.45
        })
        #expect(Self.bitmapContainsPixel(
            in: image,
            xRange: 0..<image.pixelsWide,
            yRange: 0..<image.pixelsHigh
        ) { color in
            color.redComponent > 0.75
                && color.greenComponent < 0.35
                && color.blueComponent < 0.35
        })
    }

    @Test func codexUsageResetTimeKeepsHoursBelowOneHourAndClampsNegativeValues() {
        let multipleDays = CodexUsageQuota(
            remainingPercent: 100,
            resetAfterSeconds: 2 * 86_400 + 3 * 3_600 + 4 * 60,
            limitWindowSeconds: 604_800,
            usedPercent: 0
        )
        let belowOneHour = CodexUsageQuota(
            remainingPercent: 100,
            resetAfterSeconds: 3_599,
            limitWindowSeconds: 604_800,
            usedPercent: 0
        )
        let negative = CodexUsageQuota(
            remainingPercent: 100,
            resetAfterSeconds: -1,
            limitWindowSeconds: 604_800,
            usedPercent: 0
        )

        #expect(multipleDays.resetAfterText == "2天 3:04")
        #expect(belowOneHour.resetAfterText == "0:59")
        #expect(negative.resetAfterText == "0:00")
    }

    @Test func codexUsageAbsoluteResetTimeUsesMonthDayHourMinuteFormat() throws {
        let quota = CodexUsageQuota(
            remainingPercent: 50,
            resetAfterSeconds: 3_600,
            resetAt: 0,
            limitWindowSeconds: 18_000,
            usedPercent: 50
        )
        let utc = try #require(TimeZone(secondsFromGMT: 0))

        #expect(quota.resetAtText(timeZone: utc) == "1/1 0:00")
        #expect(CodexUsageResetDisplayMode.remainingTime.text(for: quota) == "1:00")
        #expect(CodexUsageResetDisplayMode.resetTime.title == "重置时间")
    }

    @MainActor
    @Test func codexUsageRefreshesOnPressAndUsesSelectedAutomaticInterval() async throws {
        let first = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 90,
            resetAfterSeconds: 600,
            limitWindowSeconds: 18_000,
            usedPercent: 10
        ))
        let second = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 89,
            resetAfterSeconds: 540,
            limitWindowSeconds: 18_000,
            usedPercent: 11
        ))
        let third = CodexUsageResult.success(CodexUsageQuota(
            remainingPercent: 88,
            resetAfterSeconds: 480,
            limitWindowSeconds: 18_000,
            usedPercent: 12
        ))
        let fetcher = FakeCodexUsageFetcher(
            results: [first, second, third],
            defaultResult: third
        )
        let layout = DeckGridLayout.h200Prototype
        var loadedState = DeckGridInteractionState(layout: layout)
        loadedState.assign(.codexUsage, to: 3)
        loadedState.setCodexUsageConfiguration(
            DeckKeyCodexUsageConfiguration(
                authFilePath: "/Users/test/.codex/auth.json",
                bookmarkData: Data("bookmark".utf8),
                refreshIntervalMinutes: 60
            ),
            for: 3
        )
        let syncer = FakeH200DeckSyncer()
        let configurationStore = FakeDeckConfigurationStore(loadedState: loadedState)
        let model = H200ConnectionModel(
            discovery: FakeH200Discovery(results: [.connected(Self.protocolInterfaceIdentity())]),
            syncer: syncer,
            configurationStore: configurationStore,
            codexUsageFetcher: fetcher,
            codexUsageRefreshMinuteDuration: 0.02
        )

        model.checkOnLaunch()
        try await Self.waitUntil {
            fetcher.requestCount == 1
                && model.interactionState.codexUsageConfiguration(for: 3).lastResult == first
        }

        syncer.emitInput(H200InputEvent(state: 1, index: 2, type: .button, action: .press))
        syncer.emitInput(H200InputEvent(state: 0, index: 2, type: .button, action: .release))
        try await Self.waitUntil {
            fetcher.requestCount == 2
                && model.interactionState.codexUsageConfiguration(for: 3).lastResult == second
        }

        model.setSelectedCodexUsageRefreshIntervalMinutes(1)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).refreshIntervalMinutes == 1)
        #expect(configurationStore.savedStates.last?.codexUsageConfiguration(for: 3).refreshIntervalMinutes == 1)

        model.setSelectedCodexUsageColorMode(.highIsRed)
        #expect(model.interactionState.codexUsageConfiguration(for: 3).colorMode == .highIsRed)
        #expect(configurationStore.savedStates.last?.codexUsageConfiguration(for: 3).colorMode == .highIsRed)

        model.setSelectedCodexUsageAccountNickname("主账号")
        #expect(model.interactionState.codexUsageConfiguration(for: 3).accountNickname == "主账号")
        #expect(configurationStore.savedStates.last?.codexUsageConfiguration(for: 3).accountNickname == "主账号")

        model.setSelectedCodexUsageResetDisplayMode(.resetTime)
        #expect(
            model.interactionState.codexUsageConfiguration(for: 3).resetDisplayMode == .resetTime
        )
        #expect(
            configurationStore.savedStates.last?.codexUsageConfiguration(for: 3).resetDisplayMode
                == .resetTime
        )

        try await Self.waitUntil {
            fetcher.requestCount >= 3
                && model.interactionState.codexUsageConfiguration(for: 3).lastResult == third
        }
    }

    private static func inputReport(state: UInt8, index: UInt8, type: UInt8, action: UInt8) -> Data {
        var report = Data()
        report.append(0x7c)
        report.append(0x7c)
        report.appendUInt16BE(H200Command.inButton)
        report.appendUInt32LE(4)
        report.append(state)
        report.append(index)
        report.append(type)
        report.append(action)
        report.append(Data(repeating: 0, count: H200DeviceTarget.reportSize - report.count))
        return report
    }

    private static func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<60 {
            if condition() {
                return
            }

            try await Task.sleep(nanoseconds: 50_000_000)
        }

        #expect(condition())
    }

    private static func hasSyncedDisplayTitle(_ title: String, for keyID: Int, syncer: FakeH200DeckSyncer) -> Bool {
        let sentDisplayMatches = syncer.sentDisplays.contains { displays in
            displays.contains { $0.id == keyID && $0.title == title }
        }
        let partialDisplayMatches = syncer.partialDisplays.contains { displays in
            displays.contains { $0.id == keyID && $0.title == title }
        }

        return sentDisplayMatches || partialDisplayMatches
    }

    private static func folderConfiguration(
        path: String,
        bookmarkData: Data? = Data("bookmark".utf8),
        name: String = "",
        backgroundPNGData: Data? = nil
    ) -> DeckKeyOpenFolderConfiguration {
        DeckKeyOpenFolderConfiguration(
            path: path,
            bookmarkData: bookmarkData,
            name: name,
            backgroundPNGData: backgroundPNGData
        )
    }

    private static func fileConfiguration(
        path: String,
        bookmarkData: Data? = Data("bookmark".utf8),
        name: String = "",
        iconPNGData: Data? = nil,
        blurredIconPNGData: Data? = nil,
        usesBlurredIcon: Bool = false
    ) -> DeckKeyOpenFileConfiguration {
        DeckKeyOpenFileConfiguration(
            path: path,
            bookmarkData: bookmarkData,
            name: name,
            iconPNGData: iconPNGData,
            blurredIconPNGData: blurredIconPNGData,
            usesBlurredIcon: usesBlurredIcon
        )
    }

    private static func solidColorIconPNGData(color: NSColor) -> Data {
        let pixelSize = 64
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            Issue.record("无法创建测试图标位图")
            return Data()
        }

        rep.size = NSSize(width: pixelSize, height: pixelSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize).fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            Issue.record("无法编码测试图标 PNG")
            return Data()
        }
        return pngData
    }

    private static func twoToneIconImage(size: NSSize = NSSize(width: 80, height: 40)) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.systemRed.setFill()
        NSRect(x: 0, y: 0, width: size.width / 2, height: size.height).fill()
        NSColor.systemBlue.setFill()
        NSRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height).fill()
        image.unlockFocus()
        return image
    }

    private static func sub2APICapacityItem(
        groupID: Int,
        groupName: String,
        availableConcurrency: Int
    ) -> Sub2APICapacityItem {
        Sub2APICapacityItem(
            groupID: groupID,
            groupName: groupName,
            groupPlatform: "claude",
            concurrencyUsed: 0,
            concurrencyMax: availableConcurrency,
            sessionsUsed: 0,
            sessionsMax: 0,
            rpmUsed: 0,
            rpmMax: 0
        )
    }

    /// Runtime 夹具使用受支持的认证载荷，请求断言仍核对实际发送的 access token。
    private static func sub2APIAuthJSON(accessToken: String) -> String {
        #"{"access_token":"\#(accessToken)","refresh_token":"refresh-token","expires_at":"4102444800000"}"#
    }

    private static func mihoyoRole(game: MihoyoGame, uid: String = "100000001") -> MihoyoBoundRole {
        MihoyoBoundRole(
            game: game,
            gameBiz: game.rawValue,
            gameUID: uid,
            region: "cn_gf01",
            nickname: game.shortDisplayName,
            level: 60
        )
    }

    private static func mihoyoStatus(
        game: MihoyoGame,
        currentStamina: Int = 160,
        maxStamina: Int = 200,
        dailyCurrent: Int = 4,
        dailyMax: Int = 4
    ) -> MihoyoDailyStatus {
        let staminaName: String
        let dailyName: String
        switch game {
        case .genshin:
            staminaName = "树脂"
            dailyName = "每日委托"
        case .starRail:
            staminaName = "开拓力"
            dailyName = "每日实训"
        case .zenlessZoneZero:
            staminaName = "电量"
            dailyName = "活跃度"
        }

        return MihoyoDailyStatus(
            game: game,
            role: mihoyoRole(game: game),
            staminaName: staminaName,
            currentStamina: currentStamina,
            maxStamina: maxStamina,
            staminaRecoverSeconds: 0,
            dailyName: dailyName,
            dailyCurrent: dailyCurrent,
            dailyMax: dailyMax,
            dailyDone: dailyCurrent == dailyMax,
            source: .record
        )
    }

    private static func mihoyoSession(accountID: String = "100001") -> MihoyoLoginSession {
        MihoyoLoginSession(
            accountID: accountID,
            stokenV2: "v2_test-token",
            mid: "mid",
            deviceID: "device-id"
        )
    }
}

private final class FakeH200DeckSyncer: H200DeckSyncing, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [H200DeckSyncResult]
    private var brightnessResults: [H200DeckSyncFailure?]
    private var storedSentDisplays: [[DeckKeyDisplay]] = []
    private var storedPartialDisplays: [[DeckKeyDisplay]] = []
    private var storedBrightnessPercents: [Int] = []
    private var storedColorTemperatures: [Double?] = []
    private var storedSmallWindowModes: [H200SmallWindowMode] = []
    private var storedInternalRefreshPausedValues: [Bool] = []
    private var inputHandler: H200InputHandler?
    private let packageDelayNanoseconds: UInt64
    private let brightnessDelayNanoseconds: UInt64

    var sentDisplays: [[DeckKeyDisplay]] {
        locked { storedSentDisplays }
    }

    var partialDisplays: [[DeckKeyDisplay]] {
        locked { storedPartialDisplays }
    }

    var brightnessPercents: [Int] {
        locked { storedBrightnessPercents }
    }

    var colorTemperatures: [Double?] {
        locked { storedColorTemperatures }
    }

    var smallWindowModes: [H200SmallWindowMode] {
        locked { storedSmallWindowModes }
    }

    var internalRefreshPausedValues: [Bool] {
        locked { storedInternalRefreshPausedValues }
    }

    init(
        results: [H200DeckSyncResult] = [],
        brightnessFailures: [H200DeckSyncFailure] = [],
        brightnessResults: [H200DeckSyncFailure?]? = nil,
        packageDelayNanoseconds: UInt64 = 0,
        brightnessDelayNanoseconds: UInt64 = 0
    ) {
        self.results = results
        self.brightnessResults = brightnessResults ?? brightnessFailures.map { Optional.some($0) }
        self.packageDelayNanoseconds = packageDelayNanoseconds
        self.brightnessDelayNanoseconds = brightnessDelayNanoseconds
    }

    func sendStartupPackage(displays: [DeckKeyDisplay]) -> H200DeckSyncResult {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        sleepIfNeeded(packageDelayNanoseconds)
        let result = locked {
            storedSentDisplays.append(displays)

            guard !results.isEmpty else {
                return H200DeckSyncResult.success(H200DeckSyncSummary(
                    payloadByteCount: displays.count,
                    packetCount: 1,
                    displayCount: displays.count
                ))
            }

            return results.removeFirst()
        }

        return result.withElapsedNanoseconds(DispatchTime.now().uptimeNanoseconds - startedAt)
    }

    func sendPartialPackage(displays: [DeckKeyDisplay]) -> H200DeckSyncResult {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        sleepIfNeeded(packageDelayNanoseconds)
        let result = locked {
            storedPartialDisplays.append(displays)
            if let smallWindowMode = H200SmallWindowMode.modeIfPresent(in: displays) {
                storedSmallWindowModes.append(smallWindowMode)
            }

            return H200DeckSyncResult.success(H200DeckSyncSummary(
                payloadByteCount: displays.count,
                packetCount: 1,
                displayCount: displays.count
            ))
        }

        return result.withElapsedNanoseconds(DispatchTime.now().uptimeNanoseconds - startedAt)
    }

    func setBrightness(percent: Int) -> H200DeckCommandResult {
        sleepIfNeeded(brightnessDelayNanoseconds)

        let error = locked {
            storedBrightnessPercents.append(percent)
            guard !brightnessResults.isEmpty else {
                return H200DeckSyncFailure?.none
            }

            return brightnessResults.removeFirst()
        }

        if let error {
            return .failure(error, elapsedNanoseconds: brightnessDelayNanoseconds)
        }

        return .success(elapsedNanoseconds: brightnessDelayNanoseconds)
    }

    func setColorTemperature(kelvin: Double?) {
        locked {
            storedColorTemperatures.append(kelvin)
        }
    }

    func setInternalRefreshPaused(_ paused: Bool) {
        locked {
            storedInternalRefreshPausedValues.append(paused)
        }
    }

    func setInputHandler(_ handler: H200InputHandler?) {
        locked {
            inputHandler = handler
        }
    }

    func emitInput(_ event: H200InputEvent) {
        let handler = locked { inputHandler }
        handler?(event)
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func sleepIfNeeded(_ nanoseconds: UInt64) {
        guard nanoseconds > 0 else {
            return
        }

        Thread.sleep(forTimeInterval: Double(nanoseconds) / 1_000_000_000)
    }
}

private extension H200DeckSyncResult {
    func withElapsedNanoseconds(_ elapsedNanoseconds: UInt64) -> H200DeckSyncResult {
        switch self {
        case let .success(summary):
            return .success(H200DeckSyncSummary(
                payloadByteCount: summary.payloadByteCount,
                packetCount: summary.packetCount,
                displayCount: summary.displayCount,
                elapsedNanoseconds: elapsedNanoseconds
            ))
        case let .failure(error, _):
            return .failure(error, elapsedNanoseconds: elapsedNanoseconds)
        }
    }
}

private struct FakeH200ButtonIconRenderer: H200ButtonIconRendering {
    func pngData(
        for display: DeckKeyDisplay,
        colorTemperatureKelvin: Double?
    ) throws -> Data {
        Data([0x89, 0x50, 0x4e, 0x47, UInt8(display.id)])
    }
}

private struct FailingH200ButtonIconRenderer: H200ButtonIconRendering {
    func pngData(
        for display: DeckKeyDisplay,
        colorTemperatureKelvin: Double?
    ) throws -> Data {
        throw H200ButtonIconRenderError.cannotEncodePNG
    }
}

private final class FakeH200Discovery: H200Discovering, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [H200DiscoveryResult]

    init(results: [H200DiscoveryResult]) {
        self.results = results
    }

    func discoverH200() -> H200DiscoveryResult {
        locked {
            guard !results.isEmpty else {
                return .notConnected
            }

            return results.removeFirst()
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private struct FakeCodexAuthFileLoader: CodexAuthFileLoading {
    let result: CodexAuthFileLoadResult

    func loadAuthData(
        configuration: DeckKeyCodexUsageConfiguration
    ) -> CodexAuthFileLoadResult {
        result
    }
}

private struct FakeZcodeConfigurationFileLoader: ZcodeConfigurationFileLoading {
    let result: CodexAuthFileLoadResult

    func loadConfigurationData(
        configuration: DeckKeyCodexUsageConfiguration
    ) -> CodexAuthFileLoadResult {
        result
    }
}

private struct FakeAntigravityTokenLoader: AntigravityTokenLoading {
    let result: AntigravityTokenLoadResult

    func loadStoredToken() -> AntigravityTokenLoadResult {
        result
    }
}

private final class FakeAntigravityTokenStore: AntigravityTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var currentToken: AntigravityStoredToken?
    private var savedTokens: [AntigravityStoredToken] = []
    private var deleteCount = 0

    init(initial: AntigravityStoredToken? = nil) {
        currentToken = initial
    }

    var saved: [AntigravityStoredToken] {
        lock.lock()
        defer { lock.unlock() }
        return savedTokens
    }

    var deletes: Int {
        lock.lock()
        defer { lock.unlock() }
        return deleteCount
    }

    func loadToken() -> AntigravityStoredToken? {
        lock.lock()
        defer { lock.unlock() }
        return currentToken
    }

    func saveToken(_ token: AntigravityStoredToken) {
        lock.lock()
        defer { lock.unlock() }
        currentToken = token
        savedTokens.append(token)
    }

    func deleteToken() {
        lock.lock()
        defer { lock.unlock() }
        currentToken = nil
        deleteCount += 1
    }
}

/// URLProtocol 收到的请求会把 httpBody 转成 httpBodyStream，读取时需要还原。
private func recordedRequestBody(of request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else {
        return nil
    }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufferSize = 4_096
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let bytesRead = stream.read(buffer, maxLength: bufferSize)
        guard bytesRead > 0 else {
            break
        }
        data.append(buffer, count: bytesRead)
    }
    return data.isEmpty ? nil : data
}

private final class FakeZcodeUsageFetcher: ZcodeUsageFetching, @unchecked Sendable {
    private let lock = NSLock()
    private let result: CodexUsageResult
    private var storedRequestCount = 0

    init(result: CodexUsageResult) {
        self.result = result
    }

    var requestCount: Int {
        locked { storedRequestCount }
    }

    func fetchUsage(configuration: DeckKeyCodexUsageConfiguration) async -> CodexUsageResult {
        locked { storedRequestCount += 1 }
        return result
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class DelayedCodexUsageFetcher: CodexUsageFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CodexUsageResult, Never>?
    private var storedRequestCount = 0

    var requestCount: Int {
        locked { storedRequestCount }
    }

    func fetchUsage(configuration: DeckKeyCodexUsageConfiguration) async -> CodexUsageResult {
        await withCheckedContinuation { continuation in
            locked {
                storedRequestCount += 1
                self.continuation = continuation
            }
        }
    }

    func complete(with result: CodexUsageResult) {
        let pending = locked {
            let pending = continuation
            continuation = nil
            return pending
        }
        pending?.resume(returning: result)
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeCodexUsageFetcher: CodexUsageFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [CodexUsageResult]
    private let defaultResult: CodexUsageResult
    private var storedRequestCount = 0

    var requestCount: Int {
        locked { storedRequestCount }
    }

    init(results: [CodexUsageResult], defaultResult: CodexUsageResult) {
        self.results = results
        self.defaultResult = defaultResult
    }

    func fetchUsage(configuration: DeckKeyCodexUsageConfiguration) async -> CodexUsageResult {
        locked {
            storedRequestCount += 1
            guard !results.isEmpty else {
                return defaultResult
            }
            return results.removeFirst()
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeSub2APIFetcher: Sub2APIFetching, @unchecked Sendable {
    struct Request: Equatable {
        let baseURL: String
        let targetGroupID: Int
        let bearerKey: String
    }

    struct GroupListRequest: Equatable {
        let baseURL: String
        let bearerKey: String
    }

    struct BalanceRequest: Equatable {
        let baseURL: String
        let bearerKey: String
    }

    struct DailyCostRequest: Equatable {
        let baseURL: String
        let timezoneID: String
        let bearerKey: String
    }

    struct RefreshRequest: Equatable {
        let baseURL: String
        let refreshToken: String
    }

    private let lock = NSLock()
    private var results: [Sub2APICapacityResult]
    private let defaultResult: Sub2APICapacityResult
    private var groupListResults: [Sub2APIGroupListResult]
    private let defaultGroupListResult: Sub2APIGroupListResult
    private var balanceResults: [Sub2APIBalanceResult]
    private let defaultBalanceResult: Sub2APIBalanceResult
    private var dailyCostResults: [Sub2APIDailyCostResult]
    private let defaultDailyCostResult: Sub2APIDailyCostResult
    private var dailyCostFetchDelaySequenceNanoseconds: [UInt64?]
    private var refreshResults: [Sub2APIAuthInfo?]
    private let fetchDelayNanoseconds: UInt64?
    private let groupListFetchDelayNanoseconds: UInt64?
    private var storedRequests: [Request] = []
    private var storedGroupListRequests: [GroupListRequest] = []
    private var storedBalanceRequests: [BalanceRequest] = []
    private var storedDailyCostRequests: [DailyCostRequest] = []
    private var storedRefreshRequests: [RefreshRequest] = []

    var requests: [Request] {
        locked { storedRequests }
    }

    var groupListRequests: [GroupListRequest] {
        locked { storedGroupListRequests }
    }

    var balanceRequests: [BalanceRequest] {
        locked { storedBalanceRequests }
    }

    var dailyCostRequests: [DailyCostRequest] {
        locked { storedDailyCostRequests }
    }

    var refreshRequests: [RefreshRequest] {
        locked { storedRefreshRequests }
    }

    init(
        results: [Sub2APICapacityResult] = [],
        defaultResult: Sub2APICapacityResult = .networkError("未配置响应"),
        groupListResults: [Sub2APIGroupListResult] = [],
        defaultGroupListResult: Sub2APIGroupListResult = .networkError("未配置响应"),
        balanceResults: [Sub2APIBalanceResult] = [],
        defaultBalanceResult: Sub2APIBalanceResult = .networkError("未配置响应"),
        dailyCostResults: [Sub2APIDailyCostResult] = [],
        defaultDailyCostResult: Sub2APIDailyCostResult = .networkError("未配置响应"),
        dailyCostFetchDelaySequenceNanoseconds: [UInt64?] = [],
        refreshResults: [Sub2APIAuthInfo?] = [],
        fetchDelayNanoseconds: UInt64? = nil,
        groupListFetchDelayNanoseconds: UInt64? = nil
    ) {
        self.results = results
        self.defaultResult = defaultResult
        self.groupListResults = groupListResults
        self.defaultGroupListResult = defaultGroupListResult
        self.balanceResults = balanceResults
        self.defaultBalanceResult = defaultBalanceResult
        self.dailyCostResults = dailyCostResults
        self.defaultDailyCostResult = defaultDailyCostResult
        self.dailyCostFetchDelaySequenceNanoseconds = dailyCostFetchDelaySequenceNanoseconds
        self.refreshResults = refreshResults
        self.fetchDelayNanoseconds = fetchDelayNanoseconds
        self.groupListFetchDelayNanoseconds = groupListFetchDelayNanoseconds
    }

    func fetchCapacitySummary(baseURL: String, targetGroupID: Int, bearerKey: String) async -> Sub2APICapacityResult {
        let result = locked {
            storedRequests.append(Request(baseURL: baseURL, targetGroupID: targetGroupID, bearerKey: bearerKey))
            guard !results.isEmpty else {
                return defaultResult
            }

            return results.removeFirst()
        }
        if let fetchDelayNanoseconds {
            try? await Task.sleep(nanoseconds: fetchDelayNanoseconds)
        }

        return result
    }

    func fetchCapacityGroups(baseURL: String, bearerKey: String) async -> Sub2APIGroupListResult {
        let result = locked {
            storedGroupListRequests.append(GroupListRequest(baseURL: baseURL, bearerKey: bearerKey))
            guard !groupListResults.isEmpty else {
                return defaultGroupListResult
            }

            return groupListResults.removeFirst()
        }
        if let groupListFetchDelayNanoseconds {
            try? await Task.sleep(nanoseconds: groupListFetchDelayNanoseconds)
        }

        return result
    }

    func fetchBalance(baseURL: String, bearerKey: String) async -> Sub2APIBalanceResult {
        locked {
            storedBalanceRequests.append(BalanceRequest(baseURL: baseURL, bearerKey: bearerKey))
            guard !balanceResults.isEmpty else { return defaultBalanceResult }
            return balanceResults.removeFirst()
        }
    }

    func fetchDailyCost(
        baseURL: String,
        timezoneID: String,
        bearerKey: String
    ) async -> Sub2APIDailyCostResult {
        let (result, delay) = locked {
            storedDailyCostRequests.append(.init(
                baseURL: baseURL,
                timezoneID: timezoneID,
                bearerKey: bearerKey
            ))
            let result = dailyCostResults.isEmpty ? defaultDailyCostResult : dailyCostResults.removeFirst()
            let delay = dailyCostFetchDelaySequenceNanoseconds.isEmpty
                ? nil : dailyCostFetchDelaySequenceNanoseconds.removeFirst()
            return (result, delay)
        }
        if let delay { try? await Task.sleep(nanoseconds: delay) }
        return result
    }

    func refreshBearerToken(baseURL: String, refreshToken: String) async -> Sub2APIAuthInfo? {
        locked {
            storedRefreshRequests.append(RefreshRequest(
                baseURL: baseURL,
                refreshToken: refreshToken
            ))
            guard !refreshResults.isEmpty else {
                return nil
            }
            return refreshResults.removeFirst()
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeNewAPIFetcher: NewAPIFetching, @unchecked Sendable {
    struct Request: Equatable {
        let baseURL: String
        let modelName: String
    }

    private let lock = NSLock()
    private var results: [NewAPIModelAvailabilityResult]
    private var resultsByModelName: [String: NewAPIModelAvailabilityResult]
    private let defaultResult: NewAPIModelAvailabilityResult
    private let fetchDelayNanoseconds: UInt64?
    private var storedRequests: [Request] = []

    var requests: [Request] { locked { storedRequests } }

    init(
        results: [NewAPIModelAvailabilityResult] = [],
        resultsByModelName: [String: NewAPIModelAvailabilityResult] = [:],
        defaultResult: NewAPIModelAvailabilityResult = .networkError("未配置响应"),
        fetchDelayNanoseconds: UInt64? = nil
    ) {
        self.results = results
        self.resultsByModelName = resultsByModelName
        self.defaultResult = defaultResult
        self.fetchDelayNanoseconds = fetchDelayNanoseconds
    }

    func fetchModelAvailability(baseURL: String, modelName: String) async -> NewAPIModelAvailabilityResult {
        let result = locked {
            storedRequests.append(Request(baseURL: baseURL, modelName: modelName))
            if let result = resultsByModelName.removeValue(forKey: modelName) {
                return result
            }
            return results.isEmpty ? defaultResult : results.removeFirst()
        }
        if let fetchDelayNanoseconds {
            try? await Task.sleep(nanoseconds: fetchDelayNanoseconds)
        }
        return result
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeNewAPIBalanceFetcher: NewAPIBalanceFetching, @unchecked Sendable {
    struct Request: Equatable {
        let baseURL: String
        let apiKey: String
    }

    private let lock = NSLock()
    private var results: [NewAPIBalanceResult]
    private let defaultResult: NewAPIBalanceResult
    private let fetchDelayNanoseconds: UInt64?
    private var storedRequests: [Request] = []

    var requests: [Request] { locked { storedRequests } }

    init(
        results: [NewAPIBalanceResult] = [],
        defaultResult: NewAPIBalanceResult = .networkError("未配置响应"),
        fetchDelayNanoseconds: UInt64? = nil
    ) {
        self.results = results
        self.defaultResult = defaultResult
        self.fetchDelayNanoseconds = fetchDelayNanoseconds
    }

    func fetchBalance(baseURL: String, apiKey: String) async -> NewAPIBalanceResult {
        let result = locked {
            storedRequests.append(Request(baseURL: baseURL, apiKey: apiKey))
            return results.isEmpty ? defaultResult : results.removeFirst()
        }
        if let fetchDelayNanoseconds {
            try? await Task.sleep(nanoseconds: fetchDelayNanoseconds)
        }
        return result
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeWebPageMetadataFetcher: WebPageMetadataFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [WebPageMetadata]
    private let defaultResult: WebPageMetadata?
    private let fetchDelayNanoseconds: UInt64?
    private var fetchDelaySequenceNanoseconds: [UInt64?]
    private var storedRequests: [String] = []

    var requests: [String] {
        locked { storedRequests }
    }

    init(
        results: [WebPageMetadata] = [],
        defaultResult: WebPageMetadata? = nil,
        fetchDelayNanoseconds: UInt64? = nil,
        fetchDelaySequenceNanoseconds: [UInt64?] = []
    ) {
        self.results = results
        self.defaultResult = defaultResult
        self.fetchDelayNanoseconds = fetchDelayNanoseconds
        self.fetchDelaySequenceNanoseconds = fetchDelaySequenceNanoseconds
    }

    func fetchMetadata(for urlString: String) async -> WebPageMetadata? {
        let (result, delayNanoseconds) = locked {
            storedRequests.append(urlString)
            let delayNanoseconds = fetchDelaySequenceNanoseconds.isEmpty
                ? fetchDelayNanoseconds
                : fetchDelaySequenceNanoseconds.removeFirst()
            guard !results.isEmpty else {
                return (defaultResult, delayNanoseconds)
            }

            return (results.removeFirst(), delayNanoseconds)
        }
        if let delayNanoseconds {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }

        return result
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeDeckConfigurationStore: DeckConfigurationStoring {
    private let loadedState: DeckGridInteractionState?
    private let loadedBrightnessPercent: Int?
    private let loadedFollowsBuiltInDisplayBrightness: Bool
    private(set) var savedStates: [DeckGridInteractionState] = []
    private(set) var savedBrightnessPercents: [Int] = []
    private(set) var savedFollowsBuiltInDisplayBrightness: [Bool] = []
    private let saveResult: DeckConfigurationSaveResult

    init(
        loadedState: DeckGridInteractionState? = nil,
        loadedBrightnessPercent: Int? = nil,
        loadedFollowsBuiltInDisplayBrightness: Bool = false,
        saveResult: DeckConfigurationSaveResult = .success
    ) {
        self.loadedState = loadedState
        self.loadedBrightnessPercent = loadedBrightnessPercent
        self.loadedFollowsBuiltInDisplayBrightness = loadedFollowsBuiltInDisplayBrightness
        self.saveResult = saveResult
    }

    func loadInteractionState(for layout: DeckGridLayout) -> DeckGridInteractionState? {
        loadedState
    }

    @discardableResult
    func saveInteractionState(_ state: DeckGridInteractionState, for layout: DeckGridLayout) -> DeckConfigurationSaveResult {
        savedStates.append(state)
        return saveResult
    }

    func loadBrightnessPercent() -> Int? {
        loadedBrightnessPercent
    }

    func saveBrightnessPercent(_ percent: Int) {
        savedBrightnessPercents.append(percent)
    }

    func loadFollowsBuiltInDisplayBrightness() -> Bool {
        loadedFollowsBuiltInDisplayBrightness
    }

    func saveFollowsBuiltInDisplayBrightness(_ follows: Bool) {
        savedFollowsBuiltInDisplayBrightness.append(follows)
    }
}

@MainActor
private final class FakeBuiltInDisplayBrightnessReader: BuiltInDisplayBrightnessReading {
    var brightness: Double?

    init(brightness: Double?) {
        self.brightness = brightness
    }

    func currentBrightness() -> Double? {
        brightness
    }
}

@MainActor
private final class FakeNightShiftStateReader: NightShiftStateReading {
    var state: NightShiftState?

    init(state: NightShiftState?) {
        self.state = state
    }

    func currentState() -> NightShiftState? {
        state
    }
}

private final class FakeMihoyoGameService: MihoyoGameServicing, @unchecked Sendable {
    struct FetchRequest: Equatable {
        let game: MihoyoGame
        let session: MihoyoLoginSession
    }

    private let lock = NSLock()
    private let createdQRCode: MihoyoQRLoginSession
    private var qrResults: [MihoyoQRCodeStatusResult]
    private var fetchResults: [MihoyoGameStatusResult]
    private let defaultFetchResult: MihoyoGameStatusResult
    private let fetchResultsByAccountID: [String: MihoyoGameStatusResult]
    private let fetchDelayNanoseconds: UInt64?
    private var storedQueryRequests: [MihoyoQRLoginSession] = []
    private var storedFetchRequests: [FetchRequest] = []

    var queryRequests: [MihoyoQRLoginSession] {
        locked { storedQueryRequests }
    }

    var fetchRequests: [FetchRequest] {
        locked { storedFetchRequests }
    }

    init(
        createdQRCode: MihoyoQRLoginSession = MihoyoQRLoginSession(ticket: "ticket", url: "https://example.com/login", deviceID: "device"),
        qrResults: [MihoyoQRCodeStatusResult] = [],
        fetchResults: [MihoyoGameStatusResult] = [],
        defaultFetchResult: MihoyoGameStatusResult = .networkError("未配置响应"),
        fetchResultsByAccountID: [String: MihoyoGameStatusResult] = [:],
        fetchDelayNanoseconds: UInt64? = nil
    ) {
        self.createdQRCode = createdQRCode
        self.qrResults = qrResults
        self.fetchResults = fetchResults
        self.defaultFetchResult = defaultFetchResult
        self.fetchResultsByAccountID = fetchResultsByAccountID
        self.fetchDelayNanoseconds = fetchDelayNanoseconds
    }

    func createQRCodeLogin() async throws -> MihoyoQRLoginSession {
        createdQRCode
    }

    func queryQRCodeLogin(_ session: MihoyoQRLoginSession) async throws -> MihoyoQRCodeStatusResult {
        locked {
            storedQueryRequests.append(session)
            guard !qrResults.isEmpty else {
                return .waitingForScan
            }

            return qrResults.removeFirst()
        }
    }

    func fetchDailyStatus(game: MihoyoGame, session: MihoyoLoginSession) async -> MihoyoGameStatusResult {
        let result = locked {
            storedFetchRequests.append(FetchRequest(game: game, session: session))
            if let result = fetchResultsByAccountID[session.accountID] {
                return result
            }

            guard !fetchResults.isEmpty else {
                return defaultFetchResult
            }

            return fetchResults.removeFirst()
        }

        if let fetchDelayNanoseconds {
            try? await Task.sleep(nanoseconds: fetchDelayNanoseconds)
        }

        return result
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class FakeMihoyoSessionStore: MihoyoSessionStoring {
    private let loadedSession: MihoyoLoginSession?
    private(set) var savedSessions: [MihoyoLoginSession] = []
    private(set) var clearCount = 0
    private let saveSucceeds: Bool

    init(loadedSession: MihoyoLoginSession? = nil, saveSucceeds: Bool = true) {
        self.loadedSession = loadedSession
        self.saveSucceeds = saveSucceeds
    }

    func loadSession() -> MihoyoLoginSession? {
        loadedSession
    }

    func saveSession(_ session: MihoyoLoginSession) -> Bool {
        guard saveSucceeds else {
            return false
        }
        savedSessions.append(session)
        return true
    }

    func clearSession() {
        clearCount += 1
    }
}

private final class FakeSub2APICredentialStore: Sub2APICredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var loadError: Sub2APICredentialStoreError?
    private var saveError: Sub2APICredentialStoreError?
    private var deleteError: Sub2APICredentialStoreError?
    private var bearerKeys: [String: String] = [:]
    private var deletedIDs: [String] = []
    private var loadedCredentialCount = 0
    private var savedCredentialCount = 0

    init(
        loadError: Sub2APICredentialStoreError? = nil,
        saveError: Sub2APICredentialStoreError? = nil,
        deleteError: Sub2APICredentialStoreError? = nil
    ) {
        self.loadError = loadError
        self.saveError = saveError
        self.deleteError = deleteError
    }

    var savedBearerKeys: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return bearerKeys
    }

    var deletedCredentialIDs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return deletedIDs
    }

    var saveCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return savedCredentialCount
    }

    var loadCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return loadedCredentialCount
    }

    func setLoadError(_ error: Sub2APICredentialStoreError?) {
        lock.lock()
        loadError = error
        lock.unlock()
    }

    func setSaveError(_ error: Sub2APICredentialStoreError?) {
        lock.lock()
        saveError = error
        lock.unlock()
    }

    func setDeleteError(_ error: Sub2APICredentialStoreError?) {
        lock.lock()
        deleteError = error
        lock.unlock()
    }

    func loadBearerKey(credentialID: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        loadedCredentialCount += 1
        if let loadError {
            throw loadError
        }
        return bearerKeys[credentialID]
    }

    func saveBearerKey(_ bearerKey: String, credentialID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        savedCredentialCount += 1
        if let saveError {
            throw saveError
        }
        bearerKeys[credentialID] = bearerKey
    }

    func deleteBearerKey(credentialID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let deleteError {
            throw deleteError
        }
        bearerKeys[credentialID] = nil
        deletedIDs.append(credentialID)
    }
}

private final class FakeSingleInstanceLocker: SingleInstanceLocking {
    private var results: [Bool]
    private(set) var requestedIdentifiers: [String] = []

    init(results: [Bool]) {
        self.results = results
    }

    func tryAcquire(identifier: String) -> Bool {
        requestedIdentifiers.append(identifier)
        guard !results.isEmpty else {
            return false
        }

        return results.removeFirst()
    }
}

private final class FakeExistingApplicationLocator: ExistingApplicationLocating {
    struct LookupRequest: Equatable {
        let bundleIdentifier: String
        let latestLaunchDate: Date?
    }

    private var results: [ExistingApplication?]
    private(set) var lookupRequests: [LookupRequest] = []

    init(results: [ExistingApplication?] = []) {
        self.results = results
    }

    func existingApplication(bundleIdentifier: String, launchedBefore latestLaunchDate: Date?) -> ExistingApplication? {
        lookupRequests.append(LookupRequest(
            bundleIdentifier: bundleIdentifier,
            latestLaunchDate: latestLaunchDate
        ))
        guard !results.isEmpty else {
            return nil
        }

        return results.removeFirst()
    }
}

@MainActor
private final class FakeBrightnessAdjustmentRuntime: BrightnessAdjustmentRegistering {
    private(set) var registeredAdjusters: [ObjectIdentifier] = []
    private(set) var unregisteredAdjusters: [ObjectIdentifier] = []

    func register(_ adjuster: BrightnessAdjusting) {
        registeredAdjusters.append(ObjectIdentifier(adjuster))
    }

    func unregister(_ adjuster: BrightnessAdjusting) {
        unregisteredAdjusters.append(ObjectIdentifier(adjuster))
    }
}

@MainActor
private final class FakeBrightnessAdjuster: BrightnessAdjusting {
    var canAdjustBrightness = true
    private(set) var appliedPercents: [Int] = []

    func adjustBrightness(to percent: Int) {
        appliedPercents.append(percent)
    }
}

@MainActor
private final class FakeFinderFolderOpener: FinderFolderOpening {
    private(set) var openedPaths: [String] = []
    private(set) var openedConfigurations: [DeckKeyOpenFolderConfiguration] = []
    var result: FinderFolderOpenResult = .opened(refreshedConfiguration: nil)

    func openFolder(_ configuration: DeckKeyOpenFolderConfiguration) -> FinderFolderOpenResult {
        openedConfigurations.append(configuration)
        if let path = configuration.path {
            openedPaths.append(path)
        }
        return result
    }
}

@MainActor
private final class FakeFinderFileOpener: FinderFileOpening {
    private(set) var openedPaths: [String] = []
    private(set) var openedConfigurations: [DeckKeyOpenFileConfiguration] = []
    var result: FinderFileOpenResult = .opened(refreshedConfiguration: nil)

    func openFile(_ configuration: DeckKeyOpenFileConfiguration) -> FinderFileOpenResult {
        openedConfigurations.append(configuration)
        if let path = configuration.path {
            openedPaths.append(path)
        }
        return result
    }
}

@MainActor
private final class FakeWebPageOpener: WebPageOpening {
    private(set) var openedURLs: [URL] = []
    private(set) var openedConfigurations: [DeckKeyOpenWebPageConfiguration] = []

    func openWebPage(_ configuration: DeckKeyOpenWebPageConfiguration) -> Bool {
        openedConfigurations.append(configuration)
        if let url = configuration.url {
            openedURLs.append(url)
        }
        return true
    }
}

@MainActor
private final class FakeSMBServerConnector: SMBServerConnecting {
    private(set) var connectedAddresses: [String] = []

    func connect(to address: String) -> Bool {
        connectedAddresses.append(address)
        return true
    }
}

@MainActor
private final class FakeNetFSMounter: NetFSMounting {
    private let status: Int
    private let completionStatus: Int?
    private var pendingCompletion: ((Int) -> Void)?
    private(set) var mountedURLs: [URL] = []

    init(status: Int, completionStatus: Int? = nil) {
        self.status = status
        self.completionStatus = completionStatus
    }

    func mount(url: URL, completion: @escaping (Int) -> Void) -> Int {
        mountedURLs.append(url)
        pendingCompletion = completion
        return status
    }

    func completePendingMount() {
        guard let completionStatus, let pendingCompletion else {
            return
        }

        pendingCompletion(completionStatus)
        self.pendingCompletion = nil
    }
}

@MainActor
private final class FakeSMBURLOpener: SMBURLOpening {
    private(set) var openedURLs: [URL] = []

    func open(_ url: URL) -> Bool {
        openedURLs.append(url)
        return true
    }
}

@Test func dailyReminderCountsUpAndDownWithZeroFloor() {
    var state = DeckGridInteractionState(layout: .h200Prototype)
    state.assign(.dailyReminder, to: 1)
    let firstPress = state.triggerShortPress(keyID: 1)
    #expect(firstPress)
    #expect(state.configuration(for: 1)?.dailyReminder.value == 1)
    state.updateDailyReminder(for: 1, isCountUp: false, count: 2)
    #expect(state.configuration(for: 1)?.dailyReminder.value == 2)
    state.triggerShortPress(keyID: 1); state.triggerShortPress(keyID: 1); state.triggerShortPress(keyID: 1)
    #expect(state.configuration(for: 1)?.dailyReminder.value == 0)
}

@Test func dailyReminderCodableAndResetAcrossPages() throws {
    let reminder = DeckKeyDailyReminderConfiguration(text: "喝水", isCountUp: false, count: 3, value: 1, resetMinutes: 0)
    let data = try JSONEncoder().encode(reminder)
    let decoded = try JSONDecoder().decode(DeckKeyDailyReminderConfiguration.self, from: data)
    #expect(decoded.text == "喝水")
    #expect(decoded.count == 3)

    var state = DeckGridInteractionState(layout: .h200Prototype)
    state.assign(.dailyReminder, to: 1)
    state.updateDailyReminder(for: 1, isCountUp: false, count: 3)
    let yesterday = Date(timeIntervalSinceNow: -86_400)
    _ = state.resetDailyReminders(now: yesterday)
    state.triggerShortPress(keyID: 1)
    let tomorrow = Date(timeIntervalSinceNow: 86_400)
    let didReset = state.resetDailyReminders(now: tomorrow)
    #expect(didReset)
    #expect(state.configuration(for: 1)?.dailyReminder.value == 3)
}

@Test func dailyReminderDoesNotResetBeforeConfiguredTime() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let day = Date(timeIntervalSince1970: 1_700_000_000)
    let before = calendar.date(byAdding: .hour, value: 1, to: calendar.startOfDay(for: day))!
    var state = DeckGridInteractionState(layout: .h200Prototype)
    state.assign(.dailyReminder, to: 1)
    state.updateDailyReminder(for: 1, isCountUp: true, resetMinutes: 120)
    state.triggerShortPress(keyID: 1)
    var configured = state.configurations[1]!
    configured.dailyReminder.lastResetDate = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: day))
    state.configurations[1] = configured
    let valueBefore = state.configuration(for: 1)?.dailyReminder.value
    _ = state.resetDailyReminders(now: before, calendar: calendar)
    #expect(state.configuration(for: 1)?.dailyReminder.value == valueBefore)

    let after = calendar.date(byAdding: .minute, value: 121, to: calendar.startOfDay(for: day))!
    let didReset = state.resetDailyReminders(now: after, calendar: calendar)
    #expect(didReset)
    #expect(state.configuration(for: 1)?.dailyReminder.value == 0)
}
