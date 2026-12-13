### Changed

- **A mount that needs the virtual disk extension waits in the library, not only in the app.** `SystemExtensionActivation.mountDecision` decides whether a mount submits a request, waits for the one already running, attaches, or reports the state only the user can clear, so the waiting is driven by the host-free library tests instead of only by `SystemExtensionActivator` (#619).
