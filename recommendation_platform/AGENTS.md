# Recommendation Platform

## Role

This module owns shared source contracts, the four-table MVP serving schema,
health/acceptance checks and the operational runner. Ranking remains inside the
five independent recommendation modules.

## Files

- `sql/00_source_contract.sql`: creates schema `recommendation`, empty adapter
  views, validation helper and configure procedures.
- `sql/install_mvp.sql`: idempotent installer for serving and operations.
- `tools/run_mvp_jobs.py`: independently selectable, quality-gated scheduler command.

## Boundaries

- Reads existing company relations through views; never copies raw business data.
- Normalizes bigint/UUID/string IDs to `text` at the adapter boundary.
- Reads behaviour through `v_behaviour_events`; it does not copy raw events.
- Owns exactly four physical recommendation tables.
- Top Seller is a live view; Reorder shares `customer_recommendations` with
  User-CF under a separate recommendation type.

## Deployment

Run `sql/install_mvp.sql`, then configure order/product/event adapters.

## MVP upgrades

- Confirm real order status semantics, returns/refunds and timezone.
- Add schema/data-contract tests against anonymized company samples.
- Restrict DB permissions: source views read-only; module schema write only.
- Add migration versioning instead of manually running loose SQL files.
- Define data freshness/watermark and late-arriving update policy.
