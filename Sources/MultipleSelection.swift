import AppKit

extension BrowserController {
    var selectedItems: [MediaItem] { items.filter { selectedURLs.contains($0.url) } }
    var selectedPhotos: [MediaItem] { selectedItems.filter { !$0.isDirectory && !$0.isVideo } }
    var exportingMultipleSelection: Bool { fullWindow == nil && selectedURLs.count > 1 }

    func adoptSelection(_ indexes: IndexSet, primary: Int? = nil) {
        guard !syncingSelection else { return }
        let valid = indexes.filter { items.indices.contains($0) }
        let previous = selected
        selectedURLs = Set(valid.map { items[$0].url })
        if let primary, valid.contains(primary) { selected = items[primary].url }
        else if let selected, selectedURLs.contains(selected) { /* retain the current preview */ }
        else { selected = valid.first.map { items[$0].url } }
        syncSelection()
        preferredGridX = nil
        if selected != previous { loadSelection() }
        else { updateLookControls() }
    }

    func selectAllVisibleItems() { adoptSelection(IndexSet(items.indices)) }
}
