#if os(tvOS)
import SwiftUI

struct TVAppearanceSettingsPane: View {
    let detailFocus: FocusState<TVSettingsDetailFocus?>.Binding
    let presentPicker: (TVSettingsPickerRequest) -> Void

    @AppStorage(TVSeriesLayout.storageKey) private var seriesLayout = TVSeriesLayout.adaptive

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TVSettingsSectionHeader("Series")
            TVSettingsPickerRow(title: "Series Detail Layout", value: seriesLayout.title) {
                presentPicker(TVSettingsPickerRequest(
                    title: "Series Detail Layout",
                    options: TVSeriesLayout.allCases.map {
                        TVSettingsOption(id: $0.rawValue, label: $0.title, detail: $0.summary)
                    },
                    selection: Binding(
                        get: { seriesLayout.rawValue },
                        set: { seriesLayout = TVSeriesLayout(rawValue: $0) ?? .adaptive }
                    ),
                    returnFocus: .top
                ))
            }
            .focused(detailFocus, equals: .top)
            TVSettingsFooter(seriesLayout.summary)
        }
    }
}
#endif
