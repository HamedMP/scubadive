# Choosing a computer-use backend for Scubadive

The goal is to finish a spoken task quickly while leaving the person in control of their Mac. For the Mac client, keep the Swift executor. Evaluate [AXorcist](https://github.com/openclaw/AXorcist) first for improving Accessibility lookup and observation. Use [Peekaboo](https://github.com/openclaw/Peekaboo) as a reference for input routing. These are engineering recommendations from source review. No dependency was added and no head-to-head library benchmark was run.

## Two Freefall projects

| Project and source | What we can learn |
| --- | --- |
| [walidboulanouar/freefall, instant.py](https://github.com/walidboulanouar/freefall/blob/67d375713405aab12cea4bc5eadab121d822af71/src/freefall/instant.py) | Route unambiguous commands like named key presses and page scrolls through a short path. In Scubadive, act on the completed tool call once. A second listener acting on transcript fragments could send the same key twice. |
| [walidboulanouar/freefall, Executor.swift](https://github.com/walidboulanouar/freefall/blob/67d375713405aab12cea4bc5eadab121d822af71/app/Sources/FreefallClient/Executor.swift) and [FrameGate.swift](https://github.com/walidboulanouar/freefall/blob/67d375713405aab12cea4bc5eadab121d822af71/app/Sources/FreefallClient/FrameGate.swift) | Bind a target to the app and UI element. Prefer native actions over screen coordinates. A small visual sample can tell when a view changes. Check the specific outcome separately because a blinking caret or video can also change the image. |
| [colonelpanic8/freefall, Rust session](https://github.com/colonelpanic8/freefall/blob/3d9ba477b6ab58761ed1b5f6ca5e809998f1feac/src/session.rs) and [key mapping](https://github.com/colonelpanic8/freefall/blob/3d9ba477b6ab58761ed1b5f6ca5e809998f1feac/src/backend/keys.rs) | This is a separate project for other platforms. Reuse the ideas of single-use commands, fresh frames and platform-specific key aliases. Scubadive uses its own Live API connection. |

## Other libraries worth testing

| Project | Fit | Next experiment |
| --- | --- | --- |
| [AXorcist](https://github.com/openclaw/AXorcist) | Swift Accessibility library for macOS 14 and later. Its [input driver](https://github.com/openclaw/AXorcist/blob/main/Sources/AXorcist/Core/InputDriver.swift) is a useful reference for checking scroll deltas. | Compare scoped element lookup and notifications with the current AX calls in System Settings. Include localized button titles, disabled controls and two rows with identical labels. |
| Peekaboo [press](https://github.com/openclaw/Peekaboo/blob/main/docs/commands/press.md) and [scroll](https://github.com/openclaw/Peekaboo/blob/main/docs/commands/scroll.md) | The closest reference for targeted key sequences and nested panes. | Prefer an identified scroll area or scrollbar when available. Reserve wheel events for views that need them. Verify the scroll position before trying another route so one request cannot scroll twice. |
| [Playwright keyboard](https://playwright.dev/docs/api/class-keyboard) and [actionability](https://playwright.dev/docs/actionability) | Browser regression testing with controlled pages. It can assert DOM focus, key order and resulting state. | Compare the same input trace against WebKit and Chromium. Do not assume a key press waits for the intended page to be focused. |
| [Enigo](https://github.com/enigo-rs/enigo) | Cross-platform Rust input synthesis. It would still need target checks, capture, permissions, and a way to confirm effects. | Investigate for Windows and Linux when those clients become a priority. Test Wayland separately from X11. |
| [Cua](https://github.com/trycua/cua/blob/main/blog/inside-macos-window-internals.md) | Useful for understanding virtualized environments and window routing. Private macOS APIs are a distribution risk under [App Review guideline 2.5.1](https://developer.apple.com/app-store/review/guidelines/#software-requirements). | Keep background desktop experiments in an isolated environment. Avoid private WindowServer dependencies in the Mac app. |
| [OSWorld](https://github.com/xlang-ai/OSWorld) and [MacArena](https://github.com/MacPaw/MacArena) | Evaluation methods. Reset the starting state and verify the resulting app state independently of the model's answer. | Build original fixtures. Check [MacArena's license terms](https://github.com/MacPaw/MacArena/blob/main/LICENSE) before reusing tasks. |

## What build 31 tests

The [input probe](../tests/LiveInputProbe.swift) delivers generated events directly to a hidden native responder and a local WebKit page. It checks ordered key-down and key-up events, repeated directions and signed vertical scrolls. It bypasses the system event queue, real game logic, the model and network. A passing result says nothing about whether a particular browser exposes a usable Accessibility target.

The [manual test matrix](computer-use-tests.md) covers the remaining path. Track time from the end of speech to first visible change, then time to confirmed completion. Report median and 95th percentile separately. Also count unintended input, duplicate actions, unnecessary reviews, incomplete tasks and failed handoffs. Test each approach from the same starting state and include runs where the user takes over mid-action.
