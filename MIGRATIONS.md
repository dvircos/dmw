# Database migration policy

## Production state observed during the 2026-12-01 audit

- Supabase recorded **47 applied migrations**, from 20261112074413 through 20261124103146.
- The repository contained **30 legacy root-level migration_*.sql files** without a canonical timestamped migration directory.
- Therefore, 17 historical Production migration records did not have a one-to-one source file in the repository. Some root SQL files also consolidate or rename older migrations.
- Do not invent placeholder SQL or replay the root migrations to make the counts match. Recover missing historical source from trusted backups/commit artifacts before attempting a full historical reconstruction.

## Current policy

1. New migrations live in supabase/migrations/ and use a 14-digit timestamp prefix.
2. schema.sql is a bootstrap snapshot only. **Never reapply it to an existing Production database**: it can replace newer RPC definitions with older implementations.
3. .github/workflows/apply-schema.yml is now a manual migration workflow. It calls deploy_agent.apply_migration_file() for one explicitly versioned migration; it does not execute schema.sql.
4. The runner:
   - splits the reviewed SQL into statements;
   - checks the remote supabase_migrations.schema_migrations record;
   - refuses to reuse a version with different content;
   - executes all statements in one database transaction;
   - records the migration in Supabase history in that same transaction;
   - performs post-migration Production assertions before commit.
5. New migrations must be additive/idempotent where practical, must include verification queries, and must be reviewed before the manual Production workflow is run.

## Current hardening migration

- File: supabase/migrations/20261201210416_production_hardening.sql
- Version: 20261201210416
- Name: production_hardening
- Applied in Supabase on 2026-12-01 and recorded in Production migration history.

## Historical reconciliation still required

The 47 migrations already applied in Production remain authoritative. The repository's legacy root migration files are retained for historical reference and have not been blindly moved or replayed. A separate archival task is required to recover the 17 missing historical migration sources and map every legacy root file to its actual Production version. Until that is done, do not claim the full historical migration archive is reconstructed.
