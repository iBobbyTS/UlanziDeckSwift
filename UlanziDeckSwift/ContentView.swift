import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var brightnessDraftPercent: Int?
    @State var activeParameterFocusField: ParameterFocusField?
    @State var buttonVisualNameDraft: ParameterNameDraft?
    @FocusState var focusedParameterField: ParameterFocusField?

    enum ParameterFocusField: Hashable {
        case buttonVisualName
        case webPageURL
    }

    struct ParameterNameDraft: Equatable {
        let pageID: String
        let keyID: Int
        let originalNormalizedText: String
        var text: String
    }

    nonisolated enum RootPageSelectorElement: Equatable, Identifiable {
        case page(RootPageNavigationItem)
        case addition

        var id: String {
            switch self {
            case let .page(item):
                "page:\(item.id)"
            case .addition:
                "addition"
            }
        }
    }

    let connectedDevice: H200DeviceIdentity?
    let brightnessPercent: Int
    let followsBuiltInDisplayBrightness: Bool
    let interactionState: DeckGridInteractionState
    let mihoyoLoginState: MihoyoLoginState
    let onKeySelection: (Int) -> Void
    let onKeyNavigation: (Int) -> Void
    let onKeyFunctionDeletion: (Int) -> Void
    let onKeyDisplayModeSelection: (Int, DeckKeyDisplayMode) -> Void
    let onKeySwap: (String, Int, String, Int) -> Void
    let onRootPageAddition: () -> Void
    let onRootPageSelection: (String) -> Void
    let onRootPageDeletion: () -> Void
    let onFunctionSelection: (DeckKeyFunction) -> Void
    let onTallyDefaultValueChange: (Int) -> Void
    let onDailyReminderChange: (String?, Bool?, Int?, Int?) -> Void
    let onFolderPathSelection: (DeckKeyOpenFolderConfiguration) -> Void
    let onFilePathSelection: (DeckKeyOpenFileConfiguration) -> Void
    let onCodexAuthFileSelection: (DeckKeyCodexUsageConfiguration) -> Void
    let onCodexUsageAuthSourceChange: (CodexAuthSource) -> Void
    let onCodexUsageManualAuthDataChange: (String) -> Void
    let onCodexUsageAccountNicknameChange: (String) -> Void
    let onCodexUsageRefreshIntervalChange: (Int) -> Void
    let onCodexUsageColorModeChange: (CodexUsageColorMode) -> Void
    let onCodexUsageResetDisplayModeChange: (CodexUsageResetDisplayMode) -> Void
    let onCodexUsageAntigravityModelFamilyChange: (AntigravityModelFamily) -> Void
    let onWebPageURLChange: (String) -> Void
    let onWebPageURLSubmit: () -> Void
    let onButtonVisualNamePreview: (Int, String, String) -> Void
    let onButtonVisualNameChange: (Int, String, String) -> Void
    let onButtonVisualChange: (Int, DeckKeyVisualConfiguration) -> Void
    let onShellConfigurationChange: (Int, String?, String?) -> Void
    let onSMBServerAddressChange: (String) -> Void
    let onBrightnessPercentPreview: (Int) -> Void
    let onBrightnessPercentCommit: (Int) -> Void
    let onFollowsBuiltInDisplayBrightnessChange: (Bool) -> Void
    let onSub2APIBaseURLChange: (String) -> Void
    let onSub2APIDataSourceChange: (String?) -> Void
    let onSub2APITargetGroupIDChange: (Int) -> Void
    let onSub2APIPoolSelectionModeChange: (DeckKeySub2APIConfiguration.PoolSelectionMode) -> Void
    let onSub2APIPoolRankChange: (Int) -> Void
    let onSub2APIPoolSelectionChange: (Set<Int>) -> Void
    let onSub2APIGroupListRefresh: () -> Void
    let onSub2APIRefreshIntervalChange: (Int) -> Void
    let onSub2APIBearerKeyChange: (String) -> Void
    let onSub2APIServiceNameChange: (String) -> Void
    let onSub2APIGroupNameChange: (String) -> Void
    let onSub2APIBalanceUnitChange: (String) -> Void
    let onSub2APIDailyCostUnitChange: (String) -> Void
    let onSub2APIDailyCostTimezoneChange: (Sub2APIDailyCostTimezone) -> Void
    let onNewAPIBaseURLChange: (String) -> Void
    let onNewAPIAggregationBinChange: (NewAPIAggregationBin) -> Void
    let onNewAPIModelNameChange: (String) -> Void
    let onNewAPISelectedGroupChange: (String?) -> Void
    let onNewAPIGroupListRefresh: () -> Void
    let onNewAPIServiceNameChange: (String) -> Void
    let onNewAPIGroupNameChange: (String) -> Void
    let onNewAPIBalanceBaseURLChange: (String) -> Void
    let onNewAPIBalanceAPIKeyChange: (String) -> Void
    let onNewAPIBalanceRefreshIntervalChange: (Int) -> Void
    let onNewAPIBalanceServiceNameChange: (String) -> Void
    let onNewAPIBalanceUnitChange: (String) -> Void
    let onMihoyoQRCodeLoginRequest: () -> Void
    let onMihoyoGameRefreshIntervalChange: (Int) -> Void
    let onMihoyoGameStatusRefresh: () -> Void

    private let layout = DeckGridLayout.h200Prototype
    private let previewLayoutMetrics = DeckPreviewLayoutMetrics.h200
    private let minimumWindowWidth: CGFloat = 880
    private let titlebarControlReservedWidth: CGFloat = 64
    private let functionSidebarMinimumWidth: CGFloat = 250
    private let functionSidebarPreferredWidth: CGFloat = 270
    private let functionSidebarMaximumWidth: CGFloat = 288

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header()
                Divider()
                workbench
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
        }
        .frame(minWidth: minimumWindowWidth, minHeight: 674)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: focusedParameterField) { _, newFocus in
            parameterFocusChanged(to: newFocus)
        }
        .onChange(of: interactionState.selectedKeyID) { _, _ in
            selectedKeyChangedDuringParameterEditing()
        }
        .onChange(of: interactionState.currentPageID) { _, _ in
            currentPageChangedDuringParameterEditing()
        }
    }

    private var deckPreviewAreaHeight: CGFloat {
        CGFloat(previewLayoutMetrics.previewAreaHeight(for: layout))
    }

    private var deckPreviewAreaMinimumWidth: CGFloat {
        CGFloat(previewLayoutMetrics.previewAreaMinimumWidth(for: layout))
    }

    private var previewGridMetrics: DeckPreviewGridMetrics {
        previewLayoutMetrics.gridMetrics
    }

    private var previewOuterHorizontalPadding: CGFloat {
        CGFloat(previewLayoutMetrics.outerHorizontalPadding)
    }

    private var previewOuterVerticalPadding: CGFloat {
        CGFloat(previewLayoutMetrics.outerVerticalPadding)
    }

    private var previewContentTopPadding: CGFloat {
        CGFloat(previewLayoutMetrics.contentTopPadding)
    }

    private var previewContentBottomPadding: CGFloat {
        CGFloat(previewLayoutMetrics.contentBottomPadding)
    }

    private var previewInnerPadding: CGFloat {
        CGFloat(previewLayoutMetrics.innerPadding)
    }

    private var previewPageSpacing: CGFloat {
        CGFloat(previewLayoutMetrics.pageSpacing)
    }

    private var pageSelectorHeight: CGFloat {
        CGFloat(previewLayoutMetrics.pageSelectorHeight)
    }

    private var previewGridSpacing: CGFloat {
        CGFloat(previewGridMetrics.spacing)
    }

    private var deckSurfaceWidth: CGFloat {
        CGFloat(previewLayoutMetrics.deckSurfaceWidth(for: layout))
    }

    private var deckSurfaceHeight: CGFloat {
        CGFloat(previewLayoutMetrics.deckSurfaceHeight(for: layout))
    }

    private var previewGridContentWidth: CGFloat {
        CGFloat(previewLayoutMetrics.gridContentWidth(for: layout))
    }

    private var previewGridContentHeight: CGFloat {
        CGFloat(previewLayoutMetrics.gridContentHeight(for: layout))
    }

    private func header() -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ulanzi Deck H200")
                    .font(.title.bold())
            }

            Spacer()

            brightnessControl
        }
        .padding(.leading, titlebarControlReservedWidth)
        .padding(.trailing, 28)
        .padding(.vertical, 18)
    }

    private var brightnessPercentSliderBinding: Binding<Double> {
        Binding(
            get: {
                Double(displayedBrightnessPercent)
            },
            set: { value in
                let percent = Int(value.rounded())
                brightnessDraftPercent = percent
                onBrightnessPercentPreview(percent)
            }
        )
    }

    private var displayedBrightnessPercent: Int {
        brightnessDraftPercent ?? brightnessPercent
    }

    private var followsBuiltInDisplayBrightnessBinding: Binding<Bool> {
        Binding(
            get: { followsBuiltInDisplayBrightness },
            set: { follows in
                brightnessDraftPercent = nil
                onFollowsBuiltInDisplayBrightnessChange(follows)
            }
        )
    }

    private var brightnessControl: some View {
        HStack(spacing: 8) {
            Toggle("跟随屏幕", isOn: followsBuiltInDisplayBrightnessBinding)
                .toggleStyle(.checkbox)
                .font(.caption)

            Image(systemName: "sun.max")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)

            Slider(
                value: brightnessPercentSliderBinding,
                in: 0...100
            ) { isEditing in
                guard !isEditing else {
                    return
                }

                onBrightnessPercentCommit(displayedBrightnessPercent)
                brightnessDraftPercent = nil
            }
                .frame(width: 150)
                .disabled(connectedDevice == nil || followsBuiltInDisplayBrightness)
                .accessibilityLabel("亮度")
                .accessibilityValue("\(displayedBrightnessPercent)%")

            Text("\(displayedBrightnessPercent)%")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var workbench: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    deckPreviewArea
                    Divider()
                    parameterPanel
                }
                .frame(minWidth: deckPreviewAreaMinimumWidth)
                .frame(maxHeight: .infinity, alignment: .top)

                Divider()

                functionSidebar
                    .frame(
                        minWidth: functionSidebarMinimumWidth,
                        idealWidth: functionSidebarPreferredWidth,
                        maxWidth: functionSidebarMaximumWidth
                    )
                    .frame(height: geometry.size.height)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
    }

    private var deckPreviewArea: some View {
        VStack(spacing: previewPageSpacing) {
            deckSurface
            pageSelector
        }
        .padding(.horizontal, previewOuterHorizontalPadding)
        .padding(.vertical, previewOuterVerticalPadding)
        .padding(.top, previewContentTopPadding)
        .padding(.bottom, previewContentBottomPadding)
        .frame(maxWidth: .infinity)
        .frame(height: deckPreviewAreaHeight, alignment: .top)
    }

    private var deckSurface: some View {
        VStack(spacing: previewGridSpacing) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: previewGridSpacing) {
                    ForEach(row) { key in
                        DeckKeyButton(
                            display: interactionState.display(for: key),
                            metrics: previewGridMetrics,
                            pageID: interactionState.currentPageID
                        ) {
                            onKeySelection(key.id)
                        } navigationAction: {
                            onKeyNavigation(key.id)
                        } deleteAction: {
                            onKeyFunctionDeletion(key.id)
                        } displayModeSelectionAction: { displayMode in
                            onKeyDisplayModeSelection(key.id, displayMode)
                        } swapAction: { sourcePageID, sourceKeyID, targetKeyID in
                            onKeySwap(sourcePageID, sourceKeyID, interactionState.currentPageID, targetKeyID)
                        }
                    }
                }
                .frame(width: previewGridContentWidth)
            }
        }
        .padding(previewInnerPadding)
        .frame(width: deckSurfaceWidth, height: deckSurfaceHeight)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.linearGradient(
                    colors: [
                        Color(nsColor: .controlBackgroundColor),
                        Color(nsColor: .underPageBackgroundColor),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 10)
    }

    private var pageSelector: some View {
        HStack(spacing: 6) {
            if interactionState.isOnRootPage {
                ForEach(Self.rootPageSelectorElements(
                    from: interactionState.rootPageNavigationItems
                )) { element in
                    switch element {
                    case let .page(item):
                        RootPageDropTarget(
                            item: item,
                            onSelect: onRootPageSelection,
                            onDelete: {
                                if item.canDelete {
                                    confirmCurrentRootPageDeletion()
                                }
                            }
                        )
                    case .addition:
                        Button(action: onRootPageAddition) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 22, height: 22)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(interactionState.canAddRootPage ? Color.secondary : Color.secondary.opacity(0.38))
                        .disabled(!interactionState.canAddRootPage)
                        .help(interactionState.canAddRootPage ? "新增页面" : "最多允许 10 页")
                        .accessibilityLabel("新增页面")
                    }
                }
            } else {
                ForEach(Array(interactionState.navigationPathTitles.enumerated()), id: \.offset) { index, title in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }

                    Text(title)
                        .font(.caption.weight(index == interactionState.navigationPathTitles.count - 1 ? .bold : .semibold))
                        .foregroundStyle(index == interactionState.navigationPathTitles.count - 1 ? Color.white : Color.secondary)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(index == interactionState.navigationPathTitles.count - 1 ? Color.accentColor : Color.clear, in: Capsule())
                }
            }
        }
        .padding(2)
        .frame(height: pageSelectorHeight)
        .background(Color(nsColor: .controlBackgroundColor))
        .mask(Capsule())
    }

    nonisolated static func rootPageSelectorElements(
        from items: [RootPageNavigationItem]
    ) -> [RootPageSelectorElement] {
        items.map(RootPageSelectorElement.page) + [.addition]
    }

    nonisolated static func shouldAcceptKeyDrop(
        sourcePageID: String,
        sourceKeyID: Int,
        targetPageID: String,
        targetKeyID: Int
    ) -> Bool {
        sourcePageID != targetPageID || sourceKeyID != targetKeyID
    }

    private func confirmCurrentRootPageDeletion() {
        guard interactionState.canDeleteCurrentRootPage else {
            return
        }

        let alert = NSAlert()
        alert.messageText = "删除当前页面？"
        alert.informativeText = "该页面上的按键配置和其中的功能夹都会被删除。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else {
            return
        }

        onRootPageDeletion()
    }

    private var functionSidebar: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Self.functionSections) { section in
                    FunctionSectionCard(
                        section: section,
                        selectedFunction: selectedConfiguration?.function,
                        isFunctionDisabled: isFunctionDisabled,
                        onFunctionSelection: selectSidebarFunction
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func selectSidebarFunction(_ function: DeckKeyFunction) {
        let currentFunction = selectedConfiguration?.function
        let shouldSelectDefaultZcodeConfig = Self.shouldAutomaticallySelectDefaultZcodeConfigFile(
            currentFunction: currentFunction,
            selectedFunction: function,
            currentZcodeConfigFilePath: selectedConfiguration?.codexUsage.zcodeConfigFilePath
        )
        let existingUsageConfiguration = selectedConfiguration?.codexUsage
            ?? DeckKeyCodexUsageConfiguration()
        onFunctionSelection(function)

        if Self.shouldAutomaticallySelectDefaultCodexAuthFile(
            currentFunction: currentFunction,
            selectedFunction: function
        ) {
            do {
                onCodexAuthFileSelection(
                    try DeckKeyCodexUsageConfiguration.defaultAuthFileConfiguration()
                )
            } catch {
                showWarningAlert(
                    title: "无法使用默认 auth.json",
                    message: error.localizedDescription
                )
            }
        }

        if shouldSelectDefaultZcodeConfig {
            do {
                onCodexAuthFileSelection(
                    try existingUsageConfiguration.updatingToDefaultZcodeConfigFile()
                )
            } catch {
                showWarningAlert(
                    title: "无法使用默认 config.json",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func isFunctionDisabled(_ function: DeckKeyFunction) -> Bool {
        guard let selectedKeyID = interactionState.selectedKeyID,
              selectedConfiguration?.function != .pageBack
        else {
            return true
        }

        if selectedConfiguration?.function == function {
            return false
        }

        if function == .pageFolder {
            return !interactionState.canAssignPageFolder(to: selectedKeyID)
        }

        return false
    }

    private var parameterPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let selectedConfiguration {
                ScrollView(.vertical) {
                    parameterContent(for: selectedConfiguration)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("选择一个按键")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .frame(minHeight: 174, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
    }

}

struct FunctionSection: Identifiable {
    let title: String
    let systemImageName: String
    let functions: [DeckKeyFunction]

    var id: String {
        title
    }
}

private struct FunctionSectionCard: View {
    let section: FunctionSection
    let selectedFunction: DeckKeyFunction?
    let isFunctionDisabled: (DeckKeyFunction) -> Bool
    let onFunctionSelection: (DeckKeyFunction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: section.systemImageName)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 22)

                Text(section.title)
                    .font(.headline.weight(.semibold))

                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(section.functions, id: \.self) { function in
                    FunctionRow(
                        function: function,
                        isSelected: selectedFunction == function,
                        isDisabled: isFunctionDisabled(function)
                    ) {
                        onFunctionSelection(function)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        }
    }
}

struct NightShiftFunctionIcon: View {
    var body: some View {
        Image(NightShiftButtonState.iconAssetName)
            .resizable()
            .scaledToFit()
            .padding(3)
            .frame(width: 20, height: 20)
            .background(.black, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct FunctionRow: View {
    let function: DeckKeyFunction
    let isSelected: Bool
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if function == .nightShift {
                    NightShiftFunctionIcon()
                } else {
                    Image(systemName: function.systemImageName)
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 20)
                }

                Text(function.title)
                    .font(.callout.weight(.medium))

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                }
            }
            .foregroundStyle(rowForegroundStyle)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isHovered && !isSelected ? Color.white.opacity(0.72) : Color.clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityLabel(function.title)
        .accessibilityValue(isDisabled ? "不可用" : (isSelected ? "已选中" : "未选中"))
    }

    private var rowForegroundStyle: Color {
        if isDisabled {
            return .secondary
        }

        return isSelected ? .accentColor : .primary
    }
}

private struct RootPageDropTarget: View {
    let item: RootPageNavigationItem
    let onSelect: (String) -> Void
    let onDelete: (() -> Void)?

    @State private var isDropTargeted = false
    @State private var pendingSwitch: DispatchWorkItem?

    var body: some View {
        Button {
            onSelect(item.id)
        } label: {
            Text(item.title)
                .font(.caption.weight(item.isCurrent ? .bold : .semibold))
                .foregroundStyle(item.isCurrent ? Color.white : Color.secondary)
                .padding(.horizontal, 9)
                .frame(minWidth: 32, minHeight: 22)
                .background(item.isCurrent ? Color.accentColor : (isDropTargeted ? Color.accentColor.opacity(0.25) : Color.clear), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Label("删除当前页面", systemImage: "trash")
                }
            }
        }
        .onDrop(of: [UTType.text], isTargeted: $isDropTargeted) { _ in
            pendingSwitch?.cancel()
            pendingSwitch = nil
            return true
        }
        .onChange(of: isDropTargeted) { _, targeted in
            pendingSwitch?.cancel()
            pendingSwitch = nil
            guard targeted, !item.isCurrent else { return }

            let workItem = DispatchWorkItem {
                onSelect(item.id)
            }
            pendingSwitch = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: workItem)
        }
        .accessibilityLabel("页面 \(item.title)")
        .accessibilityValue(item.isCurrent ? "当前页面" : "未选中")
    }
}

private struct DeckKeyButton: View {
    let display: DeckKeyDisplay
    let metrics: DeckPreviewGridMetrics
    let pageID: String
    let action: () -> Void
    let navigationAction: () -> Void
    let deleteAction: () -> Void
    let displayModeSelectionAction: (DeckKeyDisplayMode) -> Void
    let swapAction: (String, Int, Int) -> Void

    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                DeckKeyRenderedImage(display: display, metrics: metrics)
                    .equatable()
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(display.isSelected ? Color.accentColor : Color.clear, lineWidth: 3)
                    }
                    .shadow(color: .black.opacity(0.22), radius: 7, y: 4)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                navigationAction()
            })

            if display.isWide && display.displayMode != .function {
                displayModeBadge
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
            }

            if display.isWide && (isHovered || display.isSelected) {
                displayModeMenu
                    .padding(7)
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if display.canDelete {
                Button(role: .destructive, action: deleteAction) {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("设备按键 \(display.id)")
        .accessibilityValue(accessibilityValue)
        .modifier(SquareKeyDragSwapModifier(
            isEnabled: display.canDrag,
            pageID: pageID,
            keyID: display.id,
            swapAction: swapAction
        ))
    }

    private var accessibilityValue: String {
        let content = display.title.isEmpty ? "无功能" : "\(display.title)，\(display.subtitle)"
        guard display.isWide, display.displayMode != .function else {
            return content
        }

        return "\(display.displayMode.title)，\(content)"
    }

    private var displayModeBadge: some View {
        Label(display.displayMode.title, systemImage: display.displayMode.systemImageName)
            .font(.system(size: 10, weight: .semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.black.opacity(0.62), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(.white.opacity(0.18), lineWidth: 1)
            }
    }

    private var displayModeMenu: some View {
        Menu {
            ForEach(DeckKeyDisplayMode.allCases) { displayMode in
                Button {
                    displayModeSelectionAction(displayMode)
                } label: {
                    Label(displayMode.title, systemImage: displayMode.systemImageName)
                }
                .disabled(displayMode == display.displayMode)
            }
        } label: {
            Image(systemName: "chevron.down.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.white, Color.black.opacity(0.48))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .help("选择小窗显示")
    }
}

private struct SquareKeyDragSwapModifier: ViewModifier {
    let isEnabled: Bool
    let pageID: String
    let keyID: Int
    let swapAction: (String, Int, Int) -> Void

    @State private var isDropTargeted = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor.opacity(0.88) : Color.clear,
                            lineWidth: 2
                        )
                        .allowsHitTesting(false)
                }
                .onDrag {
                    NSItemProvider(object: "\(pageID)|\(keyID)" as NSString)
                }
                .onDrop(of: [UTType.text], isTargeted: $isDropTargeted) { providers in
                    guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
                        return false
                    }

                    provider.loadObject(ofClass: NSString.self) { object, _ in
                        guard let value = object as? NSString,
                              let parts = Optional((value as String).split(separator: "|", maxSplits: 1)),
                              parts.count == 2,
                              let sourceKeyID = Int(parts[1])
                        else {
                            return
                        }

                        let sourcePageID = String(parts[0])
                        guard ContentView.shouldAcceptKeyDrop(
                            sourcePageID: sourcePageID,
                            sourceKeyID: sourceKeyID,
                            targetPageID: pageID,
                            targetKeyID: keyID
                        ) else {
                            return
                        }

                        DispatchQueue.main.async {
                            swapAction(sourcePageID, sourceKeyID, keyID)
                        }
                    }
                    return true
                }
        } else {
            content
        }
    }
}

