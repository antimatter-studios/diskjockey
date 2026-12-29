### Security

- **OAuth loopback ignores probe connections and wrong-state callbacks.** The listener keeps waiting for the redirect matching its expected `state` instead of latching the first local TCP connection, so a local process or speculative browser connection can no longer abort sign-in.
