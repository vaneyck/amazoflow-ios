# Conformance fixtures

These are language-neutral scenarios that **both** native cores (Swift and Java) must pass. A behaviour change starts here. Fixtures are added in WS7 as each module is built. Only the layout and format are defined now.

## Layout

```
fixtures/
  outbox/      enqueue/coalesce/evict scenarios
  sync/        batch building, server responses → retries, deletions, version pulls
  profile/     previous profile + new readings → expected delta
  scheduler/   plan + clock + timezone + tracked events + receipts → expected OS schedule & receipts
  gate/        remote config + events → what is sent in full / as catalog ping / dropped
  deeplink/    link + allowlist → open in app | foreground only (+ receipt)
  validity/    event rules + server check results → show | cancel
  dedupe/      push + local copies of one nid → what is cancelled
  reconcile/   previous plan + new plan → what is cancelled, scheduled or kept
```

## Format (one JSON file per scenario)

```jsonc
{
  "name": "scheduler/cancel-on-event-ios",
  "platforms": ["ios", "android"],          // or a single platform for intentional asymmetry
  "given": {
    "now": "2026-12-02T15:00:00+03:00",
    "timezone": "Africa/Nairobi",
    "plan": { "$ref": "../plans/daily-goal.json" },
    "pending": [],
    "osLimit": 50
  },
  "when": [
    { "action": "reconcile" },
    { "action": "track", "event": "CompleteLesson", "at": "2026-12-02T16:00:00+03:00" }
  ],
  "then": {
    "pending": [],                               // expected OS pending set after all steps
    "receipts": [
      { "nid": "n_daily_2026-12-02", "type": "scheduled" },
      { "nid": "n_daily_2026-12-02", "type": "cancelled", "reason": "invalid_event" }
    ]
  }
}
```

The test runners on each platform load every fixture whose `platforms` list includes them. They inject a fake clock, a fake OS scheduler, a fake HTTP server and a fake device info source, then assert `then`.

## First fixtures to write (M1/M2)

- `outbox/coalesce-profile-latest-wins`
- `outbox/evict-low-priority-first`
- `sync/retry-429-honours-retry-after`
- `sync/duplicate-items-deleted`
- `sync/version-change-triggers-plan-pull`
- `profile/timezone-change-delta`
- `scheduler/quiet-hours-shift`
- `scheduler/nearest-50`
- `scheduler/dst-london`
- `scheduler/zone-device-travel`
- `validity/event-cancels`
- `validity/unknown-shows`
- `validity/server-false-cancels`
- `dedupe/push-cancels-local`
- `reconcile/superseded`
- `gate/unmapped-catalog-ping-once-per-session`
- `gate/newly-mapped-event-sent-in-full`
- `deeplink/foreign-domain-foreground-only`
