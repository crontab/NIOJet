# Swift Development Rules

- Prefer minimalist solutions. Target highly skilled engineers — readability is not a priority. Prefer removing or reducing code over adding more.
- No comments unless the logic is non-obvious. No doc comments.
- Prefer computed vars over introducing stored properties.
- Use clear naming that reuses existing terminology, no synonyms. Avoid single-word names when a longer name can be a better descriptor. Local names can be shorter when their purpose is obvious from the few surrounding lines.
- Anything that can be declared private should be private.
- Prefer exhaustive `switch` over a `default` case.
- `else` of an `if` always on its own line.
- Keep function calls, as well as `if` and `guard` conditions on a single line. Don't break them across lines.
- One statement per line. Block bodies (Task { … }, closures, if/else/do/catch) span multiple lines even for a single statement; only a trivial guard … else { return } / { return nil } may stay on one line, a `throw` goes on its own line.
- Chained calls one per line, SwiftUI-modifier style; short closure bodies may stay inline.
- `switch` case labels are indented.
- Swift 6 language mode; no @unchecked Sendable, nonisolated(unsafe) or @preconcurrency without a one-line reason
- Must build on macOS and Linux; swift build and swift test clean before hand-over
- No new package dependencies without asking
