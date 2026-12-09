import Foundation

/// LLM-ready instructions for writing Kitty hint provider scripts
/// (`hint-providers/*.js`), copied from Mouse -> Kitty Link Hints.
enum TerminalHintProviderInstructions {
    static let exampleScript = """
    // uuid.js — highlight UUIDs in kitty output and offer actions in the popover.
    var kind = "UUID"
    var actionKey = "o"
    var actionLabel = "Inspect UUID"
    var actor = "~/bin/inspect-uuid"

    function matcher(screen) {
      var re = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/ig
      var out = []
      var m
      while ((m = re.exec(screen.text)) !== null) {
        var id = m[0]
        out.push({
          start: m.index,
          end: m.index + id.length,
          value: id,
          defaultAction: { copy: true },
          actions: [
            { actionKey: "o", actionLabel: "Inspect UUID", actor: actor },
            { actionKey: "y", actionLabel: "Copy UUID", copy: true }
          ]
        })
      }
      return out
    }
    """

    static func text(directory: URL = TerminalHintProviderStore.defaultDirectory()) -> String {
        """
        Write a Kitty Hint Provider script for Key Monster's Click Hints mode.

        When Click Hints triggers inside kitty (including inside tmux), every provider script is \
        given the current screen text and can emit extra hintable targets alongside URLs and files. \
        Save the provider as a single JavaScript file at:

          \(directory.path)/<name>.js

        Scripts reload automatically whenever files in that folder change.

        Shape of a script:

        - Define a global `matcher(screen)` function. `screen` is `{ text: string, cwd: string }`, \
        where `text` is the visible terminal text with soft-wrapped lines already joined.
        - Optional top-level defaults:
          - `kind`: short uppercase pill label for the popover header (defaults to the filename stem).
          - `actionKey`: single lowercase letter shown in the popover (e.g. "o").
          - `actionLabel`: label shown in the popover (e.g. "Inspect UUID").
          - `actor`: path to a script file (e.g. "~/bin/inspect-uuid") run when the action is picked.
        - `matcher(screen)` returns an array of match objects. Each match may include:
          - `start`, `end`: UTF-16 offsets into `screen.text` (recommended so wrapped or duplicate \
        matches get placed on the exact cells). If omitted, `value` (or `match`) is matched by text.
          - `value` (or `match`): the matched string passed to actions and scripts.
          - `summary`: optional short header text for the popover (defaults to `value`).
          - `kind`: optional override for the popover kind pill.
          - `defaultAction`: optional `{ copy: true | string } | { url: string } | { actor: path }` \
        run when the hint label is typed without holding Shift. When omitted, typing the label \
        opens the action popover directly.
          - `actions`: optional array of `{ actionKey, actionLabel, subtitle?, actor? | url? | copy? }`. \
        If omitted, top-level or item-level `actionKey`, `actionLabel`, and `actor` are used.
        - When an `actor` script runs, it receives `value` as `$1` and these environment variables:
          `KEYMONSTER_MATCH`, `KEYMONSTER_PROVIDER_KIND`, `KEYMONSTER_CWD`, \
        `KEYMONSTER_ACTION_KEY`, `KEYMONSTER_ACTION_LABEL`, and `KEYMONSTER_KITTY_SOCKET`.
        - `matcher(screen)` runs in plain JavaScriptCore (ES2015+ standard library only; no console, \
        fetch, timers, filesystem, or shell). Keep it fast and synchronous.

        Complete example (\(directory.path)/uuid.js):

        ```js
        \(exampleScript)
        ```

        Ask me what pattern the provider should match and what actions (script, URL, or copy) \
        it should perform, then write the script(s).
        """
    }
}
