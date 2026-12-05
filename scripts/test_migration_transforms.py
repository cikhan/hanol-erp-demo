#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
이관 스크립트 변환 함수 단위 테스트 (외부 패키지 불필요)

실행:
  python -m unittest -v test_migration_transforms.py
  (또는)  python -m unittest discover -v
"""

import json
import sys
import tempfile
import unittest
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import migrate_mssql_to_supabase as mig  # noqa: E402

COMPANY = "11111111-1111-1111-1111-111111111111"
CUSTOMER = "22222222-2222-2222-2222-222222222222"
ITEM = "33333333-3333-3333-3333-333333333333"
YARN = "44444444-4444-4444-4444-444444444444"
USER = "55555555-5555-5555-5555-555555555555"


def make_ctx(dry_run=False, resident=False):
    cfg = mig.Config()
    cfg.migrate_resident_id = resident
    maps = {
        "customers": {"0001": CUSTOMER},
        "items": {"0000001": ITEM, "0000002": YARN},
        "users": {"1001": USER},
    }
    source_codes = {
        "customers": {"0001"},
        "items": {"0000001", "0000002"},
    }
    return mig.Ctx(cfg, COMPANY, dry_run, maps, source_codes)


class TextNumberTests(unittest.TestCase):
    def test_to_text(self):
        self.assertEqual(mig.to_text("  홍길동 "), "홍길동")
        self.assertIsNone(mig.to_text("   "))
        self.assertIsNone(mig.to_text(None))
        self.assertEqual(mig.to_text(b"\xc8\xab"), "홍")  # cp949 바이트

    def test_req_text(self):
        self.assertEqual(mig.req_text(" 01 ", "코드"), "01")
        with self.assertRaises(mig.RowSkip):
            mig.req_text("  ", "코드")

    def test_to_int(self):
        self.assertEqual(mig.to_int("0012"), 12)
        self.assertEqual(mig.to_int("1,234"), 1234)
        self.assertEqual(mig.to_int(3.6), 4)
        self.assertIsNone(mig.to_int(""))
        self.assertIsNone(mig.to_int("abc"))

    def test_to_num(self):
        self.assertEqual(mig.to_num("22.1", 3), 22.1)
        self.assertEqual(mig.to_num("3,248,952", 2), 3248952.0)
        self.assertEqual(mig.to_num("1.23456", 3), 1.235)
        self.assertIsNone(mig.to_num(None))
        self.assertIsNone(mig.to_num(""))

    def test_to_date(self):
        self.assertEqual(mig.to_date("20250806"), date(2025, 8, 6))
        self.assertEqual(mig.to_date("2025-08-06"), date(2025, 8, 6))
        self.assertEqual(mig.to_date(datetime(2025, 8, 6, 13, 5)), date(2025, 8, 6))
        self.assertIsNone(mig.to_date(""))
        self.assertIsNone(mig.to_date("20251340"))
        with self.assertRaises(mig.RowSkip):
            mig.to_date("20251340", required=True, label="DAT")
        with self.assertRaises(mig.RowSkip):
            mig.to_date(None, required=True, label="DAT")

    def test_to_timestamp(self):
        tz = timezone(timedelta(hours=9))
        self.assertEqual(mig.to_timestamp(datetime(2025, 8, 6, 13, 5), tz),
                         "2025-08-06T13:05:00+09:00")
        self.assertIsNone(mig.to_timestamp(None, tz))
        self.assertEqual(mig.to_timestamp(date(2025, 8, 6), tz),
                         "2025-08-06T00:00:00+09:00")

    def test_arrays(self):
        row = {"Q1": 1, "Q2": None, "Q3": "3"}
        self.assertEqual(mig.array_ints(row, ["Q1", "Q2", "Q3"]), [1, 0, 3])
        self.assertEqual(mig.array_ints({}, ["ROLL1", "ROLL2"]), [0, 0])
        self.assertEqual(mig.array_nums({"LOSS1": "1.5", "LOSS2": None}, ["LOSS1", "LOSS2"]),
                         [1.5, 0.0])

    def test_options(self):
        row = {"SOGU": "Y", "HOGI": "3", "DGU1": " ", "DGU2": None}
        self.assertEqual(mig.options_from(row, ["SOGU", "HOGI", "DGU1", "DGU2"], int_keys=("HOGI",)),
                         {"SOGU": "Y", "HOGI": 3})


class MasterBuildTests(unittest.TestCase):
    def test_customer(self):
        row = {
            "cust_id": "0001", "full_name": " (주)동원 ", "class": "1",
            "TAX": "10", "NEGO_DAY": "30", "SOGU": "Y", "HOGI": 2,
            "INPT_DATE": datetime(2025, 8, 1, 9, 0), "UPDT_DATE": None,
        }
        built = mig.build_customer("cust_tbl", row, make_ctx())
        self.assertEqual(built["code"], "0001")
        self.assertEqual(built["name"], "(주)동원")
        self.assertEqual(built["tax_rate"], 10.0)
        self.assertEqual(built["payment_term_days"], 30)
        self.assertEqual(built["options"], {"SOGU": "Y", "HOGI": 2})
        self.assertEqual(built["created_at"], "2025-08-01T09:00:00+09:00")
        self.assertNotIn("updated_at", built)

    def test_item(self):
        row = {"ITEM_CODE": "0000001", "ITEM_NAME": "N40", "DELGU": "N",
               "CUST_CODE": "0001", "UNIT_COST": "1200", "RATE": "55.5"}
        built = mig.build_item("ITEM_INFO", row, make_ctx())
        self.assertFalse(built["is_active"])
        self.assertEqual(built["supplier_id"], CUSTOMER)
        self.assertEqual(built["unit_price"], 1200.0)
        self.assertEqual(built["density"], 55.5)

    def test_company_resident_id_opt_in(self):
        row = {"company_code": "01", "company_name": "한올텍스", "jumin_no": "800101-1234567"}
        self.assertNotIn("resident_id", mig.build_company(row))
        self.assertNotIn("resident_id", mig.build_company(row, make_ctx(resident=False)))
        self.assertEqual(mig.build_company(row, make_ctx(resident=True))["resident_id"],
                         "800101-1234567")


class LedgerBuildTests(unittest.TestCase):
    def test_yarn_transaction(self):
        row = {
            "DAT": "20250806", "SEQN_NUMB": "000001", "CUST_CODE": "0001",
            "SIPCUST_CODE": None, "YPUM_CODE": "0000002", "LOT": " H568 ",
            "BOX": 0, "CON": 7, "QTY": "122.290", "ETC": "", "MEMO": None,
            "WORK_USER": "1001", "INPT_DATE": datetime(2025, 8, 6, 10, 30),
        }
        built = mig.build_yarn_transaction("IM_WNSA", row, make_ctx())
        self.assertEqual(built["slip_date"], date(2025, 8, 6))
        self.assertEqual(built["customer_id"], CUSTOMER)
        self.assertEqual(built["yarn_item_id"], YARN)
        self.assertIsNone(built["receipt_customer_id"])
        self.assertEqual(built["weight_kg"], 122.29)
        self.assertEqual(built["direction"], "in")
        self.assertEqual(built["created_by"], USER)
        self.assertEqual(built["lot_no"], "H568")

    def test_yarn_transaction_invalid_date_skips(self):
        with self.assertRaises(mig.RowSkip):
            mig.build_yarn_transaction("IM_WNSA", {"DAT": "2025-13-01"}, make_ctx())

    def test_fabric_grade_arrays(self):
        row = {
            "DAT": "20250810", "SEQN_NUMB": "000010", "LOTNO": 3, "LOT": "L1",
            "CUST_CODE": "0001", "IPUM_CODE": "0000001",
            "ROLL1": 1, "ROLL6": 2, "QTY1": 10, "QTY6": 20,
            "TUNT": "100000.00", "MIL": "55.1234", "UNT": "1000",
        }
        built = mig.build_fabric_grade("IM_SJ_GRADE", row, make_ctx())
        self.assertEqual(built["lot_serial"], 3)
        self.assertEqual(len(built["grade_rolls"]), 6)
        self.assertEqual(built["grade_rolls"], [1, 0, 0, 0, 0, 2])
        self.assertEqual(built["grade_qtys"], [10, 0, 0, 0, 0, 20])
        self.assertEqual(built["density"], 55.123)

    def test_fabric_consumption_requires_customer(self):
        row = {"CUST_CODE": "9999", "IPUM_CODE": "0000001", "SOYO_TYPE": 1,
               "SOYO_GUBN": "1", "SEQN_NUMB": "000001"}
        with self.assertRaises(mig.RowSkip):
            mig.build_fabric_consumption("IM_SJ_SOYO", row, make_ctx())

    def test_fabric_consumption_ok(self):
        row = {"CUST_CODE": "0001", "IPUM_CODE": "0000001", "SOYO_TYPE": "1",
               "SOYO_GUBN": "1", "SEQN_NUMB": "000001", "YPUM_CODE": "0000002",
               "SOYO": "12.5", "TUNT": "3.2", "DAT": "20250801"}
        built = mig.build_fabric_consumption("IM_SJ_SOYO", row, make_ctx())
        self.assertEqual(built["customer_id"], CUSTOMER)
        self.assertEqual(built["consumption_type"], 1)
        self.assertEqual(built["total_consumption"], 3.2)
        self.assertEqual(built["slip_date"], date(2025, 8, 1))

    def test_fabric_memo_two_sources(self):
        ctx = make_ctx()
        memo = mig.build_fabric_memo("IM_SJ_MEMO", {
            "GUBN": "1", "CUST_CODE": "0001", "ITEM_CODE": "0000001",
            "TM": 300, "BON": 2, "MEMO": "메모",
        }, ctx)
        self.assertEqual(memo["source"], "IM_SJ_MEMO")
        self.assertIsNone(memo.get("memo_date"))
        etc = mig.build_fabric_memo("SJ_ETC", {
            "CUST_CODE": "0001", "IPUM_CODE": "0000001", "DAT": "20250801", "MEMO": "일자 메모",
        }, ctx)
        self.assertEqual(etc["source"], "SJ_ETC")
        self.assertEqual(etc["memo_date"], date(2025, 8, 1))
        self.assertIsNone(etc.get("gubun"))
        self.assertNotEqual(mig.memo_dedupe_key(memo), mig.memo_dedupe_key(etc))

    def test_fabric_balance_kagu(self):
        row = {"DAT": "20250801", "SEQN_NUMB": "000001", "CUST_CODE": "0001",
               "IPUM_CODE": "0000001", "KAGU_CODE": "A00001", "ROLL1": 2}
        built = mig.build_fabric_balance("SJ_JAN", row, make_ctx())
        self.assertEqual(built["kagu_code"], "A00001")
        self.assertEqual(built["grade_rolls"][0], 2)

    def test_monthly_settlement(self):
        row = {"DAT": "20250831", "SEQN_NUMB": "000001", "CUST_CODE": "0001",
               "IPUM_CODE": "0000001", "UNT": "1000", "QTY": 10, "AMT": "10000",
               "TAXAMT": "1000", "TUNT": "11000", "MIL": "0.5",
               "SDAT": "20250801", "EDAT": "20250831", "MNO_DAT": "",
               "JKEY": "1", "tmp_Memo": " ", "MEMO": "", "ETC": "비고"}
        built = mig.build_monthly_settlement("IM_TOT", row, make_ctx())
        self.assertEqual(built["total_amount"], 11000.0)
        self.assertEqual(built["cost_amount"], 0.5)
        self.assertEqual(built["start_date"], date(2025, 8, 1))
        self.assertIsNone(built["invoice_date"])
        self.assertIsNone(built["tmp_memo"])
        self.assertEqual(built["billing_key"], "1")

    def test_created_by_email_fallback(self):
        ctx = make_ctx()
        ctx.maps["users"] = {"email:kim@hanol.co.kr": USER}
        ctx.source_users = {"1001": {"EMAIL": "Kim@Hanol.co.kr"}}
        self.assertEqual(ctx.created_by({"WORK_USER": "1001"}), USER)
        self.assertIsNone(ctx.created_by({"WORK_USER": "9999"}))

    def test_unknown_optional_code_stays_null_but_counted(self):
        ctx = make_ctx()
        row = {"DAT": "20250806", "SEQN_NUMB": "000001", "CUST_CODE": "7777"}
        built = mig.build_yarn_transaction("IM_WNSA", row, ctx)
        self.assertIsNone(built["customer_id"])
        self.assertEqual(sum(ctx.missing.values()), 1)


class SettingsTests(unittest.TestCase):
    def test_company_settings_merge(self):
        act = {"AM_T1": 480, "AM_T2": 720, "PM_T1": 780, "PM_ACT": 0}
        pub = {"PERIOD": "4", "YMKEY": "1", "PRT_PATH": r"C:\report", "SUBUL_GUBUN": "1"}
        margins = [{"FileName": "A4", "UserGu": "1", "UserName": "한올", "TopMargin": 10.5}]
        sigs = [{"company_code": "01", "gu": "1", "class": "1", "man": "김창일"}]
        built = mig.build_company_settings(act, pub, margins, sigs, make_ctx())
        self.assertEqual(built["shift_times"]["AM_T1"], 480)
        self.assertEqual(built["fiscal_month"], 4)
        self.assertEqual(built["display_options"]["prt_path"], r"C:\report")
        self.assertEqual(built["print_margins"][0]["TopMargin"], 10.5)
        self.assertEqual(built["print_signatures"][0]["man"], "김창일")

    def test_fiscal_month_clamped(self):
        built = mig.build_company_settings(None, {"PERIOD": "0"}, [], [], make_ctx())
        self.assertEqual(built["fiscal_month"], 1)


class DedupeAndSelectionTests(unittest.TestCase):
    def test_dedupe_key(self):
        row = {"company_id": COMPANY, "slip_date": date(2025, 8, 1), "seq_no": "000001"}
        key = mig.dedupe_key(row, ["company_id", "slip_date", "seq_no"])
        self.assertEqual(key, (COMPANY, date(2025, 8, 1), "000001"))

    def test_selection_by_source_name(self):
        include = mig.parse_selection("cust_tbl,IM_WNSA")
        self.assertTrue(include("customers"))
        self.assertTrue(include("yarn_transactions"))
        self.assertFalse(include("items"))

    def test_selection_all(self):
        include = mig.parse_selection(None)
        self.assertTrue(all(include(step.key) for step in mig.STEPS))


class FakeRest:
    def __init__(self, bad_value=None):
        self.bad_value = bad_value
        self.sent = 0
        self.calls = []

    def upsert(self, table, rows, conflict):
        self.calls.append((table, len(rows)))
        if self.bad_value is not None and any(row.get("x") == self.bad_value for row in rows):
            raise mig.RestError(400, '{"message":"bad row"}')
        self.sent += len(rows)


class SendSplitTests(unittest.TestCase):
    def test_bad_row_isolated_and_logged(self):
        tmp = Path(tempfile.mkdtemp()) / "errors.log"
        errors = mig.ErrorLog(tmp)
        stats = mig.Stats("t", "테스트")
        rest = FakeRest(bad_value="BAD")
        rows = [{"x": "ok", "n": i} for i in range(10)]
        rows[6] = {"x": "BAD", "n": 6}
        step = mig.Step("t", "테스트", ["S"], "t", ["company_id"], lambda *a: {})
        mig.send_with_split(rest, step, rows, mig.Config(retries=1), stats, errors)
        self.assertEqual(stats.failed, 1)
        self.assertEqual(stats.sent, 9)
        self.assertEqual(rest.sent, 9)
        self.assertTrue(tmp.exists())
        record = json.loads(tmp.read_text(encoding="utf-8").splitlines()[0])
        self.assertEqual(record["table"], "t")


if __name__ == "__main__":
    unittest.main(verbosity=2)
