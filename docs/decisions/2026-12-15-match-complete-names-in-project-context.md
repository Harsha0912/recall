# Match complete repository names in project context

When the working folder is named `app`, a visit to `apple.com` or a window titled `WhatsApp` should not tell Claude when the user last worked on that project.

For the project section of `get_current_context`, match the folder or origin name without regard to case. Letters, numbers, underscores, periods and hyphens continue a name. Allow the repository and Xcode suffixes `.git`, `.xcodeproj` and `.xcworkspace` at the end of a name. A later standalone occurrence in the same title can still match.

This narrows the rule from [the original project briefing](2026-12-15-current-context-says-when-a-project-was-last-worked-on.md). The weekly review and explicit search filters keep their existing behavior. A matching name remains a clue. Different repositories can share one name.
