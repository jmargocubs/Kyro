#if os(tvOS)
import SwiftUI

/// Radio's settings, on the Radio tab rather than in Settings: custom sources, IPTV music, song
/// details, the Discover region, the optional Home rows and statistics reset.
struct TVRadioManagePage: View {
    @State private var custom = KyroRadioCustomSources.shared
    @State private var music = KyroIPTVMusicLibrary.shared
    @State private var library = KyroRadioLibrary.shared
    @State private var tracks = KyroRadioTrackSettings.shared
    @State private var homeRows = KyroTVHomeRows.shared
    @State private var service = LiveTVService.shared
    @State private var editing: KyroRadioCustomSource?
    @State private var isAdding = false
    @State private var countries: [KyroRadioFacet] = []
    @State private var stateText = ""
    @State private var confirmReset = false
    @State private var resetMessage: String?
    @FocusState private var focus: String?

    var body: some View {
        TVRadioPushedPage(focusName: "RadioManage") {
            VStack(alignment: .leading, spacing: 56) {
                TVRadioPageHeader(title: "Manage Radio")
                customSources
                iptvMusic
                songDetails
                region
                home
                statistics
            }
            .padding(.horizontal, TVScreenLayout.pageHorizontalInset)
        }
        .defaultFocus($focus, "custom.add")
        .task {
            stateText = library.preferences.state ?? ""
            countries = ((try? await KyroRadioBrowserClient.shared.facets(.country, limit: 200)) ?? [])
                .sorted { $0.stationCount > $1.stationCount }
        }
        .confirmationDialog("Reset listening statistics?", isPresented: $confirmReset) {
            Button("Reset Statistics", role: .destructive) {
                Task { resetMessage = await KyroRadioPlayer.shared.resetListeningStatistics() ? "Statistics reset." : "Statistics couldn’t be reset." }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears Radio listening time on this Apple TV. Favorites and history stay.")
        }
    }

    // MARK: Custom sources

    private var customSources: some View {
        section("Custom Sources", note: "An M3U playlist address, with an optional XMLTV guide. Up to 20 sources. An iHeartRadio playlist gets song details from iHeartRadio’s own now-playing service. Type on the TV or on your iPhone’s keyboard prompt.") {
            ForEach(custom.sources) { source in
                if editing?.id == source.id {
                    TVRadioSourceForm(source: source, isNew: false, focus: $focus) { result in
                        if let result { custom.save(result); Task { await custom.refresh(result) } }
                        editing = nil
                    }
                } else {
                    sourceRow(source)
                }
            }
            if isAdding {
                TVRadioSourceForm(source: nil, isNew: true, focus: $focus) { result in
                    if let result { custom.save(result); Task { await custom.refresh(result) } }
                    isAdding = false
                }
            } else if custom.sources.count < 20, editing == nil {
                Button { isAdding = true } label: { Label("Add Source", systemImage: "plus") }
                    .buttonStyle(TVKyroChipStyle())
                    .focused($focus, equals: "custom.add")
            }
        }
    }

    private func sourceRow(_ source: KyroRadioCustomSource) -> some View {
        HStack(spacing: 22) {
            TVRadioBrandPlate(brand: source.brand, cornerRadius: 10).frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name).font(.system(size: 27, weight: .semibold)).foregroundStyle(.white)
                Text(sourceStatus(source)).font(.system(size: 21)).foregroundStyle(KyroTheme.textSecondary).lineLimit(1)
            }
            .frame(minWidth: 560, alignment: .leading)
            Button(source.enabled ? "On" : "Off") {
                var copy = source; copy.enabled.toggle(); custom.save(copy)
            }
            .buttonStyle(TVKyroChipStyle(isSelected: source.enabled, fontSize: 23, minHeight: 54))
            .focused($focus, equals: "custom.toggle." + source.id.uuidString)
            // Busy, not disabled (Experimental 10): the focused button disabled itself on press, so
            // focus jumped to a neighbour. Repeat presses are ignored and the status reads "Updating…".
            Button {
                guard !custom.refreshing.contains(source.id) else { return }
                Task { await custom.refresh(source) }
            } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 54))
                .focused($focus, equals: "custom.refresh." + source.id.uuidString)
            Button("Edit") { editing = source }
                .buttonStyle(TVKyroChipStyle(fontSize: 23, minHeight: 54))
                .focused($focus, equals: "custom.edit." + source.id.uuidString)
            Button("Remove", role: .destructive) { custom.delete(source.id) }
                .buttonStyle(TVKyroChipStyle(isDestructive: true, fontSize: 23, minHeight: 54))
                .focused($focus, equals: "custom.remove." + source.id.uuidString)
        }
        .focusSection()
    }

    private func sourceStatus(_ source: KyroRadioCustomSource) -> String {
        if custom.refreshing.contains(source.id) { return "Updating…" }
        let count = custom.stationsBySource[source.id]?.count ?? 0
        var parts = [count > 0 ? "\(count.formatted()) stations" : "Not loaded"]
        if source.guide != nil { parts.append("XMLTV guide") }
        if let error = custom.errors[source.id] { parts.append(error) }
        return parts.joined(separator: " · ")
    }

    // MARK: IPTV music

    private var iptvMusic: some View {
        section("IPTV Music", note: "SiriusXM, Music Choice, Stingray and radio channels from your Live TV providers play here as audio only. Live TV favorites and hidden categories apply. Stream addresses are never stored by Radio.") {
            toggle("Show IPTV music in Radio", isOn: music.preferences.enabled, id: "iptv.enabled") { music.setEnabled($0) }
            if music.preferences.enabled {
                ForEach(service.providers) { provider in
                    let included = !music.preferences.excludedProviders.contains(provider.id)
                    let count = music.indexes.first { $0.providerID == provider.id }?.total
                    toggle("\(provider.name)" + (count.map { " · \($0.formatted()) music channels" } ?? ""),
                           isOn: included, id: "iptv.provider." + provider.id.uuidString) {
                        music.setProvider(provider.id, included: $0)
                    }
                }
                if service.providers.isEmpty {
                    Text("Add a Live TV provider to bring its music channels here.")
                        .font(.system(size: 23)).foregroundStyle(KyroTheme.textSecondary)
                }
            }
        }
    }

    // MARK: Song details

    private var songDetails: some View {
        section("Song Details", note: KyroRadioAlbumArtPolicy.isEnabled
                ? "Songs come from the stream itself, the TV guide or the station’s own service. Song recognition and Music Choice screen reading are not available on Apple TV."
                : "Songs come from the stream itself, the TV guide or the station’s own service. Radio shows station artwork rather than album covers. Song recognition and Music Choice screen reading are not available on Apple TV.") {
            if KyroRadioAlbumArtPolicy.isEnabled {
                toggle("Look up album artwork (artist and title only, from Apple’s iTunes Search)", isOn: tracks.preferences.artworkLookup,
                       id: "songs.artwork") { value in tracks.update { $0.artworkLookup = value } }
            }
            toggle("Keep Recently Played Songs on this Apple TV", isOn: tracks.preferences.recordSongs,
                   id: "songs.record") { value in tracks.update { $0.recordSongs = value } }
        }
    }

    // MARK: Region

    private var region: some View {
        section("Internet Radio Region", note: "Popular stations and Internet Radio pages use this region. Currently \(library.preferences.regionTitle).") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    regionChip("Worldwide", selected: library.preferences.countryCode == nil) {
                        library.updatePreferences { $0.countryCode = nil; $0.countryName = nil; $0.state = nil }
                    }
                    ForEach(countries.prefix(40)) { country in
                        regionChip(country.title, selected: library.preferences.countryCode == country.value) {
                            library.updatePreferences {
                                if $0.countryCode != country.value { $0.state = nil }
                                $0.countryCode = country.value
                                $0.countryName = country.title
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollClipDisabled()
            .focusSection()
            if library.preferences.countryCode != nil {
                HStack(spacing: 20) {
                    TextField("State or province (optional)", text: $stateText)
                        .font(.system(size: 26)).frame(maxWidth: 620)
                        .focused($focus, equals: "region.state")
                        .onSubmit { library.updatePreferences { $0.state = stateText.trimmingCharacters(in: .whitespaces) } }
                    Button("Apply") { library.updatePreferences { $0.state = stateText.trimmingCharacters(in: .whitespaces) } }
                        .buttonStyle(TVKyroChipStyle())
                        .focused($focus, equals: "region.apply")
                }
                .focusSection()
            }
        }
    }

    private func regionChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(TVKyroChipStyle(isSelected: selected, fontSize: 23, minHeight: 54))
            .focused($focus, equals: "region." + title)
    }

    // MARK: Home

    private var home: some View {
        section("Home", note: "Rows appear only when they have something to show.") {
            toggle("Radio row (playing, favorite and recent stations)", isOn: homeRows.showsRadio, id: "home.radio") {
                homeRows.showsRadio = $0
            }
            toggle("Friends on Letterboxd row", isOn: homeRows.showsLetterboxd, id: "home.letterboxd") {
                homeRows.showsLetterboxd = $0
            }
        }
    }

    // MARK: Statistics

    private var statistics: some View {
        section("Statistics", note: resetMessage ?? "Listening statistics are kept on this Apple TV only.") {
            Button(role: .destructive) { confirmReset = true } label: { Label("Reset Listening Statistics", systemImage: "trash") }
                .buttonStyle(TVKyroChipStyle(isDestructive: true))
                .focused($focus, equals: "stats.reset")
        }
    }

    // MARK: Building blocks

    private func section<Content: View>(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.siloHeadline).foregroundStyle(Color.siloOnSurface)
            if let note {
                Text(note).font(.system(size: 22)).foregroundStyle(KyroTheme.textSecondary).frame(maxWidth: 1400, alignment: .leading)
            }
            content()
        }
        .focusSection()
    }

    private func toggle(_ title: String, isOn: Bool, id: String, set: @escaping (Bool) -> Void) -> some View {
        Button { set(!isOn) } label: {
            HStack(spacing: 16) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                Text(title).lineLimit(1)
            }
        }
        .buttonStyle(TVKyroChipStyle(isSelected: isOn, fontSize: 24, minHeight: 60))
        .focused($focus, equals: id)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Add or edit one custom source. Addresses must be web addresses; nothing is fetched until Save.
