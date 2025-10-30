import Foundation
import Combine
import Photos
import AppKit

@MainActor

final class PhotoSorterModel: ObservableObject {

    // MARK: - Mode
    enum Mode: Equatable {
        case month(year: Int, month: Int)
    }

    @Published var mode: Mode = .month(
        year: Calendar.current.component(.year, from: Date()),
        month: Calendar.current.component(.month, from: Date())
    )

    // MARK: - Assets & Image State
    @Published private(set) var assets: [PHAsset] = []
    @Published var currentIndex: Int = 0
    @Published var currentImage: NSImage? = nil
    @Published var isLoadingImage: Bool = false // 🔹 track loading for navigation
    @Published var onMonthFinished: (() -> Void)?

    // Thumbnail cache for grid preview
    @Published var thumbnails: [String: NSImage] = [:]

    // MARK: - Albums
    var favoriteAlbum: PHAssetCollection?
    var deleteLaterAlbum: PHAssetCollection?
    var keepAlbum: PHAssetCollection?


    // MARK: - Undo Stack
    /// Stores (asset, album) pairs for undo.
    var undoStack: [(PHAsset, PHAssetCollection)] = []

    // MARK: - Managers
    private let imageManager = PHCachingImageManager()
    private let triageSize = CGSize(width: 1200, height: 1200)
    private let thumbnailSize = CGSize(width: 60, height: 60)

    // MARK: - Enums
    enum AlbumType { case favorite, deleteLater, keep }

    // MARK: - Setup
    func requestAuthorizationIfNeeded() {
        PhotoManager.shared.requestAuthorization { status in
            guard status == .authorized || status == .limited else { return }
            self.createStandardAlbumsIfNeeded()
            Task { await self.loadAssetsForCurrentMode() }
        }
    }

    func createStandardAlbumsIfNeeded() {
        let albumNames = ["Favorite", "Delete Later", "Keep"]
        let group = DispatchGroup()

        for name in albumNames {
            group.enter()
            PhotoManager.shared.getOrCreateAlbum(named: name) { album in
                switch name {
                case "Favorite": self.favoriteAlbum = album
                case "Delete Later": self.deleteLaterAlbum = album
                case "Keep": self.keepAlbum = album
                default: break
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            print("✅ Albums ready (existing or created).")
        }
    }

    // MARK: - Asset Loading
    func loadAssetsForCurrentMode() async {
        let fetched: [PHAsset]

        switch mode {
        case .month(let year, let month):
            fetched = PhotoManager.shared.fetchAssets(year: year, month: month)
        }

        assets = fetched
        currentIndex = 0
        thumbnails = [:]
        prefetchThumbnails(for: assets)
        loadCurrentImage()
    }

    func availableYearsAndMonths() -> [(year: Int, months: [Int])] {
        PhotoManager.shared
            .availableYearsAndMonths()
            .map { ($0.year, Array($0.months).sorted()) }
    }

    // MARK: - Thumbnails
    private func prefetchThumbnails(for assets: [PHAsset]) {
        imageManager.startCachingImages(
            for: assets,
            targetSize: thumbnailSize,
            contentMode: .aspectFill,
            options: nil
        )
    }

    func requestThumbnail(for asset: PHAsset) async -> NSImage? {
        if let cached = thumbnails[asset.localIdentifier] { return cached }

        return await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .fastFormat
            options.resizeMode = .fast
            options.isSynchronous = false

            imageManager.requestImage(
                for: asset,
                targetSize: thumbnailSize,
                contentMode: .aspectFill,
                options: options
            ) { image, _ in
                if let img = image {
                    Task { @MainActor in
                        self.thumbnails[asset.localIdentifier] = img
                        continuation.resume(returning: img)
                    }
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Image Display
    func loadCurrentImage() {
        currentImage = nil
        guard assets.indices.contains(currentIndex) else { return }

        isLoadingImage = true

        let asset = assets[currentIndex]
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isSynchronous = false

        imageManager.requestImage(
            for: asset,
            targetSize: triageSize,
            contentMode: .aspectFit,
            options: options
        ) { [weak self] image, _ in
            DispatchQueue.main.async {
                self?.currentImage = image
                self?.isLoadingImage = false
            }
        }

        prefetchAdjacentImages()
    }

    private func prefetchAdjacentImages() {
        let indicesToPrefetch = [
            currentIndex + 1,
            currentIndex + 2,
            currentIndex + 3,
            currentIndex + 4,
            currentIndex + 5,
            currentIndex + 6,
            currentIndex + 7,
            currentIndex + 8,
            currentIndex + 9,
            currentIndex + 10,
            currentIndex - 1,
            currentIndex - 2
        ].filter { assets.indices.contains($0) }

        guard !indicesToPrefetch.isEmpty else { return }

        let assetsToCache = indicesToPrefetch.map { assets[$0] }
        imageManager.startCachingImages(
            for: assetsToCache,
            targetSize: triageSize,
            contentMode: .aspectFit,
            options: nil
        )
    }

    // MARK: - Album Actions
    func addCurrentAsset(toAlbum albumType: AlbumType) {
        guard assets.indices.contains(currentIndex) else { return }
        let asset = assets[currentIndex]

        let album: PHAssetCollection?
        switch albumType {
        case .favorite: album = favoriteAlbum
        case .deleteLater: album = deleteLaterAlbum
        case .keep: album = keepAlbum
        }

        guard let album = album else { return }

        PhotoManager.shared.add(asset, to: album) { success, error in
            DispatchQueue.main.async {
                if success {
                    self.undoStack.append((asset, album))
                    self.next()
                } else if let error = error {
                    print("❌ Failed to add asset: \(error.localizedDescription)")
                }
            }
        }
    }

    func undoLastAdd() {
        guard let last = undoStack.popLast() else { return }
        let (asset, album) = last

        PHPhotoLibrary.shared().performChanges({
            PHAssetCollectionChangeRequest(for: album)?.removeAssets([asset] as NSArray)
        }) { success, error in
            if let error = error {
                print("❌ Undo failed: \(error.localizedDescription)")
            } else {
                print("↩️ Removed asset from \(album.localizedTitle ?? "album")")
            }
        }
    }

    // MARK: - Navigation (blocked while loading)
    func next() {
        guard !isLoadingImage else { return }
        if currentIndex < assets.count - 1 {
            currentIndex += 1
            loadCurrentImage()
        } else {
            currentImage = nil
            onMonthFinished?()  // 🔹 Notify that this month’s review is complete
        }
    }


    func previous() {
        guard !isLoadingImage else { return }
        if currentIndex > 0 {
            currentIndex -= 1
            loadCurrentImage()
        }
    }

    // MARK: - Progress (optional)
    var progressFraction: Double {
        guard assets.count > 0 else { return 0.0 }
        return Double(currentIndex + 1) / Double(assets.count)
    }

    var progressText: String {
        guard assets.count > 0 else { return "0 / 0" }
        return "\(currentIndex + 1) / \(assets.count)"
    }

    var undoStackIsEmpty: Bool { undoStack.isEmpty }
    var undoStackCount: Int { undoStack.count }
}

