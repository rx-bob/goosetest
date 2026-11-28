// Ephemeral runner hooks for this repository: the generated call uses the module's last
// path segment, so this facade exposes the self-host fixture lifecycle under one namespace.
namespace hooks;

import test_support.selfhost;

fn prepare() -> bool {
    return selfhost_support::prepare();
}

fn cleanup() -> bool {
    return selfhost_support::cleanup();
}
