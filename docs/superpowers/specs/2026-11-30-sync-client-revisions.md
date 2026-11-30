# Sync client: revisions after co-review (to fold into the sync design and the sync-client brief)

Source: co-review session local_08ebca5e-011a-406b-bf88-adbc688cd531, design review 30 Nov.
Server-side items were sent to the Worker agent and appended to the sync design by it.

1. Change detection compares the current snapshot against a saved SHADOW of the last server-acknowledged
   state (file beside state.json), not "before and after a save". Remote changes are applied to state AND
   shadow together, so they never echo. Missing or unreadable state.json or shadow means "rejoin", never a
   batch of deletes. A fresh fallback Personal/Work state must never be diffed as "user deleted everything".
2. Rejoin (device away past tombstone retention, or sign out then in to the same account): match records by id
   first. Local records the shadow says were synced and the server no longer has are dropped. Local records
   never synced are uploaded. True first join (no shadow) keeps everything and matches Spaces by name.
3. Reopened closed tabs get a new id (parity agent told). Tabs that move to a device-only address (browsa://,
   file://, localhost, extension pages, Chromium-engine tabs) are frozen: stop sending updates, do not delete.
4. First join repoints `favoriteID` on local tabs when favourites merge by address, not only Space ids.
   If two tabs in one Space name the same favourite after a merge or a race, the one with the lower id keeps
   ownership and the other becomes a Today tab (deterministic on every device).
5. Address and title are sent by explicit calls from the navigation layer (settled, user-started), as one
   `page` value; they are excluded from the snapshot comparison. When a remote address is applied, the tab's
   local `interactionState` is cleared so a restore cannot bring the old page back.
6. A remote delete or archive of the tab on screen closes it and selects the successor by the shared close
   rule. The Mac archiving a closed window's tabs is an ordinary synced archive move.
7. Excluded Space ids (Agent Space, Private) are passed into the comparison; it does not look them up.
8. Live Folders and the tabs they create are device-local in this release: never sent.
9. Per device, never sent: folder open/closed, sidebar open, selected tab and Space, windowKey,
   interactionState, allowLocalCertificateErrors. Saved Sites sync (kind `saved`). Space appearance syncs.
10. History uploads are deltas in batches with a batch id; frecency and bookmark flag are local.
11. Both apps archive stale tabs at launch before connecting: with sync on, archiving waits until caught up.
12. Before applying a large batch of remote deletes (more than 20 records), save a dated copy of state.json.
13. Lost session keeps the outbox; only a chosen sign-out clears it. Clerk telemetry off. Delete Account asks
    for a fresh email code first.
14. iOS has no dev bundle id. Simulator compile uses PRODUCT_BUNDLE_IDENTIFIER=com.orriginal.browsa.dev on the
    command line. Whether iOS may be RUN in the simulator under that id is Josh's decision.
15. Archive-after: adding 6h and Never to the Mac picker is a visible Mac change; waits on Josh. The synced
    setting must map values both platforms accept.
