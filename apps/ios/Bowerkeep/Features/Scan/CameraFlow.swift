import SwiftUI

/// Keep the preview stopped while a manual search covers it. Dismissing the
/// sheet starts a new camera run so a late callback cannot affect the new card.
struct CameraFlow: View {
    @State private var model: ScanCameraModel
    @State private var showingSearch = false
    private let catalog: any CardCatalog

    init(model: ScanCameraModel, catalog: any CardCatalog) {
        _model = State(initialValue: model)
        self.catalog = catalog
    }

    var body: some View {
        CameraScreen(model: model, paused: showingSearch) {
            model.stop()
            showingSearch = true
        }
        .sheet(isPresented: $showingSearch) {
            ManualSearchSheet(catalog: catalog)
        }
    }
}