private struct DeckKeyRenderedImage: View, Equatable {
    let display: DeckKeyDisplay
    let metrics: DeckPreviewGridMetrics

    static func == (lhs: DeckKeyRenderedImage, rhs: DeckKeyRenderedImage) -> Bool {
        lhs.display.renderIdentity == rhs.display.renderIdentity
            && lhs.metrics == rhs.metrics
    }

    var body: some View {
        renderedImage
            .resizable()
            .interpolation(.high)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(width: buttonWidth, height: CGFloat(metrics.cellLength))
    }

    private var renderedImage: Image {
        let renderer = H200ButtonIconRenderer()
        guard let png = try? renderer.pngData(for: display),
              let image = NSImage(data: png)
        else {
            return Image(systemName: "xmark.square")
        }

        return Image(nsImage: image)
    }

    private var aspectRatio: CGFloat {
        CGFloat(display.devicePixelSize.width) / CGFloat(display.devicePixelSize.height)
    }

    private var buttonWidth: CGFloat {
        CGFloat(metrics.slotWidth(columnSpan: display.columnSpan))
    }
}

struct MihoyoQRCodeView: View {
    let payload: String

    private let context = CIContext()
    private let filter = CIFilter.qrCodeGenerator()

    var body: some View {
        if let image = makeImage() {
            Image(nsImage: image)
                .resizable()
                .interpolation(.none)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityLabel("米游社登录二维码")
        } else {
            Image(systemName: "qrcode")
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("二维码生成失败")
        }
    }

