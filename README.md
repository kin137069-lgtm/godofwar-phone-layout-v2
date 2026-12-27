# God of War phone layout v2 (private test build)

Nine icon touch controls with long-press / double-tap / flick gestures,
injected as `GowV2Overlay.dylib` into a copy of the build13 IPA Hamza
sent. This repo holds only the overlay source and the build workflow;
no game data is committed — CI fetches the IPA from Drive, verifies its
SHA-256, injects, and uploads the result as a workflow artifact.

Private test only, not a release. The injected IPA must be re-signed by
the sideload installer (SideStore/AltStore), like any injected IPA.
Unproven until tested on device (iPhone 11 Pro).

Editor fix (2026-12-27): hooks GowShellVC touchLayout so the launcher
Touch Layout entry opens the v2 nine-control editor (drag/pinch/opacity/
size/reset, no PS2 pad button), migrates old saved layout/opacity once,
relabels Finger look to Swipe evade, and logs v2 load proof to GOW.log
and GOW2.log. Previous test showed the old editor because only the
in-game overlay was hooked.
