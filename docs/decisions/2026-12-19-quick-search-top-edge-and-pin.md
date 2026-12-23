# Quick Search movement and pin state

[One top edge and one spacing scale](2026-12-21-one-top-edge-and-spacing-scale.md) replaces the center grip, the pin size and its place and the height of the strip, now 8 points, and lets every part of a header except its controls move the panel. The rest still holds.

Quick Search uses the full width of its top 12 points as a drag surface in search, moment detail and replay. The center grip remains a visual hint. The strip stops above the existing header controls so text selection, search focus and header actions keep their own hit targets.

The pin keeps its separate 26 by 18 point target. A filled pin means pinned; a slashed pin means unpinned. Color reinforces the symbol. Hover help and accessibility state describe whether the panel stays open when focus moves elsewhere and which action changes that behavior. Pinning never saves a recording.

The drag implementation, window placement, dismissal rules, shortcut defaults and access checks stay as they are. Fixture tests cover left and right edge hits and movement across search, detail and replay, focus preservation, pin targeting and accessible state changes. These are synthetic checks; they do not establish live app behavior.