    private func makeImage() -> NSImage? {
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else {
            return nil
        }

        let scaledImage = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaledImage, from: scaledImage.extent) else {
            return nil
        }

        return NSImage(cgImage: cgImage, size: NSSize(width: 256, height: 256))
    }
}

#Preview {
    ContentView(
        connectedDevice: H200DeviceIdentity(
            vendorID: H200DeviceTarget.vendorID,
            productID: H200DeviceTarget.productID,
            locationID: 0x01124300,
            primaryUsagePage: H200DeviceTarget.primaryUsagePage,
            primaryUsage: H200DeviceTarget.primaryUsage,
            maxInputReportSize: H200DeviceTarget.reportSize,
            maxOutputReportSize: H200DeviceTarget.reportSize,
            serialNumber: "preview",
            manufacturer: "rockchip",
            product: ""
        ),
        brightnessPercent: DeckBrightnessConfiguration.defaultPercent,
        followsBuiltInDisplayBrightness: false,
        interactionState: DeckGridInteractionState(layout: .h200Prototype),
        mihoyoLoginState: .notLoggedIn,
        onKeySelection: { _ in },
        onKeyNavigation: { _ in },
        onKeyFunctionDeletion: { _ in },
        onKeyDisplayModeSelection: { _, _ in },
        onKeySwap: { _, _, _, _ in },
        onRootPageAddition: {},
        onRootPageSelection: { _ in },
        onRootPageDeletion: {},
        onFunctionSelection: { _ in },
        onTallyDefaultValueChange: { _ in },
        onDailyReminderChange: { _, _, _, _ in },
        onFolderPathSelection: { _ in },
        onFilePathSelection: { _ in },
        onCodexAuthFileSelection: { _ in },
        onCodexUsageAuthSourceChange: { _ in },
        onCodexUsageManualAuthDataChange: { _ in },
        onCodexUsageAccountNicknameChange: { _ in },
        onCodexUsageRefreshIntervalChange: { _ in },
        onCodexUsageColorModeChange: { _ in },
        onCodexUsageResetDisplayModeChange: { _ in },
        onCodexUsageAntigravityModelFamilyChange: { _ in },
        onWebPageURLChange: { _ in },
        onWebPageURLSubmit: {},
        onButtonVisualNamePreview: { _, _, _ in },
        onButtonVisualNameChange: { _, _, _ in },
        onButtonVisualChange: { _, _ in },
        onShellConfigurationChange: { _, _, _ in },
        onSMBServerAddressChange: { _ in },
        onBrightnessPercentPreview: { _ in },
        onBrightnessPercentCommit: { _ in },
        onFollowsBuiltInDisplayBrightnessChange: { _ in },
        onSub2APIBaseURLChange: { _ in },
        onSub2APIDataSourceChange: { _ in },
        onSub2APITargetGroupIDChange: { _ in },
        onSub2APIPoolSelectionModeChange: { _ in },
        onSub2APIPoolRankChange: { _ in },
        onSub2APIPoolSelectionChange: { _ in },
        onSub2APIGroupListRefresh: {},
        onSub2APIRefreshIntervalChange: { _ in },
        onSub2APIBearerKeyChange: { _ in },
        onSub2APIServiceNameChange: { _ in },
        onSub2APIGroupNameChange: { _ in },
        onSub2APIBalanceUnitChange: { _ in },
        onSub2APIDailyCostUnitChange: { _ in },
        onSub2APIDailyCostTimezoneChange: { _ in },
        onNewAPIBaseURLChange: { _ in },
        onNewAPIAggregationBinChange: { _ in },
        onNewAPIModelNameChange: { _ in },
        onNewAPISelectedGroupChange: { _ in },
        onNewAPIGroupListRefresh: {},
        onNewAPIServiceNameChange: { _ in },
        onNewAPIGroupNameChange: { _ in },
        onNewAPIBalanceBaseURLChange: { _ in },
        onNewAPIBalanceAPIKeyChange: { _ in },
        onNewAPIBalanceRefreshIntervalChange: { _ in },
        onNewAPIBalanceServiceNameChange: { _ in },
        onNewAPIBalanceUnitChange: { _ in },
        onMihoyoQRCodeLoginRequest: {},
        onMihoyoGameRefreshIntervalChange: { _ in },
        onMihoyoGameStatusRefresh: {}
    )
}
