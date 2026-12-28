import SwiftUI
import WeightGymWidget
import WidgetKit

/// The widget's design and its data loading live in ArshaanB/widgets. It reads
/// the file that FitnessKit's WidgetSnapshotWriter writes.
@main
struct FitnessTrackerWidgetBundle: WidgetBundle {
    var body: some Widget {
        WeightGymWidget()
    }
}
