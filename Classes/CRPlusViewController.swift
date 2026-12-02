import UIKit

public let CRPlusSyncRequestedNotification = Notification.Name("CRPlusSyncRequestedNotification")

@objc public enum CRPlusEntryContext: Int {
    case general
    case websiteImport
    case comicSearch
    case readingLists
    case bookmarks
    case readingFilters
    case finderOpening
}

@MainActor
final class CRPlusUnlockContinuation {
    private var callback: (() -> Void)?

    var current: (() -> Void)? {
        callback
    }

    var hasCallback: Bool {
        callback != nil
    }

    func replace(with callback: (() -> Void)?) {
        self.callback = callback
    }

    func abandon() {
        callback = nil
    }

    func consume() -> (() -> Void)? {
        defer { callback = nil }
        return callback
    }
}

@objc(CRPlusViewControllerDelegate)
public protocol CRPlusViewControllerDelegate: AnyObject {
    func plusViewControllerDidRequestSync(_ viewController: CRPlusViewController)
}

@objc(CRPlusViewController)
@MainActor
public final class CRPlusViewController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    @objc public class var syncRequestedNotification: NSNotification.Name {
        CRPlusSyncRequestedNotification
    }

    @objc public weak var delegate: CRPlusViewControllerDelegate?

    @objc public var showsOnlyCloud = false {
        didSet {
            if isViewLoaded {
                configurePresentation()
            }
        }
    }

    @objc public var entryContext: CRPlusEntryContext = .general {
        didSet {
            if isViewLoaded, !showsOnlyCloud {
                configurePresentation()
            }
        }
    }

    /// Called once, after this screen has returned to its originating presenter,
    /// when a purchase or explicit restore verifies Plus. Entitlement-change
    /// notifications alone never invoke this callback.
    @objc public var onUnlock: (() -> Void)? {
        get {
            unlockContinuation.current
        }
        set {
            unlockContinuation.replace(with: newValue)
            if isViewLoaded {
                updatePurchaseToolbar()
                installPresentationControllerDelegateIfNeeded()
            }
        }
    }

    private enum Section {
        case features
        case plus
        case freeSync
        case iCloud
    }

    private var sections: [Section] { showsOnlyCloud ? [.iCloud] : [.plus, .features, .freeSync] }
    private func section(at index: Int) -> Section? {
        sections.indices.contains(index) ? sections[index] : nil
    }

    private enum PlusRow: Int, CaseIterable {
        case purchase
        case restore
    }

    private enum CloudRow: Int, CaseIterable {
        case toggle
        case syncNow
        case status
    }

    private let store = CRPlusStore.sharedStore
    private let cloud = CRCloudSyncManager.sharedManager
    private let unlockContinuation = CRPlusUnlockContinuation()
    private var isUpdatingCloudPreference = false
    private var didInstallObservers = false
    private var originalToolbarHidden: Bool?
    private var mayBeLeavingHierarchy = false

    private lazy var restoreButtonItem: UIBarButtonItem = {
        let item = UIBarButtonItem(title: "Restore",
                                   style: .plain,
                                   target: self,
                                   action: #selector(restoreButtonPressed))
        item.accessibilityIdentifier = "plus.restoreButton"
        item.accessibilityLabel = "Restore Purchases"
        item.accessibilityHint = "Checks the App Store for an earlier ComicReader Plus purchase."
        return item
    }()

    private lazy var purchaseButtonItem: UIBarButtonItem = {
        let item = UIBarButtonItem(title: "Buy Plus",
                                   style: .done,
                                   target: self,
                                   action: #selector(purchaseButtonPressed))
        item.accessibilityIdentifier = "plus.purchaseButton"
        return item
    }()

    private lazy var toolbarSpace = UIBarButtonItem(barButtonSystemItem: .flexibleSpace,
                                                     target: nil,
                                                     action: nil)

    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .title1)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.textColor = .label
        label.numberOfLines = 0
        label.text = "ComicReader Plus"
        return label
    }()

    private let headerBodyLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.text = "Bring comics into your library, find a line across a comic, and organize what you read next. One purchase for iPhone, iPad and Mac."
        return label
    }()

    @objc public init() {
        super.init(style: .insetGrouped)
    }

    public override init(style: UITableView.Style) {
        super.init(style: style)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = .systemGroupedBackground
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        tableView.cellLayoutMarginsFollowReadableWidth = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done,
                                                             target: self,
                                                             action: #selector(done))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "plus.done"
        configurePresentation()
        installObserversIfNeeded()

        if !showsOnlyCloud { store.start() }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        mayBeLeavingHierarchy = false
        if let navigationController {
            if originalToolbarHidden == nil {
                originalToolbarHidden = navigationController.isToolbarHidden
            }
            navigationController.setToolbarHidden(showsOnlyCloud, animated: animated)
        }
        updatePurchaseToolbar()
        tableView.reloadData()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installPresentationControllerDelegateIfNeeded()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        mayBeLeavingHierarchy = isMovingFromParent ||
            isBeingDismissed ||
            navigationController?.isBeingDismissed == true ||
            navigationController?.viewControllers.contains(where: { $0 === self }) == false
        if mayBeLeavingHierarchy {
            restoreOriginalToolbarVisibility(animated: animated)
        }
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if mayBeLeavingHierarchy {
            abandonUnlockFlow()
        }
        mayBeLeavingHierarchy = false
    }

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        abandonUnlockFlow()
        restoreOriginalToolbarVisibility(animated: false)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeaderToFit()
    }

    private func configurePresentation() {
        title = showsOnlyCloud ? "iCloud Sync" : "ComicReader Plus"
        if showsOnlyCloud {
            headerTitleLabel.text = "iCloud Sync"
            headerBodyLabel.text = "Pick up where you left off on iPhone, iPad and Mac. Your comics, read status and current page sync using your own iCloud Drive storage. Free for everyone."
        } else {
            let presentation = entryPresentation
            headerTitleLabel.text = presentation.title
            headerBodyLabel.text = presentation.body
        }
        configureHeader()
        updatePurchaseToolbar()
        tableView.reloadData()
    }

    private func configureHeader() {
        let header = UIView()
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 24, bottom: 12, trailing: 24)

        let symbolName = showsOnlyCloud ? "icloud.and.arrow.up.fill" : entryPresentation.symbolName
        let imageView = UIImageView(image: UIImage(systemName: symbolName))
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.tintColor = view.tintColor
        imageView.contentMode = .scaleAspectFit
        imageView.accessibilityElementsHidden = true

        var arrangedSubviews: [UIView] = [imageView, headerTitleLabel, headerBodyLabel]
        if !showsOnlyCloud {
            arrangedSubviews.append(makeContextPreview())
        }
        let stack = UIStackView(arrangedSubviews: arrangedSubviews)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 10
        stack.setCustomSpacing(8, after: imageView)
        stack.setCustomSpacing(16, after: headerBodyLabel)
        header.addSubview(stack)

        NSLayoutConstraint.activate([
            imageView.heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: header.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: header.layoutMarginsGuide.bottomAnchor)
        ])
        tableView.tableHeaderView = header
        sizeHeaderToFit()
    }

    private struct EntryPresentation {
        let title: String
        let body: String
        let symbolName: String
        let previewTitle: String
        let previewDetail: String
        let previewSymbolName: String
    }

    private struct Feature {
        let title: String
        let detail: String
        let symbol: String
        let identifier: String
        var showsFilterPreview = false
    }

    private static let features: [Feature] = {
        var items: [Feature] = []
        #if targetEnvironment(macCatalyst)
        items.append(Feature(title: "Open or import from Finder", detail: "Ask whether to read a comic in place or import a library copy. Set a default in Settings → Finder Opening.", symbol: "folder", identifier: "plus.finderOpeningFeature"))
        #endif
        items += [
            Feature(title: "From website to your collection", detail: "Import supported PDF, CBZ and classic CBR downloads into a collection, with file checks and duplicate detection. Follow progress and open finished comics from the queue.", symbol: "arrow.down.doc", identifier: "plus.webImportFeature"),
            Feature(title: "Search your comic. Keep a quote.", detail: "Build a text index for the comic you’re reading, jump to a matching page and save editable quotes. Recognition happens on this device.", symbol: "text.magnifyingglass", identifier: "plus.comicTextFeature"),
            Feature(title: "Choose your next read", detail: "Build reading lists across folders. Smart queues gather in-progress, unread and read comics automatically.", symbol: "list.bullet.rectangle", identifier: "plus.readingListsFeature"),
            Feature(title: "Return to a favorite page", detail: "Name a page with a bookmark and jump straight back to it.", symbol: "bookmark", identifier: "plus.bookmarksFeature"),
            Feature(title: "Find your reading look", detail: "Try Clear Ink, Grayscale and Warm Paper in the free preview. Plus applies your chosen filter while you read; original files stay untouched.", symbol: "camera.filters", identifier: "plus.imageFiltersFeature", showsFilterPreview: true)
        ]
        return items
    }()

    private var entryPresentation: EntryPresentation {
        switch entryContext {
        case .general:
            return EntryPresentation(
                title: "ComicReader Plus",
                body: "Bring comics into your library, find a line across a comic, and organize what you read next. One purchase for iPhone, iPad and Mac.",
                symbolName: "books.vertical.fill",
                previewTitle: "Import · Search · Organize",
                previewDetail: "Website downloads, comic text search, reading lists, bookmarks and reading filters.",
                previewSymbolName: "sparkles"
            )
        case .finderOpening:
            return EntryPresentation(
                title: "Open once or keep a library copy",
                body: "With Plus, decide what happens when you open supported comics from Finder. Choose each time, or set a default on this Mac. The original stays where it is.",
                symbolName: "folder.fill",
                previewTitle: "Weekend issue.cbz",
                previewDetail: "Open Without Importing · Import to Library",
                previewSymbolName: "doc"
            )
        case .websiteImport:
            return EntryPresentation(
                title: "Bring this comic into your library",
                body: "Plus imports supported PDF, CBZ and classic CBR downloads from the web, with file checks, duplicate detection and a visible download queue.",
                symbolName: "arrow.down.doc.fill",
                previewTitle: "issue-12.cbz",
                previewDetail: "Ready to import · File and duplicate checks included",
                previewSymbolName: "checkmark.circle.fill"
            )
        case .comicSearch:
            return EntryPresentation(
                title: "Find the line you remember",
                body: "Plus builds a private text index on this device, searches the comic you are reading and jumps directly to matching pages.",
                symbolName: "text.magnifyingglass",
                previewTitle: "“midnight train”",
                previewDetail: "1 example match · Page 18 · Indexed on this device",
                previewSymbolName: "magnifyingglass"
            )
        case .readingLists:
            return EntryPresentation(
                title: "Choose what you’ll read next",
                body: "Plus creates reading lists across folders. Smart queues can gather in-progress, unread and finished comics automatically.",
                symbolName: "list.bullet.rectangle.fill",
                previewTitle: "Weekend queue",
                previewDetail: "3 example comics · Reorder whenever you like",
                previewSymbolName: "text.badge.checkmark"
            )
        case .bookmarks:
            return EntryPresentation(
                title: "Return to the page that mattered",
                body: "Plus lets you name a page, keep it with the comic and jump straight back when you want to revisit it.",
                symbolName: "bookmark.fill",
                previewTitle: "Final reveal",
                previewDetail: "Example bookmark · Page 42 · Tap to return",
                previewSymbolName: "bookmark.fill"
            )
        case .readingFilters:
            return EntryPresentation(
                title: "Find your favorite reading look",
                body: "Preview Clear Ink, Grayscale and Warm Paper here for free. Plus applies your choice while you read, without changing the original comic.",
                symbolName: "camera.filters",
                previewTitle: "Warm Paper",
                previewDetail: "Try every reading filter on local sample art",
                previewSymbolName: "camera.filters"
            )
        }
    }

    private func makeContextPreview() -> UIView {
        let presentation = entryPresentation
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1 / UIScreen.main.scale
        card.layer.borderColor = UIColor.separator.cgColor
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        card.accessibilityIdentifier = "plus.contextPreview"

        let eyebrow = UILabel()
        eyebrow.font = .preferredFont(forTextStyle: .caption1)
        eyebrow.adjustsFontForContentSizeCategory = true
        eyebrow.textColor = .secondaryLabel
        eyebrow.text = entryContext == .readingFilters ? "INTERACTIVE PREVIEW" : "EXAMPLE"

        let imageView = UIImageView(image: UIImage(systemName: presentation.previewSymbolName))
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.tintColor = view.tintColor
        imageView.contentMode = .scaleAspectFit
        imageView.accessibilityElementsHidden = true
        imageView.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = UILabel()
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 0
        titleLabel.text = presentation.previewTitle

        let detailLabel = UILabel()
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        detailLabel.text = presentation.previewDetail

        let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = 3
        let previewRow = UIStackView(arrangedSubviews: [imageView, textStack])
        previewRow.axis = .horizontal
        previewRow.alignment = .center
        previewRow.spacing = 12

        var arrangedSubviews: [UIView] = [eyebrow, previewRow]
        if entryContext == .readingFilters {
            let artwork = UIImageView(image: CRPlusFilterPreviewController.sampleArtwork())
            artwork.contentMode = .scaleAspectFill
            artwork.clipsToBounds = true
            artwork.layer.cornerRadius = 9
            artwork.layer.cornerCurve = .continuous
            artwork.heightAnchor.constraint(equalToConstant: 96).isActive = true
            artwork.isAccessibilityElement = true
            artwork.accessibilityLabel = "Warm Paper sample comic artwork"
            artwork.image = CRReaderImageFilters.render(artwork.image ?? UIImage(), preset: 3)

            var configuration = UIButton.Configuration.tinted()
            configuration.title = "Try the filter preview"
            configuration.image = UIImage(systemName: "camera.filters")
            configuration.imagePadding = 7
            let button = UIButton(configuration: configuration,
                                  primaryAction: UIAction { [weak self] _ in
                                      self?.showFilterPreview()
                                  })
            button.accessibilityIdentifier = "plus.contextPreview.action"
            arrangedSubviews.append(artwork)
            arrangedSubviews.append(button)
        } else {
            card.isAccessibilityElement = true
            card.accessibilityLabel = "Example. \(presentation.previewTitle). \(presentation.previewDetail)"
        }

        let stack = UIStackView(arrangedSubviews: arrangedSubviews)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 28),
            imageView.heightAnchor.constraint(equalToConstant: 28),
            stack.leadingAnchor.constraint(equalTo: card.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.layoutMarginsGuide.bottomAnchor)
        ])
        return card
    }

    private func sizeHeaderToFit() {
        guard let header = tableView.tableHeaderView else {
            return
        }

        let width = tableView.bounds.width
        guard width > 0 else {
            return
        }
        header.frame.size.width = width
        let fittingSize = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let height = header.systemLayoutSizeFitting(fittingSize,
                                                   withHorizontalFittingPriority: .required,
                                                   verticalFittingPriority: .fittingSizeLevel).height
        if abs(header.frame.height - height) > 0.5 {
            header.frame.size.height = height
            tableView.tableHeaderView = header
        }
    }

    private func updatePurchaseToolbar() {
        guard isViewLoaded else { return }
        guard !showsOnlyCloud else {
            toolbarItems = []
            return
        }

        restoreButtonItem.title = store.status == .restoring ? "Restoring…" : "Restore"
        restoreButtonItem.isEnabled = !store.isBusy

        if store.isUnlocked, onUnlock != nil {
            purchaseButtonItem.title = "Continue"
            purchaseButtonItem.accessibilityLabel = "Continue with Plus"
            purchaseButtonItem.accessibilityHint = "Returns to the feature you were using."
            purchaseButtonItem.isEnabled = true
        } else if store.isUnlocked {
            purchaseButtonItem.title = "Plus Unlocked"
            purchaseButtonItem.accessibilityLabel = "ComicReader Plus is unlocked"
            purchaseButtonItem.accessibilityHint = ""
            purchaseButtonItem.isEnabled = false
        } else {
            switch store.status {
            case .idle, .loading:
                purchaseButtonItem.title = "Loading Price…"
            case .purchasing:
                purchaseButtonItem.title = "Purchasing…"
            case .purchasePending:
                purchaseButtonItem.title = "Purchase Pending"
            default:
                purchaseButtonItem.title = purchaseTitle
            }
            purchaseButtonItem.accessibilityLabel = purchaseTitle
            purchaseButtonItem.accessibilityHint = "Starts the App Store purchase flow."
            purchaseButtonItem.isEnabled = !store.isBusy && store.status != .purchasePending
        }

        toolbarItems = [restoreButtonItem, toolbarSpace, purchaseButtonItem]
    }

    private func restoreOriginalToolbarVisibility(animated: Bool) {
        guard let navigationController, let originalToolbarHidden else { return }
        navigationController.setToolbarHidden(originalToolbarHidden, animated: animated)
    }

    private func installPresentationControllerDelegateIfNeeded() {
        guard onUnlock != nil else { return }
        (navigationController?.presentationController ?? presentationController)?.delegate = self
    }

    private func installObserversIfNeeded() {
        guard !didInstallObservers else {
            return
        }
        didInstallObservers = true
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(storeDidChange(_:)),
                                               name: CRPlusStore.didChangeNotification,
                                               object: store)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(cloudDidChange(_:)),
                                               name: Notification.Name(CRCloudSyncManager.statusDidChangeNotification),
                                               object: cloud)
    }

    @objc private func storeDidChange(_ notification: Notification) {
        updatePurchaseToolbar()
        tableView.reloadData()
    }

    @objc private func cloudDidChange(_ notification: Notification) {
        isUpdatingCloudPreference = false
        tableView.reloadData()
    }

    @objc private func done() {
        abandonUnlockFlow()
        returnToOrigin(completion: nil)
    }

    @objc private func purchaseButtonPressed() {
        if store.isUnlocked {
            completeUnlockFlowIfNeeded()
        } else {
            purchase()
        }
    }

    @objc private func restoreButtonPressed() {
        restore()
    }

    public override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    public override func tableView(_ tableView: UITableView,
                                   numberOfRowsInSection section: Int) -> Int {
        switch self.section(at: section) {
        case .features:
            return Self.features.count
        case .plus:
            return PlusRow.allCases.count
        case .freeSync:
            return 1
        case .iCloud:
            return CloudRow.allCases.count
        case .none:
            return 0
        }
    }

    public override func tableView(_ tableView: UITableView,
                                   titleForHeaderInSection section: Int) -> String? {
        switch self.section(at: section) {
        case .features:
            return "Included with Plus"
        case .plus:
            return store.isUnlocked ? "Your upgrade" : "One purchase · No subscription"
        case .freeSync:
            return "Included free for everyone"
        case .iCloud:
            return "iCloud sync"
        case .none:
            return nil
        }
    }

    public override func tableView(_ tableView: UITableView,
                                   titleForFooterInSection section: Int) -> String? {
        switch self.section(at: section) {
        case .features:
            return "Browsing, website sessions and private browsing are free, as are current-page text, copying and sharing. Search indexes, quotes, lists and bookmarks stay on this device. Websites must provide supported downloadable files; no comics are included."
        case .plus:
            if let error = store.error {
                return error.localizedDescription
            }
            return purchaseStatusText

        case .freeSync:
            return "Restore the same Plus purchase on iPhone, iPad and Mac with your Apple Account. iCloud sync is optional, free and uses your personal iCloud storage."

        case .iCloud:
            return "Sync is optional and stays off until you turn it on. When enabled, ComicReader uploads every comic file in this library and your reading progress to your personal iCloud Drive storage. An internet connection and iCloud Drive are required for first-time setup."

        case .none:
            return nil
        }
    }

    public override func tableView(_ tableView: UITableView,
                                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let section = self.section(at: indexPath.section) else {
            return UITableViewCell()
        }

        switch section {
        case .features:
            let cell = subtitleCell(reuseIdentifier: "Feature")
            var content = cell.defaultContentConfiguration()
            let feature = Self.features[indexPath.row]
            content.text = feature.title
            content.secondaryText = feature.detail
            content.image = UIImage(systemName: feature.symbol)
            content.textProperties.numberOfLines = 0
            content.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = content
            cell.selectionStyle = feature.showsFilterPreview ? .default : .none
            cell.accessoryType = feature.showsFilterPreview ? .disclosureIndicator : .none
            cell.accessibilityIdentifier = feature.identifier
            return cell
        case .freeSync:
            let cell = subtitleCell(reuseIdentifier: "FreeSync")
            var content = cell.defaultContentConfiguration()
            content.text = "Your library, across iPhone, iPad and Mac"
            content.secondaryText = "Free iCloud sync for library comics, read status and current page. Reading, Files imports, opening files from Finder on Mac and local transfers stay free too."
            content.image = UIImage(systemName: "icloud")
            content.textProperties.numberOfLines = 0
            content.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "plus.freeSync"
            return cell
        case .plus:
            guard let row = PlusRow(rawValue: indexPath.row) else {
                return UITableViewCell()
            }
            switch row {
            case .purchase:
                return purchaseCell()
            case .restore:
                return restoreCell()
            }

        case .iCloud:
            guard let row = CloudRow(rawValue: indexPath.row) else {
                return UITableViewCell()
            }
            switch row {
            case .toggle:
                return cloudToggleCell()
            case .syncNow:
                return syncNowCell()
            case .status:
                return cloudStatusCell()
            }
        }
    }

    public override func tableView(_ tableView: UITableView,
                                   didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let section = self.section(at: indexPath.section) else {
            return
        }

        switch section {
        case .features:
            if Self.features[indexPath.row].showsFilterPreview {
                showFilterPreview()
            }
        case .freeSync:
            let controller = CRPlusViewController()
            controller.showsOnlyCloud = true
            navigationController?.pushViewController(controller, animated: true)
        case .plus:
            switch PlusRow(rawValue: indexPath.row) {
            case .purchase:
                purchase()
            case .restore:
                restore()
            case .none:
                break
            }

        case .iCloud:
            if CloudRow(rawValue: indexPath.row) == .syncNow {
                requestSync()
            }
        }
    }

    private func showFilterPreview() {
        navigationController?.pushViewController(CRPlusFilterPreviewController(), animated: true)
    }

    private func purchaseCell() -> UITableViewCell {
        let cell = subtitleCell(reuseIdentifier: "Purchase")
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: store.isUnlocked ? "checkmark.seal.fill" : "sparkles")
        content.imageProperties.tintColor = store.isUnlocked ? .systemGreen : view.tintColor
        content.text = store.isUnlocked ? "ComicReader Plus" : purchaseTitle
        content.secondaryText = store.isUnlocked ? "Unlocked · The new website import tools are included" : "All Plus tools · iPhone, iPad and Mac"
        content.textProperties.font = .preferredFont(forTextStyle: .headline)
        content.textProperties.color = store.isUnlocked ? .label : view.tintColor
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = store.isUnlocked ? .checkmark : .disclosureIndicator
        cell.accessoryView = store.status == .purchasing ? activityIndicator() : nil
        cell.selectionStyle = store.isUnlocked || store.isBusy ? .none : .default
        cell.isUserInteractionEnabled = !store.isUnlocked && !store.isBusy
        cell.accessibilityIdentifier = "plus.purchase"
        cell.accessibilityValue = store.isUnlocked ? "Unlocked" : "Not purchased"
        cell.accessibilityHint = store.isUnlocked ? "ComicReader Plus is active." : "Starts the App Store purchase flow."
        return cell
    }

    private func restoreCell() -> UITableViewCell {
        let cell = subtitleCell(reuseIdentifier: "Restore")
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: "arrow.clockwise")
        content.imageProperties.tintColor = view.tintColor
        content.text = "Restore Purchases"
        content.secondaryText = "Check this Apple Account for ComicReader Plus"
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = .none
        cell.accessoryView = store.status == .restoring ? activityIndicator() : nil
        cell.selectionStyle = store.isBusy ? .none : .default
        cell.isUserInteractionEnabled = !store.isBusy
        cell.accessibilityIdentifier = "plus.restore"
        cell.accessibilityHint = "Checks the App Store for an earlier ComicReader Plus purchase."
        return cell
    }

    private func cloudToggleCell() -> UITableViewCell {
        let cell = subtitleCell(reuseIdentifier: "CloudToggle")
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: "icloud")
        content.imageProperties.tintColor = view.tintColor
        content.text = "Sync with iCloud"
        content.secondaryText = "Free · Optional"
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content

        let toggle = UISwitch()
        toggle.isOn = cloudSwitchIsOn
        toggle.isEnabled = !isUpdatingCloudPreference &&
            (cloud.optedIn || cloud.configured)
        toggle.addTarget(self, action: #selector(cloudSwitchChanged(_:)), for: .valueChanged)
        toggle.accessibilityLabel = "Sync all comics with iCloud"
        toggle.accessibilityHint = toggle.isOn ? "Turns iCloud sync off on this device." : "Shows what will be uploaded before asking for consent."
        cell.accessoryView = toggle
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "plus.icloudToggle"
        return cell
    }

    private func syncNowCell() -> UITableViewCell {
        let cell = subtitleCell(reuseIdentifier: "SyncNow")
        let enabled = cloud.enabled && !cloud.isSyncing && !isUpdatingCloudPreference
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: "arrow.triangle.2.circlepath")
        content.imageProperties.tintColor = enabled ? view.tintColor : .tertiaryLabel
        content.text = "Sync Now"
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.textProperties.color = enabled ? view.tintColor : .tertiaryLabel
        content.textProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryView = cloud.isSyncing ? activityIndicator() : nil
        cell.selectionStyle = enabled ? .default : .none
        cell.isUserInteractionEnabled = enabled
        cell.accessibilityIdentifier = "plus.syncNow"
        cell.accessibilityHint = "Starts iCloud sync for the current library."
        return cell
    }

    private func cloudStatusCell() -> UITableViewCell {
        let cell = subtitleCell(reuseIdentifier: "CloudStatus")
        var content = cell.defaultContentConfiguration()
        content.image = UIImage(systemName: cloudStatusSymbolName)
        content.imageProperties.tintColor = cloud.lastError == nil ? .secondaryLabel : .systemRed
        content.text = "Sync Status"
        content.secondaryText = cloudStatusText
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.secondaryTextProperties.color = cloud.lastError == nil ? .secondaryLabel : .systemRed
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        cell.accessoryView = cloud.isSyncing ? activityIndicator() : nil
        cell.accessibilityIdentifier = "plus.syncStatus"
        return cell
    }

    private func subtitleCell(reuseIdentifier: String) -> UITableViewCell {
        if let cell = tableView.dequeueReusableCell(withIdentifier: reuseIdentifier) {
            cell.accessoryView = nil
            cell.accessoryType = .none
            cell.isUserInteractionEnabled = true
            return cell
        }
        return UITableViewCell(style: .subtitle, reuseIdentifier: reuseIdentifier)
    }

    private func activityIndicator() -> UIActivityIndicatorView {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.startAnimating()
        indicator.accessibilityLabel = "In progress"
        return indicator
    }

    private var purchaseTitle: String {
        if let price = store.displayPrice {
            return "Get Plus · \(price) once"
        }
        return "Buy ComicReader Plus"
    }

    private var purchaseStatusText: String {
        switch store.status {
        case .idle:
            return "Connect to the internet to load the current one-time price."
        case .loading:
            return "Checking your purchase and loading the current App Store price…"
        case .ready:
            return store.isUnlocked ? "ComicReader Plus is active." : "The price shown is supplied by the App Store for your account and region."
        case .purchasing:
            return "Completing your purchase with the App Store…"
        case .purchasePending:
            return "The purchase is waiting for approval. ComicReader Plus will unlock after the App Store confirms it."
        case .purchaseCancelled:
            return "The purchase was cancelled."
        case .restoring:
            return "Checking this Apple Account for an earlier purchase…"
        case .restored:
            return store.isUnlocked ? "ComicReader Plus was restored." : "No ComicReader Plus purchase was found for this Apple Account."
        case .failed:
            return store.error?.localizedDescription ?? "The App Store request could not be completed."
        @unknown default:
            return "The App Store status is unavailable."
        }
    }

    private var cloudSwitchIsOn: Bool {
        cloud.optedIn
    }

    private var cloudStatusText: String {
        var components = [cloud.lastError?.localizedDescription ?? cloud.statusMessage]
        if let lastSyncDate = cloud.lastSyncDate {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            components.append("Last synced \(formatter.string(from: lastSyncDate))")
        }
        return components.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var cloudStatusSymbolName: String {
        switch cloud.status {
        case .ready:
            return "checkmark.icloud"
        case .syncing, .downloading:
            return "arrow.triangle.2.circlepath.icloud"
        case .waitingForNetwork:
            return "wifi.slash"
        case .quotaExceeded, .failed, .iCloudUnavailable, .accountChanged:
            return "exclamationmark.icloud"
        case .disabled, .notEntitled, .optInRequired:
            return "icloud.slash"
        @unknown default:
            return "icloud"
        }
    }

    private func purchase() {
        if store.isUnlocked {
            completeUnlockFlowIfNeeded()
            return
        }
        guard !store.isBusy else {
            return
        }
        store.purchase { [weak self] unlocked, error in
            guard let self else {
                return
            }
            self.tableView.reloadData()
            if let error {
                self.abandonUnlockFlow()
                self.presentError(error, title: "Purchase Could Not Be Completed")
            } else if unlocked {
                self.completeUnlockFlowIfNeeded()
            } else if !unlocked, self.store.status == .purchasePending {
                self.presentMessage(title: "Purchase Pending",
                                    message: "The App Store will notify ComicReader after the purchase is approved.")
            } else {
                self.abandonUnlockFlow()
            }
        }
    }

    private func restore() {
        guard !store.isBusy else {
            return
        }
        store.restore { [weak self] unlocked, error in
            guard let self else {
                return
            }
            self.tableView.reloadData()
            if let error {
                self.abandonUnlockFlow()
                self.presentError(error, title: "Restore Could Not Be Completed")
            } else if unlocked {
                if self.onUnlock != nil {
                    self.completeUnlockFlowIfNeeded()
                } else {
                    self.presentMessage(title: "Purchase Restored",
                                        message: "ComicReader Plus is active on this device.")
                }
            } else {
                self.abandonUnlockFlow()
                self.presentMessage(title: "No Purchase Found",
                                    message: "No ComicReader Plus purchase was found for this Apple Account.")
            }
        }
    }

    private func abandonUnlockFlow() {
        unlockContinuation.abandon()
        updatePurchaseToolbar()
    }

    private func completeUnlockFlowIfNeeded() {
        guard !mayBeLeavingHierarchy,
              store.isUnlocked,
              let callback = unlockContinuation.consume() else { return }
        updatePurchaseToolbar()
        returnToOrigin(completion: callback)
    }

    private func returnToOrigin(completion: (() -> Void)?) {
        let completionAfterTransition: () -> Void = {
            if let completion {
                completion()
            }
        }

        if let navigationController,
           let ownIndex = navigationController.viewControllers.firstIndex(where: { $0 === self }) {
            if ownIndex > 0 {
                let origin = navigationController.viewControllers[ownIndex - 1]
                navigationController.popToViewController(origin, animated: true)
                if let coordinator = navigationController.transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { context in
                        guard !context.isCancelled else {
                            self.onUnlock = completion
                            return
                        }
                        completionAfterTransition()
                    }
                } else {
                    completionAfterTransition()
                }
                return
            }

            if navigationController.presentingViewController != nil {
                navigationController.dismiss(animated: true, completion: completionAfterTransition)
                return
            }
        }

        if presentingViewController != nil {
            dismiss(animated: true, completion: completionAfterTransition)
        } else {
            completionAfterTransition()
        }
    }

    @objc private func cloudSwitchChanged(_ sender: UISwitch) {
        if sender.isOn {
            sender.setOn(false, animated: true)
            presentCloudConsent()
        } else {
            setCloudOptedIn(false)
        }
    }

    private func presentCloudConsent() {
        guard cloud.configured else {
            return
        }

        let alert = UIAlertController(
            title: "Turn On iCloud Sync?",
            message: "ComicReader will upload every comic file in this library, including read and unread status and the current page, to your personal iCloud Drive storage. The files can use significant iCloud storage and will sync to your devices signed in to this iCloud account. Nothing is uploaded until you choose Turn On.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Turn On", style: .default) { [weak self] _ in
            self?.setCloudOptedIn(true)
        })
        present(alert, animated: true)
    }

    private func setCloudOptedIn(_ optedIn: Bool) {
        guard !isUpdatingCloudPreference else {
            return
        }
        isUpdatingCloudPreference = true
        tableView.reloadData()
        cloud.setOptedIn(optedIn) { [weak self] error in
            guard let self else {
                return
            }
            self.isUpdatingCloudPreference = false
            self.tableView.reloadData()
            if let error {
                self.presentError(error, title: "iCloud Sync Could Not Be Changed")
            } else if optedIn {
                self.requestSync()
            }
        }
    }

    private func requestSync() {
        guard cloud.enabled, !cloud.isSyncing else {
            return
        }
        if let delegate {
            delegate.plusViewControllerDidRequestSync(self)
        } else {
            NotificationCenter.default.post(name: CRPlusSyncRequestedNotification, object: self)
        }
    }

    private func presentError(_ error: NSError, title: String) {
        presentMessage(title: title, message: error.localizedDescription)
    }

    private func presentMessage(title: String, message: String) {
        guard presentedViewController == nil else {
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}


/// A real rendering preview that never changes the reader’s paid preferences.
@MainActor
private final class CRPlusFilterPreviewController: UITableViewController {
    private let artwork = CRPlusFilterPreviewController.sampleArtwork()
    private let preview = UIImageView()
    private var selectedPreset = 0
    private var previousToolbarHidden: Bool?

    init() { super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Preview Image Filters"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        preview.contentMode = .scaleAspectFit
        preview.image = artwork
        preview.accessibilityIdentifier = "plus.filterPreview.image"
        preview.isAccessibilityElement = true
        preview.accessibilityLabel = "Original sample comic artwork"
        tableView.tableHeaderView = preview
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let navigationController {
            if previousToolbarHidden == nil {
                previousToolbarHidden = navigationController.isToolbarHidden
            }
            navigationController.setToolbarHidden(true, animated: animated)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent, let navigationController, let previousToolbarHidden {
            navigationController.setToolbarHidden(previousToolbarHidden, animated: animated)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let height = min(280, max(140, tableView.bounds.width * 0.62))
        if preview.frame.height != height || preview.frame.width != tableView.bounds.width {
            preview.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: height)
            tableView.tableHeaderView = preview
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        CRReaderImageFilters.names.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "Try every filter on this sample for free. Plus applies them to your comics. This preview does not change your reading settings or comic files."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = CRReaderImageFilters.names[indexPath.row]
        content.textProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = selectedPreset == indexPath.row ? .checkmark : .none
        cell.accessibilityIdentifier = "plus.filterPreview.\(indexPath.row)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        selectedPreset = indexPath.row
        preview.image = CRReaderImageFilters.render(artwork, preset: selectedPreset)
        preview.accessibilityLabel = "\(CRReaderImageFilters.names[selectedPreset]) sample comic artwork"
        tableView.reloadData()
    }

    fileprivate static func sampleArtwork() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 600, height: 380), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 380))
            let panels = [CGRect(x: 20, y: 20, width: 220, height: 340), CGRect(x: 255, y: 20, width: 325, height: 160), CGRect(x: 255, y: 195, width: 325, height: 165)]
            let colors = [UIColor(red: 0.22, green: 0.67, blue: 0.75, alpha: 1), UIColor(red: 1, green: 0.77, blue: 0.30, alpha: 1), UIColor(red: 0.87, green: 0.39, blue: 0.37, alpha: 1)]
            for (index, panel) in panels.enumerated() {
                colors[index].setFill()
                context.fill(panel)
                UIColor.black.setStroke()
                let border = UIBezierPath(rect: panel)
                border.lineWidth = 4
                border.stroke()
            }
            UIColor(red: 1, green: 0.83, blue: 0.37, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 96, y: 58, width: 90, height: 90)).fill()
            UIColor(red: 0.13, green: 0.21, blue: 0.28, alpha: 1).setFill()
            let hill = UIBezierPath()
            hill.move(to: CGPoint(x: 22, y: 300))
            hill.addLine(to: CGPoint(x: 100, y: 185))
            hill.addLine(to: CGPoint(x: 165, y: 267))
            hill.addLine(to: CGPoint(x: 238, y: 222))
            hill.addLine(to: CGPoint(x: 238, y: 358))
            hill.addLine(to: CGPoint(x: 22, y: 358))
            hill.close()
            hill.fill()
            UIColor.white.setFill()
            UIBezierPath(roundedRect: CGRect(x: 275, y: 38, width: 283, height: 83), cornerRadius: 25).fill()
            ("One more chapter…" as NSString).draw(in: CGRect(x: 294, y: 64, width: 260, height: 45), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24), .foregroundColor: UIColor.black])
            for x in stride(from: 277, through: 551, by: 18) {
                for y in stride(from: 217, through: 331, by: 18) {
                    UIColor.black.withAlphaComponent(0.24).setFill()
                    UIBezierPath(ovalIn: CGRect(x: x, y: y, width: 4, height: 4)).fill()
                }
            }
            ("THE STORY CONTINUES" as NSString).draw(in: CGRect(x: 278, y: 264, width: 280, height: 45), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 19), .foregroundColor: UIColor.black])
        }
    }
}
