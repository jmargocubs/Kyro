// Runs with the production policy via scripts/run-tvos-rooms-host-checks.sh.
let roomOrder: [TVRoom] = [.home, .watch, .live, .listen]
precondition(TVRoom.allCases == roomOrder, "Rooms must have four ordered destinations.")

enum FixtureCard: Hashable { case movie, series, favorites, library(Int) }
let saved = FixtureCard.library(42)
let available: [FixtureCard] = [.movie, .series, .favorites, saved]

precondition(TVRoomEntryFocus.target(remembered: saved, available: available) == saved)
precondition(TVRoomEntryFocus.target(remembered: saved, available: Array(available.reversed())) == saved)
precondition(TVRoomEntryFocus.target(remembered: .library(88), available: available) == .movie)
precondition(TVRoomEntryFocus.target(remembered: nil, available: available) == .movie)
precondition(TVRoomEntryFocus.target(remembered: saved, available: []) == nil)

precondition(tvVisibleRootsFocusRearm(menuOwnedFocus: false, isShowingRoot: true,
                                     selectedRootWasRemoved: false) == .none)
precondition(tvVisibleRootsFocusRearm(menuOwnedFocus: true, isShowingRoot: false,
                                     selectedRootWasRemoved: true) == .none)
precondition(tvVisibleRootsFocusRearm(menuOwnedFocus: false, isShowingRoot: true,
                                     selectedRootWasRemoved: true) == .content)

precondition(tvQueuedContentHandoffIsCurrent(scheduledGeneration: 2, currentGeneration: 2,
                                             scheduledDestination: TVRoom.live, currentDestination: .live,
                                             isShowingRoot: true, menuOwnsFocus: false))
precondition(!tvQueuedContentHandoffIsCurrent(scheduledGeneration: 2, currentGeneration: 3,
                                              scheduledDestination: TVRoom.live, currentDestination: .live,
                                              isShowingRoot: true, menuOwnsFocus: false))
precondition(!tvQueuedContentHandoffIsCurrent(scheduledGeneration: 2, currentGeneration: 2,
                                              scheduledDestination: TVRoom.live, currentDestination: .watch,
                                              isShowingRoot: true, menuOwnsFocus: false))
precondition(!tvQueuedContentHandoffIsCurrent(scheduledGeneration: 2, currentGeneration: 2,
                                              scheduledDestination: TVRoom.live, currentDestination: .live,
                                              isShowingRoot: false, menuOwnsFocus: false))
precondition(!tvQueuedContentHandoffIsCurrent(scheduledGeneration: 2, currentGeneration: 2,
                                              scheduledDestination: TVRoom.live, currentDestination: .live,
                                              isShowingRoot: true, menuOwnsFocus: true))
precondition(tvMenuOwnsFocus(barFocused: false, panelEntered: false, barClaimPending: true))

enum Bar: Hashable { case live, profile, settings, search }
precondition(TVTopMenuReachabilityPolicy.acceptsFocus(Bar.live, selected: .live,
                                                      barHoldsFocus: false, claimTarget: nil))
precondition(!TVTopMenuReachabilityPolicy.acceptsFocus(Bar.settings, selected: .live,
                                                       barHoldsFocus: false, claimTarget: nil))
precondition(TVTopMenuReachabilityPolicy.acceptsFocus(Bar.settings, selected: .live,
                                                      barHoldsFocus: false, claimTarget: .settings))
precondition(TVTopMenuReachabilityPolicy.acceptsFocus(Bar.search, selected: .live,
                                                      barHoldsFocus: false, claimTarget: .search))
precondition(!TVTopMenuPanelFocusPolicy.participatesInFocus(Bar.profile, focusedBarPanel: nil,
                                                            openPanel: nil, panelEntered: false))

print("20 Rooms host checks passed")
