import unittest
from datetime import datetime, timezone
from unittest.mock import Mock

from sync_sportstats import LEAGUES, SportStatsSync, parse_match


class SportStatsParsingTests(unittest.TestCase):
    def test_confirmed_league_codes_are_fixed_and_unique(self):
        codes = [row[0] for row in LEAGUES]
        self.assertEqual(codes, ["l30", "l6t", "l46", "lml", "l3"])
        self.assertEqual(len(codes), len(set(codes)))

    def test_scheduled_match_is_normalized_from_list_response(self):
        row = {
            "code": "m907x", "status": "NS",
            "start_at": "2026-11-21T12:30:00Z",
            "league_name": "Premier League",
            "home_team": {"code": "t1", "name": "Manchester City"},
            "away_team": {"code": "t2", "display_name": "Fulham"},
        }
        result = parse_match(row, {"code": "l30", "label": "england", "name": "Premier League"})
        self.assertEqual(result["code"], "m907x")
        self.assertEqual(result["home_name"], "Manchester City")
        self.assertEqual(result["away_name"], "Fulham")
        self.assertEqual(result["kickoff"], "2026-11-21T12:30:00+00:00")

    def test_finished_matches_are_never_imported_as_fixtures(self):
        row = {"code": "m1", "status": "FT", "start_at": "2026-11-01T10:00:00Z",
               "home_team": {"code": "a", "name": "A"}, "away_team": {"code": "b", "name": "B"}}
        self.assertIsNone(parse_match(row, {"code": "l30", "label": "england", "name": "Premier League"}))

    def test_incomplete_or_timezone_naive_rows_are_rejected(self):
        league = {"code": "l30", "label": "england", "name": "Premier League"}
        self.assertIsNone(parse_match({"code": "m1", "status": "NS"}, league))
        row = {"code": "m1", "status": "NS", "start_at": "2026-11-21T12:30:00",
               "home_team": {"code": "a", "name": "A"}, "away_team": {"code": "b", "name": "B"}}
        self.assertIsNone(parse_match(row, league))

    def test_team_ids_are_required_for_deterministic_mapping(self):
        row = {"code": "m1", "status": "NS", "start_at": "2026-11-21T12:30:00Z",
               "home_team": {"name": "A"}, "away_team": {"code": "b", "name": "B"}}
        self.assertIsNone(parse_match(row, {"code": "l30", "label": "england", "name": "Premier League"}))


    def test_home_and_away_identity_must_be_distinct(self):
        league = {"code": "lml", "label": "nations", "name": "UEFA Nations League"}
        base = {"code": "m1", "status": "NS", "start_at": "2026-11-21T12:30:00Z",
                "home_team": {"code": "a", "name": "France"},
                "away_team": {"code": "b", "name": "Italy"}}
        self.assertIsNotNone(parse_match(base, league))
        self.assertIsNone(parse_match({**base, "away_team": {"code": "a", "name": "Italy"}}, league))
        self.assertIsNone(parse_match({**base, "away_team": {"code": "b", "name": "France"}}, league))

    def test_hebrew_translation_preserves_distinct_home_away_names(self):
        league = {"code": "lml", "label": "nations", "name": "UEFA Nations League"}
        row = {"code": "m2", "status": "NS", "start_at": "2026-11-21T12:30:00Z",
               "home_team": {"code": "fr", "name": "France"},
               "away_team": {"code": "it", "name": "Italy"}}
        result = parse_match(row, league)
        self.assertEqual(result["home_display"], "צרפת")
        self.assertEqual(result["away_display"], "איטליה")

    def test_club_crest_ids_are_unique_across_distinct_clubs(self):
        from sync_sportstats import CLUBS
        crest_owners = {}
        for alias, (hebrew, crest_id) in CLUBS.items():
            previous = crest_owners.get(crest_id)
            self.assertTrue(previous is None or previous == hebrew,
                            f"crest ID {crest_id} is shared by {previous} and {hebrew} (alias {alias})")
            crest_owners[crest_id] = hebrew

    def test_verified_club_crests_override_provider_supplied_images(self):
        from sync_sportstats import team_logo_url
        wrong = {"logo": "https://crests.football-data.org/64.png"}
        self.assertEqual(team_logo_url(wrong, "Hull"), "https://crests.football-data.org/322.png")
        self.assertEqual(team_logo_url({"logo": "https://example.com/wrong.png"}, "Atl. Madrid"),
                         "https://crests.football-data.org/78.png")


    def test_israeli_club_names_are_translated_and_known_clubs_have_verified_crests(self):
        from sync_sportstats import ISRAEL_CLUB_NAMES, ISRAEL_CLUB_LOGOS, team_display, team_logo_url
        self.assertEqual(team_display("Hapoel Tel Aviv"), "הפועל תל אביב")
        self.assertEqual(team_display("Maccabi Petah Tikva FC"), "מכבי פתח תקווה")
        self.assertEqual(team_display("Hapoel Beer Sheva"), "הפועל באר שבע")
        self.assertEqual(team_display("Ihoud Bnei Sakhnin FC"), "בני סכנין")
        self.assertEqual(team_display("Sakhnin"), "בני סכנין")
        self.assertEqual(team_display("H. Beer Sheva"), "הפועל באר שבע")
        self.assertEqual(team_display("Netanya"), "מכבי נתניה")
        self.assertEqual(team_display("Hull City"), "האל סיטי")
        self.assertEqual(team_logo_url({}, "H. Beer Sheva"), ISRAEL_CLUB_LOGOS["h beer sheva"])
        self.assertEqual(team_logo_url({}, "Netanya"), ISRAEL_CLUB_LOGOS["netanya"])
        self.assertEqual(team_logo_url({}, "Hull City"), "https://crests.football-data.org/322.png")
        self.assertEqual(team_display("Ironi Kiryat Shmona FC"), "עירוני קריית שמונה")
        self.assertEqual(team_display("Hapoel Ramat Gan Givatayim"), "הפועל רמת גן")
        self.assertEqual(team_display("Hap. Ramat Gan"), "הפועל רמת גן")
        self.assertEqual(team_display("Kiryat Shmona"), "עירוני קריית שמונה")
        self.assertEqual(team_logo_url({}, "Hapoel Tel Aviv"), ISRAEL_CLUB_LOGOS["hapoel tel aviv"])
        self.assertEqual(team_logo_url({}, "Maccabi Petah Tikva"), ISRAEL_CLUB_LOGOS["maccabi petah tikva"])
        self.assertEqual(team_logo_url({}, "Sakhnin"), ISRAEL_CLUB_LOGOS["sakhnin"])
        self.assertEqual(team_logo_url({}, "Ironi Kiryat Shmona FC"), ISRAEL_CLUB_LOGOS["ironi kiryat shmona fc"])
        self.assertEqual(team_logo_url({}, "Hapoel Ramat Gan Givatayim"), ISRAEL_CLUB_LOGOS["hapoel ramat gan givatayim"])
        self.assertEqual(team_logo_url({}, "Hap. Ramat Gan"), ISRAEL_CLUB_LOGOS["hap ramat gan"])
        self.assertEqual(team_logo_url({}, "Kiryat Shmona"), ISRAEL_CLUB_LOGOS["kiryat shmona"])
        self.assertGreaterEqual(len(ISRAEL_CLUB_NAMES), 40)
        self.assertGreaterEqual(len(ISRAEL_CLUB_LOGOS), 15)

    def test_national_team_flags_override_provider_supplied_images(self):
        from sync_sportstats import team_logo_url
        self.assertEqual(team_logo_url({"logo": "https://example.com/wrong.png"}, "France"),
                         "https://flagcdn.com/w80/fr.png")

    def test_malaga_uses_official_laliga_crest_not_milan(self):
        from sync_sportstats import team_logo_url
        self.assertEqual(
            team_logo_url({"logo": "https://crests.football-data.org/98.png"}, "Malaga"),
            "https://assets.laliga.com/assets/2019/06/07/xsmall/malaga.png",
        )

    def test_full_time_result_uses_regular_time_team_scores(self):
        row = {
            "status": "FT", "status_code": "final",
            "home_team": {"score": 0}, "away_team": {"score": 1},
            "full_time_score": "[0-1]",
            "periods": [{"period": "FT", "home": 0, "away": 1}],
        }
        self.assertEqual(SportStatsSync.final_score(row), (0, 1))


    def test_aet_and_penalties_use_sportstatsapi_90_minute_full_time_score(self):
        aet = {
            "status": "After Over Time", "status_code": "finished",
            "home_team": {"score": 3}, "away_team": {"score": 2},
            "full_time_score": "1-1",
            "extra_time_score": "3-2",
            "periods": [
                {"period": "1", "label": "1st Half", "home": 1, "away": 0, "cumulative": False},
                {"period": "2", "label": "FT", "home": 1, "away": 1, "cumulative": True},
                {"period": "3", "label": "ET", "home": 3, "away": 2, "cumulative": True},
            ],
        }
        penalties = {
            "status": "After Penalties", "status_code": "after_penalties",
            "home_team": {"score": 5}, "away_team": {"score": 4},
            "full_time_score": "[0-0]",
            "extra_time_score": "1-0",
            "penalty_score": "5-4",
            "periods": [
                {"period": "2", "label": "FT", "home": 0, "away": 0, "cumulative": True},
                {"period": "3", "label": "ET", "home": 1, "away": 0, "cumulative": True},
            ],
        }
        self.assertEqual(SportStatsSync.final_score(aet), (1, 1))
        self.assertEqual(SportStatsSync.final_score(penalties), (0, 0))
        self.assertIsNone(SportStatsSync.final_score({
            "status": "AET", "home_team": {"score": 3}, "away_team": {"score": 2},
            "periods": [{"period": "3", "label": "ET", "home": 3, "away": 2, "cumulative": True}],
        }))

    def test_fetch_league_paginates_using_provider_offset_metadata(self):
        class Response:
            status_code = 200
            headers = {}
            def __init__(self, rows, total, offset, has_more):
                self.rows, self.total, self.offset, self.has_more = rows, total, offset, has_more
            def raise_for_status(self):
                return None
            def json(self):
                return {"success": True, "data": self.rows,
                        "meta": {"total": self.total, "offset": self.offset, "has_more": self.has_more}}

        sync = SportStatsSync.__new__(SportStatsSync)
        sync.api_key = "test-key"
        sync.session = None
        sync.rpc = Mock(return_value=True)
        responses = [
            Response([{"id": n} for n in range(100)], 150, 0, True),
            Response([{"id": n} for n in range(100, 150)], 150, 100, False),
        ]
        offsets = []
        def request(*args, **kwargs):
            offsets.append(kwargs["params"]["offset"])
            return responses.pop(0)
        sync._request = Mock(side_effect=request)
        rows = sync.fetch_league("l30", "2026-12-01", "2026-12-07")
        self.assertEqual(len(rows), 150)
        self.assertEqual(offsets, [0, 100])
        sync.rpc.assert_called_once()

    def test_fetch_league_honors_retry_after_for_rate_limits(self):
        class Response:
            headers = {"Retry-After": "0"}
            def __init__(self, status_code, rows=None):
                self.status_code = status_code
                self.rows = rows or []
            def raise_for_status(self):
                if self.status_code >= 400:
                    raise RuntimeError(f"HTTP {self.status_code}")
            def json(self):
                return {"success": True, "data": self.rows, "meta": {"total": len(self.rows), "offset": 0, "has_more": False}}

        sync = SportStatsSync.__new__(SportStatsSync)
        sync.api_key = "test-key"
        sync.session = None
        sync.rpc = Mock(return_value=True)
        sync._request = Mock(side_effect=[Response(429), Response(200, [{"id": 1}])])
        rows = sync.fetch_league("l30", "2026-12-01", "2026-12-07")
        self.assertEqual(rows, [{"id": 1}])
        sync.rpc.assert_called_once()

    def test_live_minute_and_halftime_scores_are_separate_from_final_results(self):
        minute_row = {"status": "52", "status_code": "live", "minute": 52,
                      "home_team": {"score": 1}, "away_team": {"score": 0}}
        halftime_row = {"status": "HT", "status_code": "halftime",
                        "home_team": {"score": 1}, "away_team": {"score": 1}}
        self.assertEqual(SportStatsSync.live_score(minute_row), (1, 0, 52, "52"))
        self.assertEqual(SportStatsSync.live_score(halftime_row), (1, 1, None, "HT"))
        self.assertIsNone(SportStatsSync.final_score(minute_row))
        self.assertIsNone(SportStatsSync.final_score(halftime_row))

    def test_scheduled_and_unknown_statuses_are_not_live(self):
        for status in ("NS", "TBD", "", "FT", "PST", "CANC"):
            row = {"status": status, "status_code": "scheduled",
                   "home_team": {"score": 0}, "away_team": {"score": 0}}
            self.assertIsNone(SportStatsSync.live_score(row))

    def test_ft_is_settled_from_canonical_soccer_status_even_if_status_code_differs(self):
        row = {"status": "FT", "status_code": "finished",
               "home_team": {"score": 2}, "away_team": {"score": 1}}
        self.assertEqual(SportStatsSync.final_score(row), (2, 1))

    def test_extra_time_and_unconfirmed_statuses_are_not_settled(self):
        for status, code in [("AET", "final"), ("PEN", "final"), ("2H", "live")]:
            row = {"status": status, "status_code": code,
                   "home_team": {"score": 2}, "away_team": {"score": 1}}
            self.assertIsNone(SportStatsSync.final_score(row))


    def test_provider_team_codes_are_primary_for_names_and_crests(self):
        from sync_sportstats import team_display, team_logo_url
        self.assertEqual(team_display("H. Beer Sheva", "tki"), "הפועל באר שבע")
        self.assertEqual(team_display("Netanya", "tl4"), "מכבי נתניה")
        self.assertEqual(team_display("Sakhnin", "tkc"), "בני סכנין")
        self.assertEqual(
            team_logo_url({}, "H. Beer Sheva", "tki"),
            "https://assets.footylogos.com/logos/hapoel-beer-sheva/hapoel-beer-sheva-logo-footylogos.svg",
        )
        self.assertEqual(
            team_logo_url({}, "Netanya", "tl4"),
            "https://assets.footylogos.com/logos/maccabi-netanya/maccabi-netanya-logo-footylogos.svg",
        )
        self.assertEqual(team_display("Galatasaray", "t2hk"), "גלאטסראיי")
        self.assertEqual(team_display("Club Brugge KV", "tbc7"), "קלאב ברוז׳")

    def test_malformed_provider_fixture_shapes_are_rejected_safely(self):
        league = {"code": "l30", "label": "england", "name": "Premier League"}
        self.assertIsNone(parse_match(None, league))
        self.assertIsNone(parse_match({"code": "m1", "status": "NS", "start_at": "2026-11-21T12:30:00Z",
                                       "home_team": "not-an-object", "away_team": {"code": "b", "name": "B"}}, league))
        row = {"code": "m1", "status": " NS ", "start_at": "2026-11-21T12:30:00Z",
               "home_team": {"code": "a", "name": "A"}, "away_team": {"code": "b", "name": "B"}}
        self.assertIsNotNone(parse_match(row, league))

    def test_aet_and_pen_settle_only_from_explicit_regular_time_periods(self):
        aet = {
            "status": "AET",
            "home_team": {"score": 3}, "away_team": {"score": 2},
            "periods": {
                "1H": {"home_score": 1, "away_score": 0},
                "2H": {"home_score": 0, "away_score": 1},
                "ET": {"home_score": 2, "away_score": 1},
            },
        }
        penalties = {
            "status": "PEN",
            "home_team": {"score": 5}, "away_team": {"score": 4},
            "periods": [{"period": "regular_time", "home_score": 1, "away_score": 1}],
        }
        self.assertEqual(SportStatsSync.final_score(aet), (1, 1))
        self.assertEqual(SportStatsSync.final_score(penalties), (1, 1))
        self.assertIsNone(SportStatsSync.final_score({"status": "AET", "home_team": {"score": 2},
                                                      "away_team": {"score": 1}}))

    def test_final_score_string_is_a_safe_fallback(self):
        row = {"status": "FT", "status_code": "final",
               "home_team": {}, "away_team": {}, "full_time_score": "[2-1]"}
        self.assertEqual(SportStatsSync.final_score(row), (2, 1))


if __name__ == "__main__":
    unittest.main()
