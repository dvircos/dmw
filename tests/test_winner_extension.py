import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MIGRATION = ROOT / "supabase" / "migrations" / "20261201210000_production_hardening.sql"
EXT = ROOT / "winner-extension"


class WinnerExtensionTests(unittest.TestCase):
    def test_manifest_is_mv3_and_declares_all_scripts(self):
        manifest = json.loads((EXT / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["manifest_version"], 3)
        self.assertEqual(manifest["version"], "2.6.0")
        scripts = {
            name
            for entry in manifest["content_scripts"]
            for name in entry["js"]
        }
        self.assertEqual(scripts, {"page-hook.js", "winner-content.js", "app-bridge.js"})
        self.assertEqual(manifest["background"]["service_worker"], "background.js")

    def test_extension_serializes_refresh_token_rotation(self):
        background = (EXT / "background.js").read_text(encoding="utf-8")
        self.assertIn("let tokenRefreshPromise=null", background)
        self.assertIn("if(tokenRefreshPromise) return tokenRefreshPromise", background)
        self.assertIn("if(tokenRefreshPromise===pending)tokenRefreshPromise=null", background)
        self.assertIn("senderUrl.startsWith", background)
        self.assertNotIn("service_role", background.lower())

    def test_winner_parser_normalizes_shortened_team_names(self):
        parser = (EXT / "winner-content.js").read_text(encoding="utf-8")
        for alias in (
            "hbeersheva", "netanya", "sakhnin", "hullcity",
            "aekathens", "clubbrugge", "deportivolacoruna",
            "galatasaray", "sportingcp",
        ):
            self.assertIn(alias, parser)
        self.assertIn("teamKey(label) === teamKey(home)", parser)
        self.assertIn("teamKey(label) === teamKey(away)", parser)

    def test_unmatched_events_are_retained_but_successes_are_removed(self):
        background = (EXT / "background.js").read_text(encoding="utf-8")
        self.assertIn("unmatchedSamples", background)
        self.assertIn("const unmatchedKeys=new Set(msg.unmatchedSamples.map(key))", background)
        self.assertIn("return !unchanged||unmatchedKeys.has(key(m))", background)

    def test_migration_has_aliases_and_uses_one_candidate_for_markets(self):
        sql = MIGRATION.read_text(encoding="utf-8")
        self.assertIn("when k in ('hbeersheva'", sql)
        self.assertIn("when k in ('sakhnin'", sql)
        self.assertIn("when k in ('netanya'", sql)
        self.assertIn("when k in ('hull','hullcity'", sql)
        markets = sql.split("create or replace function public.import_winner_markets", 1)[1]
        self.assertIn("public.winner_team_match_key(g.home_team)", markets)
        self.assertIn("select count(*), min(g.id)", markets)
        self.assertIn("if v_candidates <> 1 then continue", markets)
        self.assertIn("jsonb_typeof(item->'outcomes') is distinct from 'array'", markets)

    def test_migration_protects_profiles_and_adds_atomic_balance_ledger(self):
        sql = MIGRATION.read_text(encoding="utf-8")
        self.assertIn("revoke select on table public.profiles from public, anon", sql)
        self.assertIn("create policy profiles_read_own", sql)
        self.assertIn("create table if not exists public.transactions", sql)
        self.assertIn("create trigger profiles_balance_ledger", sql)
        self.assertIn("create trigger bets_balance_context", sql)
        self.assertIn("create trigger tournament_participants_balance_context", sql)
        self.assertIn("transaction_id', txid_current()", sql)

    def test_migration_handles_cancellation_and_closes_stale_markets(self):
        sql = MIGRATION.read_text(encoding="utf-8")
        self.assertIn("settle_cancelled_1x2_bets_trigger", sql)
        self.assertIn("sync_sportstats_cancelled", sql)
        self.assertIn("sync_sportstats_reschedule", sql)
        self.assertIn("set active=false, settled_at=coalesce", sql)
        self.assertIn("update public.winner_markets wm", sql)

    def test_repeat_bets_remain_allowed(self):
        sql = MIGRATION.read_text(encoding="utf-8").lower()
        self.assertNotRegex(sql, r"unique\s*\(\s*user_id\s*,\s*game_id\s*\)")
        self.assertNotIn("add constraint unique_user_game", sql)


    def test_migration_runner_splits_dollar_quoted_plpgsql_functions_safely(self):
        from deploy_agent import split_sql
        statements = split_sql(MIGRATION.read_text(encoding="utf-8"))
        self.assertGreater(len(statements), 25)
        self.assertTrue(any("create or replace function public.import_winner_odds" in item for item in statements))
        self.assertTrue(any("create or replace function public.annotate_tournament_balance_transaction" in item for item in statements))

    def test_schema_workflow_never_reapplies_baseline_schema(self):
        workflow = (ROOT / ".github" / "workflows" / "apply-schema.yml").read_text(encoding="utf-8")
        self.assertIn("apply_migration_file", workflow)
        self.assertIn("20261201210000", workflow)
        self.assertNotIn("apply_schema(", workflow)
        self.assertNotIn("schema.sql", workflow)


if __name__ == "__main__":
    unittest.main()
