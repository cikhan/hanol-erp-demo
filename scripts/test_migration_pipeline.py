#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
이관 실행기(run_step) 테스트 — 실제 MS-SQL/Supabase 없이 가짜 연결로 검증
  · 원본 읽기(pyodbc 커서 흉내) → 변환 → 배치 전송 → 통계/스킵 처리
"""

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import migrate_mssql_to_supabase as mig  # noqa: E402

COMPANY = "11111111-1111-1111-1111-111111111111"
CUSTOMER = "22222222-2222-2222-2222-222222222222"
ITEM = "33333333-3333-3333-3333-333333333333"


class FakeCursor:
    def __init__(self, tables):
        self.tables = tables
        self.rows = []
        self.index = 0
        self.description = None
        self.count = 0

    def execute(self, sql):
        found = re.search(r"\[dbo\]\.\[(\w+)\]", sql)
        name = found.group(1) if found else ""
        data = self.tables.get(name, [])
        if sql.strip().upper().startswith("SELECT COUNT_BIG"):
            self.count = len(data)
            self.description = [("count",)]
            self.rows = []
        else:
            self.rows = [dict(row) for row in data]
            self.index = 0
            self.description = [(key, 0) for key in data[0].keys()] if data else [("id", 0)]
        return self

    def fetchmany(self, size):
        chunk = self.rows[self.index:self.index + size]
        self.index += len(chunk)
        columns = [name for name, _ in self.description]
        return [tuple(row.get(column) for column in columns) for row in chunk]

    def fetchone(self):
        return (self.count,)

    def close(self):
        pass


class FakeConn:
    def __init__(self, tables):
        self.tables = tables

    def cursor(self):
        return FakeCursor(self.tables)


class FakeRest:
    def __init__(self):
        self.posts = []
        self.deletes = []

    def upsert(self, table, rows, conflict):
        self.posts.append((table, list(rows), list(conflict)))

    def delete(self, table, filters):
        self.deletes.append((table, filters))


def make_ctx():
    cfg = mig.Config()
    maps = {
        "customers": {"0001": CUSTOMER},
        "items": {"0000001": ITEM},
        "users": {},
    }
    return mig.Ctx(cfg, COMPANY, False, maps, {"customers": {"0001"}, "items": {"0000001"}})


class PipelineTests(unittest.TestCase):
    def test_yarn_step_batches_and_skips(self):
        tables = {"IM_WNSA": [
            {"DAT": "20250801", "SEQN_NUMB": "000001", "CUST_CODE": "0001",
             "YPUM_CODE": "0000001", "QTY": "10.5"},
            {"DAT": "20250801", "SEQN_NUMB": "000002", "CUST_CODE": "9999",
             "YPUM_CODE": "0000001", "QTY": "5"},
            {"DAT": "2025-99-99", "SEQN_NUMB": "000003", "CUST_CODE": "0001"},
        ]}
        conn = FakeConn(tables)
        rest = FakeRest()
        cfg = mig.Config(batch_size=50)
        errors = mig.ErrorLog(Path("/tmp/hanol_test_errors.log"))
        step = mig.STEP_BY_NAME["yarn_transactions"]
        stats = mig.run_step(step, conn, rest, make_ctx(), cfg, errors, False, None)

        self.assertEqual(stats.source_rows, 3)
        self.assertEqual(stats.built, 2)
        self.assertEqual(stats.sent, 2)
        self.assertEqual(stats.skipped, 1)
        self.assertEqual(len(rest.posts), 1)
        table, rows, conflict = rest.posts[0]
        self.assertEqual(table, "yarn_transactions")
        self.assertEqual(conflict, ["company_id", "slip_date", "seq_no"])
        self.assertEqual({row["seq_no"] for row in rows}, {"000001", "000002"})
        self.assertTrue(all(row["company_id"] == COMPANY for row in rows))
        # 고아 코드(9999)는 거래처 NULL + ctx.missing 기록
        missing = [row for row in rows if row["seq_no"] == "000002"][0]
        self.assertIsNone(missing["customer_id"])

    def test_multiple_batches(self):
        tables = {"IM_JAN": [
            {"GUBN": "1", "DAT": "20250801", "SEQN_NUMB": f"{i:06d}"} for i in range(1, 8)
        ]}
        conn = FakeConn(tables)
        rest = FakeRest()
        cfg = mig.Config(batch_size=3)
        errors = mig.ErrorLog(Path("/tmp/hanol_test_errors.log"))
        step = mig.STEP_BY_NAME["yarn_balances"]
        stats = mig.run_step(step, conn, rest, make_ctx(), cfg, errors, False, None)
        self.assertEqual(stats.source_rows, 7)
        self.assertEqual(stats.sent, 7)
        self.assertEqual([len(rows) for _, rows, _ in rest.posts], [3, 3, 1])

    def test_demo_cleanup_deletes_per_source(self):
        tables = {"IM_SJ_MEMO": [], "SJ_ETC": []}
        conn = FakeConn(tables)
        rest = FakeRest()
        errors = mig.ErrorLog(Path("/tmp/hanol_test_errors.log"))
        step = mig.STEP_BY_NAME["fabric_memos"]
        mig.run_step(step, conn, rest, make_ctx(), mig.Config(), errors, False, None)
        self.assertEqual(rest.deletes, [
            ("fabric_memos", {"company_id": f"eq.{COMPANY}", "source": "eq.IM_SJ_MEMO"}),
            ("fabric_memos", {"company_id": f"eq.{COMPANY}", "source": "eq.SJ_ETC"}),
        ])
        self.assertEqual(rest.posts, [])

    def test_in_batch_duplicate_key_kept_once(self):
        tables = {"BOO_JAN": [
            {"DAT": "20250801", "SEQN_NUMB": "000001", "ITEM_CODE": "0000001", "QTY": 1},
            {"DAT": "20250801", "SEQN_NUMB": "000001", "ITEM_CODE": "0000001", "QTY": 2},
        ]}
        conn = FakeConn(tables)
        rest = FakeRest()
        errors = mig.ErrorLog(Path("/tmp/hanol_test_errors.log"))
        step = mig.STEP_BY_NAME["sub_material_balances"]
        stats = mig.run_step(step, conn, rest, make_ctx(), mig.Config(), errors, False, None)
        self.assertEqual(stats.duplicates, 1)
        self.assertEqual(len(rest.posts[0][1]), 1)
        self.assertEqual(rest.posts[0][1][0]["qty"], 2)  # 같은 키는 뒤 행이 이김


if __name__ == "__main__":
    unittest.main(verbosity=2)


class StatefulRest:
    """Supabase 흉내: 마스터 insert 후 UUID 가 생기고, 이후 select 로 읽히는지 확인."""

    def __init__(self, url=None, key=None, timeout=120, verbose=False):
        self.tables = {
            "companies": [{"id": COMPANY, "code": "01", "name": "한올텍스"}],
            "user_profiles": [],
            "customers": [],
            "items": [],
        }
        self.posts = []
        self.counter = 0

    def select(self, table, filters=None, select="*", page_size=1000):
        rows = self.tables.get(table, [])
        for key, value in (filters or {}).items():
            if value.startswith("eq."):
                expected = value[3:]
                rows = [row for row in rows if str(row.get(key)) == expected]
        return list(rows)

    def upsert(self, table, rows, conflict):
        self.posts.append((table, rows))
        if table in ("customers", "items"):
            for row in rows:
                self.counter += 1
                stored = dict(row)
                stored["id"] = f"{table[:4]}-{row['code']}"
                existing = [item for item in self.tables[table] if item["code"] == row["code"]]
                if existing:
                    existing[0].update(stored)
                else:
                    self.tables[table].append(stored)

    def count(self, table, filters=None):
        return len(self.tables.get(table, []))

    def delete(self, table, filters):
        return 0

    def delete_in(self, table, column, ids):
        return 0


class MainFlowTests(unittest.TestCase):
    def test_new_master_ids_are_refreshed_for_ledger(self):
        from unittest import mock
        import os

        tables = {
            "company_tbl": [{"company_code": "01", "company_name": "한올텍스"}],
            "cust_tbl": [{"cust_id": "0001", "full_name": "(주)동원"}],
            "ITEM_INFO": [{"ITEM_CODE": "0000001", "ITEM_NAME": "N40"}],
            "IM_WNSA": [{"DAT": "20250801", "SEQN_NUMB": "000001",
                         "CUST_CODE": "0001", "YPUM_CODE": "0000001", "QTY": 1}],
        }
        fake_rest = StatefulRest()
        with mock.patch.object(mig, "connect_mssql", lambda cfg: FakeConn(tables)), \
             mock.patch.object(mig, "Rest", lambda *a, **k: fake_rest), \
             mock.patch.dict(os.environ, {"SUPABASE_SERVICE_ROLE_KEY": "test-key"}, clear=False):
            code = mig.main(["--env-file", "/nonexistent",
                             "--tables", "customers,items,yarn_transactions"])

        self.assertEqual(code, 0)
        yarn_posts = [rows for table, rows in fake_rest.posts if table == "yarn_transactions"]
        self.assertEqual(len(yarn_posts), 1)
        built = yarn_posts[0][0]
        # 마스터 insert 로 새로 생긴 UUID 가 전표 FK 로 연결되어야 한다
        self.assertEqual(built["customer_id"], "cust-0001")
        self.assertEqual(built["yarn_item_id"], "item-0000001")


if __name__ == "__main__":
    unittest.main(verbosity=2)
