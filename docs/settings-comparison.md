# Mac settings comparison

The comparison uses each product’s published instructions. It covers how people can find a control, understand its effect, and reverse a change. It does not measure completion time or user preference.

| Task | How another app handles it | How Aurafall handles it |
| --- | --- | --- |
| Understand motion before changing a setting | [Apple Trackpad](https://support.apple.com/en-ie/guide/mac-help/mh35869/27/mac/27) demonstrates gestures with animations. | In General, Preview moves a pointer between three targets inside the window. Mouse speed controls the glide. Action speed controls the pause at each target. The sample respects Reduce Motion and sends no mouse events. |
| Compare styles | [Apple Appearance](https://support.apple.com/en-euro/guide/mac-help/mchl52e1c2d2/27/mac/27) shows samples of Light, Dark and Auto together. | Appearance shows Glass, Light, Dark and Contrast side by side. Each changes just the reply text and background. |
| See a change in context | [Alfred](https://www.alfredapp.com/help/appearance/) lets you select parts of a preview and edit their colors. | Pick a swatch below the preview to update the sample above the command bar. The desktop is drawn locally and the calendar text is fictional. The preview does not read the screen or calendar. |
| Find a feature by a familiar word | [Raycast](https://manual.raycast.com/settings) lets you search settings with ⌘F and jump to a result. | Search for “Face ID”, “wake name”, “cursor” or “default colors”. The sidebar filters the 14 pages. A single match opens its page. Individual controls are not highlighted. |
| Undo a choice | [VS Code](https://code.visualstudio.com/docs/configure/settings) offers a reset command per setting and filters individual settings. | Restore default colors resets both reply colors in one click and leaves every other setting alone. |

## What the examples mean

- **General** shows the configured shortcut. The displayed pause is the usual delay before checking the screen. It excludes network time and model work, and some actions skip the pause.
- **Speech** shows the current greeting when name listening is on. **My voice** controls whose requests are accepted.
- **Phone** distinguishes a disabled link, a link waiting for a connection, a Mac ready to pair, and a Mac with paired devices. A ready Mac does not guarantee that a particular phone is online. Only approve Face ID when the codes on your own iPhone and Mac match.
- **Notifications** shades the minutes when alerts wait. Overnight schedules wrap across midnight. Setting both times equal leaves no minutes shaded.
- **Usage** shows the share of logged requests handled without AI only when the log contains requests. Opening Settings does not turn on logging.
