# Tests

Tests are grouped by evidence boundary:

- `runtime/`: Node and runtime library checks.
- `addons/`: native addon load and functional tests.
- `integration/`: adapted server and Remote-SSH behavior.
- Device-side tests: must run on a real supported Termux/Android target.

A generic Linux CI runner may validate metadata and build scripts, but cannot
substitute for Bionic device-side integration tests.
