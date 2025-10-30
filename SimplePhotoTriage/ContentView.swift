import SwiftUI
import Photos

struct MonthYear: Hashable {
    let year: Int
    let month: Int
    var done: Bool = false
}

struct ContentView: View {
    @EnvironmentObject var model: PhotoSorterModel

    @State private var available: [MonthYear] = []
    @State private var selectedYear: Int = Calendar.current.component(.year, from: Date())
    @State private var selectedMonth: Int = Calendar.current.component(.month, from: Date())
    @State private var showLegend: Bool = true
    @State private var inTriage: Bool = false
    @State private var hasAccess: Bool = false

    var body: some View {
        ZStack {
            if hasAccess {
                HStack(spacing: 12) {
                    // Left column: Month-Year selector + grid
                    VStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Available Months")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .center)

                            monthYearSelector
                                .frame(maxHeight: 200)

                            Divider()

                            Text("Photo Grid")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .center)

                            ScrollView {
                                GridPreviewView(
                                    assets: model.assets,
                                    selectedAsset: (model.assets.indices.contains(model.currentIndex) ? model.assets[model.currentIndex] : nil),
                                    onSelect: { asset in
                                        if let idx = model.assets.firstIndex(of: asset) {
                                            model.currentIndex = idx
                                            model.loadCurrentImage()
                                            inTriage = true
                                        }
                                    }
                                )
                                .environmentObject(model)
                            }
                        }
                    }
                    .frame(width: 300)
                    .padding()

                    Divider()

                    // Right column: Large viewer + footer
                    VStack(spacing: 12) {
                        contentArea
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        footer
                    }
                    .frame(minWidth: 600, maxWidth: .infinity, minHeight: 600)
                    .padding()
                }

                // Global key catcher
                KeyCatcherView { event in
                    handleKey(event)
                }
                .frame(width: 0, height: 0)

            } else {
                // Waiting for permission
                VStack(spacing: 12) {
                    Text("Waiting for photo library access…")
                        .foregroundColor(.secondary)
                    Button("Request Access") {
                        Task {
                            hasAccess = await requestPhotoLibraryAccess()
                            if hasAccess { await loadAvailableMonthYears() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            Task {
                hasAccess = await requestPhotoLibraryAccess()
                if hasAccess { await loadAvailableMonthYears() }
            }
        }
    }

    // MARK: - Month-Year Selector
    var monthYearSelector: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(available.indices, id: \.self) { index in
                        let item = available[index]
                        HStack(spacing: 8) {
                            Button(action: { available[index].done.toggle() }) {
                                Image(systemName: available[index].done ? "checkmark.square.fill" : "square")
                                    .foregroundColor(available[index].done ? .green : .secondary)
                            }
                            .buttonStyle(.plain)

                            Button {
                                selectedYear = item.year
                                selectedMonth = item.month
                                model.mode = .month(year: selectedYear, month: selectedMonth)
                                Task { await model.loadAssetsForCurrentMode() }
                            } label: {
                                Text("\(DateFormatter.monthSymbolsCached[item.month - 1]) \(String(format: "%d", available[index].year))")
                                    .strikethrough(item.done)
                                    .padding(.vertical, 2)
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        (selectedYear == item.year && selectedMonth == item.month)
                                        ? Color.accentColor.opacity(0.2) : Color.clear
                                    )
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                        .id(index) // 🔹 Important for ScrollViewReader
                    }
                }
            }
            .onChange(of: selectedMonth) { _, newValue in
                scrollToSelected(proxy)
            }
            .onChange(of: selectedYear) { _, newValue in
                scrollToSelected(proxy)
            }
        }
    }

    private func scrollToSelected(_ proxy: ScrollViewProxy) {
        if let index = available.firstIndex(where: { $0.year == selectedYear && $0.month == selectedMonth }) {
            withAnimation {
                proxy.scrollTo(index, anchor: .center)
            }
        }
    }


    // MARK: - Photo Viewer
    @ViewBuilder
    var contentArea: some View {
        if inTriage {
            TriageView(showLegend: $showLegend, onKeyAction: handleKey)
                .environmentObject(model)
        } else {
            VStack {
                Spacer()
                Text("Select a photo from the grid")
                    .foregroundColor(.secondary)
                    .font(.title2)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Footer
    var footer: some View {
        HStack {
            Text("Progress: \(model.progressText.replacingOccurrences(of: ",", with: ""))")
            ProgressView(value: model.progressFraction)
                .frame(width: 300)
            Spacer()
            Button("Undo Last") { model.undoLastAdd() }
                .disabled(model.undoStackIsEmpty)
            Button("Reload") { Task { await model.loadAssetsForCurrentMode() } }
        }
    }

    // MARK: - Load Month-Year List
    func loadAvailableMonthYears() async {
        var monthYearPairs: [MonthYear] = []
        let grouped = model.availableYearsAndMonths()
        for item in grouped {
            for month in item.months {
                monthYearPairs.append(MonthYear(year: item.year, month: month))
            }
        }
        available = monthYearPairs.sorted { lhs, rhs in
            if lhs.year == rhs.year { return lhs.month < rhs.month }
            return lhs.year < rhs.year
        }

        if let first = available.first {
            selectedYear = first.year
            selectedMonth = first.month
            model.mode = .month(year: selectedYear, month: selectedMonth)

            model.onMonthFinished = { [weak model] in
                guard let model = model else { return }

                // Mark current month as done
                if let idx = available.firstIndex(where: { $0.year == selectedYear && $0.month == selectedMonth }) {
                    available[idx].done = true
                    // 🔹 Clear undo stack for this month
                    model.undoStack.removeAll()
                }
                

                // Find next calendar month that exists in available
                var nextYear = selectedYear
                var nextMonth = selectedMonth + 1

                while true {
                    if nextMonth > 12 {
                        nextMonth = 1
                        nextYear += 1
                    }

                    if let next = available.first(where: { $0.year == nextYear && $0.month == nextMonth }) {
                        // Found a valid next month
                        selectedYear = next.year
                        selectedMonth = next.month
                        model.mode = .month(year: selectedYear, month: selectedMonth)
                        Task { await model.loadAssetsForCurrentMode() }
                        break
                    }

                    // If we looped past the last available month, stop
                    if nextYear > (available.map { $0.year }.max() ?? nextYear) {
                        print("✅ No more months to review!")
                        break
                    }

                    // Otherwise, move to the next calendar month
                    nextMonth += 1
                }
            }



            await model.loadAssetsForCurrentMode()
           
            if !model.assets.isEmpty {
                inTriage = true
            }

        }

    }

    // MARK: - Photo Library Authorization
    func requestPhotoLibraryAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                let granted = status == .authorized || status == .limited
                continuation.resume(returning: granted)
            }
        }
    }

    // MARK: - Keyboard Handling
    func handleKey(_ event: NSEvent) {
        guard event.type == .keyDown else { return }
        switch event.keyCode {
        case 126: // ↑
            model.addCurrentAsset(toAlbum: .favorite)
        case 125: // ↓
            model.addCurrentAsset(toAlbum: .deleteLater)
        case 124: // →
            model.addCurrentAsset(toAlbum: .keep)
        case 123: // ←
            model.previous()
            model.undoLastAdd()
        case 6: // ⌘ + Z
            if event.modifierFlags.contains(.command) {
                model.undoLastAdd()
            
            }
        default: break
        
        }
    }
}

// MARK: - Month Names Cache
extension DateFormatter {
    static var monthSymbolsCached: [String] = {
        DateFormatter().monthSymbols
    }()
}

