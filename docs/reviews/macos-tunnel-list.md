# macOS tunnel-list maintenance review

Baseline: [`9a16e4d`](https://github.com/terry-shape/Wayfork/commit/9a16e4da19f40b64bbea5e72131b9d35dee5265c). Static source review only; no live VPN configuration, connection, UI timing or app build was tested. Windows was not reviewed.

## Findings and priorities

1. **High: New group can grow beyond the available vertical space.** The [member picker](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/App/Views/Settings/GroupSettingsViews.swift#L241-L309) lays out every tunnel in a regular stack with no internal scrolling or maximum height. The Create and Cancel buttons sit below it. With a full list, check whether controls become inaccessible on a small screen. Give the picker a bounded scrolling area, keep the footer visible, and preserve selection and member priority when searching.
2. **High: No quick way to find an existing tunnel.** [Settings > Tunnels](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/App/Views/Settings/TunnelsSettingsView.swift#L12-L70) renders all saved rows, followed by groups and New Group. The [menu-bar panel](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/App/Views/Popover/PopoverView.swift#L23-L66) already scrolls, but renders every enabled card. Start with name search and an enabled/disabled filter in Settings, plus a visible New Group action. Keep existing order and tunnel IDs. Add a compact menu-bar view only if the Settings change does not solve the everyday navigation problem.
3. **Medium: Rules search filters rows, not sections.** [Rules Settings](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/App/Views/Settings/RulesSettingsView.swift#L49-L68) builds a section per tunnel and group even when the query produces no matching rules in those sections. Hide empty sections only during a search; keep any section with an in-progress edit and leave routing rule order untouched.
4. **Medium: Subscription selection gets unwieldy before import.** [The subscription checklist](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/App/Views/Settings/AddLinkSheet.swift#L124-L167) scrolls but lacks search. The [existing capacity check](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/App/Views/Settings/AddLinkSheet.swift#L208-L216) is separate. Show remaining slots next to a searchable checklist and retain selected items when filtering. Never silently truncate an import.

## Capacity is a separate change

[The macOS model sets a 32-tunnel maximum](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/WayforkCore/Sources/WayforkCore/Model/Tunnel.swift#L377-L385), and the [store allocates new slots within that range](https://github.com/terry-shape/Wayfork/blob/9a16e4da19f40b64bbea5e72131b9d35dee5265c/macos/WayforkCore/Sources/WayforkCore/Model/Store.swift#L146-L154). A 100-entry subscription preview is therefore not equivalent to 100 saved tunnels in this revision. Do not increase the constant as a UI fix: the slot range also feeds runtime interface and port allocation. If 100 saved profiles are a real requirement, first decide how many must be active simultaneously and separately review persistence, migration and resource usage.

## Acceptance for the first patch

- Use 0, 1 and 32 synthetic saved tunnels, including similar names, mixed protocols and enabled states. Search and clear the filter with the keyboard and confirm that the same tunnel ID is edited or toggled before and after filtering.
- On a small macOS display, confirm New Group, Create and Cancel remain reachable with 32 tunnels. Search, select, clear, then reorder and verify member priority is unchanged except for the explicit reorder.
- Test a 100-entry synthetic subscription preview without live network credentials. Selection survives filtering; available capacity is clear; over-capacity imports are blocked.
- Confirm empty and no-result states are distinct and search/filter actions do not change stored order, enabled states, routing or connection behaviour.

First patch: bounded New Group picker and Settings search. No new dependencies, no data migration, no runtime changes.