struct TVRadioSourceForm: View {
    let source: KyroRadioCustomSource?
    let isNew: Bool
    var focus: FocusState<String?>.Binding
    let done: (KyroRadioCustomSource?) -> Void

    @State private var name = ""
    @State private var playlist = ""
    @State private var guide = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            field("Name") { TextField("My Radio Source", text: $name).focused(focus, equals: "form.name") }
            field("Playlist address (M3U)") {
                TextField("https://…", text: $playlist).keyboardType(.URL).focused(focus, equals: "form.playlist")
            }
            field("Guide address (XMLTV, optional)") {
                TextField("https://…", text: $guide).keyboardType(.URL).focused(focus, equals: "form.guide")
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 24, weight: .medium)).foregroundStyle(KyroTheme.accentInk)
            }
            HStack(spacing: 18) {
                Button(isNew ? "Add Source" : "Save", action: save).buttonStyle(TVKyroActionStyle(isPrimary: true))
                    .focused(focus, equals: "form.save")
                Button("Cancel") { done(nil) }.buttonStyle(TVKyroActionStyle())
                    .focused(focus, equals: "form.cancel")
            }
        }
        .padding(28)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .focusSection()
        .onAppear {
            name = source?.name ?? ""
            playlist = source?.playlist.absoluteString ?? ""
            guide = source?.guide?.absoluteString ?? ""
            focus.wrappedValue = "form.name"
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 22, weight: .medium)).foregroundStyle(KyroTheme.textSecondary)
            content().font(.system(size: 26)).frame(maxWidth: 1100).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
    }

    private func save() {
        switch KyroRadioSourceFormInput.validate(name: name, playlist: playlist, guide: guide) {
        case .failure(let failure):
            error = failure.message
        case .success(let value):
            var result = source ?? KyroRadioCustomSource(name: value.name, playlist: value.playlist)
            result.name = value.name
            result.playlist = value.playlist
            result.guide = value.guide
            done(result)
        }
    }
}
#endif
