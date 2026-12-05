#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
한올텍스 ERP — MS-SQL(.\\SQLEXPRESS / hanall_db) → Supabase 데이터 이관 스크립트

  원본  : Microsoft SQL Server (집 PC, 예: .\\SQLEXPRESS 의 hanall_db)
  대상  : Supabase PostgreSQL (https://aohjesypdrwrvbtgixbx.supabase.co)
  기준  : ../db-mapping.md · ../supabase-schema.sql

빠른 사용법 (PowerShell, 이 폴더에서)
  python -m pip install -r requirements.txt
  Copy-Item .env.example .env        # 값 채우기
  python migrate_mssql_to_supabase.py --dry-run
  python migrate_mssql_to_supabase.py

옵션
  --dry-run          MS-SQL 만 읽어 행 수·변환·FK 매핑을 검증하고 Supabase 에는 쓰지 않음
  --tables a,b       특정 테이블만 (대상명 customers / 원본명 cust_tbl 둘 다 가능)
  --clean-demo       앱에서 넣은 데모 샘플(원사입고 26건 등)을 먼저 정리
  --batch-size 500   배치 크기(기본 500, 200~1000 권장)
  --limit 100        테이블마다 앞 100건만 (연결·변환 확인용)
  --sample 2         dry-run 에서 변환 결과 샘플을 N건 출력
  --verbose          요청 오류 본문 등 상세 로그

안전 원칙
  · 실제 service_role 키와 DB 비밀번호는 .env 에만 두고 절대 커밋하지 않습니다(.gitignore 처리).
  · 전표 이관은 upsert(on_conflict)라 여러 번 실행해도 중복이 생기지 않습니다.
  · 오류가 난 행은 migration_errors.log 에 남기고 나머지는 계속 진행합니다.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import uuid
import time
from collections import Counter, OrderedDict
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path
from typing import Any, Callable, Iterable, Iterator, Sequence
from urllib.parse import quote

PLACEHOLDER_COMPANY_ID = "00000000-0000-0000-0000-000000000000"
SOURCE_TZ_DEFAULT = "Asia/Seoul"


# ===========================================================================
# 0. 작은 도구들
# ===========================================================================

def log(msg: str = "") -> None:
    print(msg, flush=True)


def die(msg: str, code: int = 1) -> "NoReturn":  # type: ignore[name-defined]
    print(f"\n[중단] {msg}", file=sys.stderr, flush=True)
    raise SystemExit(code)


class RowSkip(Exception):
    """이 행은 이관할 수 없어 건너뜀. key 는 요약 집계용 짧은 사유."""

    def __init__(self, message: str, key: str = "기타"):
        super().__init__(message)
        self.key = key


def env_bool(value: Any, default: bool = False) -> bool:
    if value is None or str(value).strip() == "":
        return default
    return str(value).strip().lower() in ("1", "true", "yes", "y", "on")


def load_env_file(path: Path) -> None:
    """python-dotenv 가 있으면 쓰고, 없으면 최소 파서로 읽는다(의존성 최소화)."""
    if not path.exists():
        return
    try:
        from dotenv import load_dotenv  # type: ignore

        load_dotenv(dotenv_path=str(path), override=False)
        return
    except ImportError:
        pass
    for raw in path.read_text(encoding="utf-8-sig").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip().strip('"').strip("'")
        os.environ.setdefault(key, value)


# ===========================================================================
# 1. 변환 함수 (단위 테스트 대상)
# ===========================================================================

def to_text(value: Any) -> str | None:
    """varchar/char → 앞뒤 공백 제거 문자열. 빈 문자열은 NULL 로."""
    if value is None:
        return None
    if isinstance(value, bytes):
        # pyodbc 는 보통 str 을 주지만, 바이트로 올 때는 한국어 DB(cp949)를 먼저 시도
        for enc in ("cp949", "utf-8"):
            try:
                value = value.decode(enc)
                break
            except UnicodeDecodeError:
                continue
        else:
            value = value.decode("utf-8", "replace")
    text = str(value).strip()
    return text or None


def req_text(value: Any, label: str) -> str:
    text = to_text(value)
    if text is None:
        raise RowSkip(f"{label} 값이 비어 있음(NOT NULL)", f"{label} 없음")
    return text


def to_int(value: Any) -> int | None:
    if value is None:
        return None
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int):
        return value
    if isinstance(value, (Decimal, float)):
        return int(round(float(value)))
    text = str(value).strip().replace(",", "")
    if not text:
        return None
    try:
        return int(Decimal(text))
    except (InvalidOperation, ValueError):
        return None


def to_num(value: Any, scale: int = 3) -> float | None:
    """money/decimal → JSON 숫자(float). scale 자리로 반올림."""
    if value is None:
        return None
    try:
        if isinstance(value, str):
            value = value.strip().replace(",", "")
            if not value:
                return None
        number = Decimal(str(value))
    except (InvalidOperation, ValueError):
        return None
    quant = Decimal(1).scaleb(-scale)  # 10^-scale
    return float(number.quantize(quant, rounding=ROUND_HALF_UP))


_DATE8 = re.compile(r"^(\d{4})(\d{2})(\d{2})$")


def to_date(value: Any, required: bool = False, label: str = "날짜") -> date | None:
    """원본 varchar(8) 'YYYYMMDD' 또는 datetime/date → date."""
    if value is None or (isinstance(value, str) and not value.strip()):
        if required:
            raise RowSkip(f"{label} 값이 비어 있음(NOT NULL)", f"{label} 없음")
        return None
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    text = str(value).strip()
    match = _DATE8.match(text)
    try:
        if match:
            return date(int(match.group(1)), int(match.group(2)), int(match.group(3)))
        return date.fromisoformat(text[:10])
    except ValueError:
        if required:
            raise RowSkip(f"{label} 형식 오류: {text!r}", f"{label} 형식 오류")
        return None


def to_timestamp(value: Any, tz: timezone) -> str | None:
    """datetime → ISO8601(오프셋 포함). timestamptz 저장용."""
    if value is None:
        return None
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return None
        try:
            value = datetime.fromisoformat(text)
        except ValueError:
            return None
    if isinstance(value, date) and not isinstance(value, datetime):
        value = datetime(value.year, value.month, value.day)
    if not isinstance(value, datetime):
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=tz)
    return value.isoformat()


def array_ints(row: dict, names: Sequence[str]) -> list[int]:
    """원본 ROLL1..6 / Q1..10 → 원본 순서 그대로의 정수 배열. NULL 은 0."""
    return [to_int(row.get(name)) or 0 for name in names]


def array_nums(row: dict, names: Sequence[str]) -> list[float]:
    """원본 LOSS1..LOSS10 → 소수 배열. NULL 은 0."""
    out: list[float] = []
    for name in names:
        value = to_num(row.get(name), 3)
        out.append(0.0 if value is None else value)
    return out


def options_from(row: dict, names: Sequence[str], int_keys: Sequence[str] = ()) -> dict:
    """1자 플래그/옵션 컬럼 → jsonb. 값이 있는 것만, 키는 원본 이름 유지."""
    out: dict[str, Any] = {}
    for name in names:
        value = row.get(name)
        if value is None:
            continue
        if name in int_keys:
            number = to_int(value)
            if number is not None:
                out[name] = number
            continue
        text = to_text(value)
        if text is not None:
            out[name] = text
    return out


def with_times(target: dict, row: dict, tz: timezone) -> dict:
    """INPT_DATE/UPDT_DATE → created_at/updated_at. 값이 없으면 컬럼 자체를 생략해 기본값 now() 사용."""
    created = to_timestamp(row.get("INPT_DATE"), tz)
    updated = to_timestamp(row.get("UPDT_DATE"), tz)
    if created:
        target["created_at"] = created
    if updated:
        target["updated_at"] = updated
    return target


def dedupe_key(row: dict, columns: Sequence[str]) -> tuple:
    return tuple(row.get(column) for column in columns)


def memo_dedupe_key(row: dict) -> tuple:
    if row.get("source") == "IM_SJ_MEMO":
        return ("IM_SJ_MEMO", row.get("gubun"), row.get("customer_id"),
                row.get("product_item_id"), row.get("tm"), row.get("bon"))
    return ("SJ_ETC", row.get("customer_id"), row.get("product_item_id"), row.get("memo_date"))


# ===========================================================================
# 2. 설정
# ===========================================================================

@dataclass
class Config:
    mssql_server: str = r".\SQLEXPRESS"
    mssql_database: str = "hanall_db"
    mssql_user: str = ""
    mssql_password: str = ""
    mssql_driver: str = ""
    mssql_trusted: bool = True
    mssql_timeout: int = 60
    supabase_url: str = "https://aohjesypdrwrvbtgixbx.supabase.co"
    supabase_key: str = ""
    company_code: str = "01"
    batch_size: int = 500
    source_tz_name: str = SOURCE_TZ_DEFAULT
    migrate_resident_id: bool = False
    retries: int = 4
    verbose: bool = False
    error_log: Path = field(default_factory=lambda: Path("migration_errors.log"))

    @property
    def source_tz(self) -> timezone:
        try:
            from zoneinfo import ZoneInfo

            return ZoneInfo(self.source_tz_name)  # type: ignore[return-value]
        except Exception:
            return timezone(timedelta(hours=9))

    @classmethod
    def from_env(cls, env_file: Path) -> "Config":
        load_env_file(env_file)
        get = os.environ.get
        batch = to_int(get("BATCH_SIZE")) or 500
        return cls(
            mssql_server=get("MSSQL_SERVER", r".\SQLEXPRESS") or r".\SQLEXPRESS",
            mssql_database=get("MSSQL_DATABASE", "hanall_db") or "hanall_db",
            mssql_user=get("MSSQL_USER", "") or "",
            mssql_password=get("MSSQL_PASSWORD", "") or "",
            mssql_driver=get("MSSQL_DRIVER", "") or "",
            mssql_trusted=env_bool(get("MSSQL_TRUSTED_CONNECTION"), True),
            mssql_timeout=to_int(get("MSSQL_TIMEOUT")) or 60,
            supabase_url=(get("SUPABASE_URL") or "https://aohjesypdrwrvbtgixbx.supabase.co").rstrip("/"),
            supabase_key=get("SUPABASE_SERVICE_ROLE_KEY", "") or "",
            company_code=get("MIGRATE_COMPANY_CODE", "01") or "01",
            batch_size=max(50, min(1000, batch)),
            source_tz_name=get("SOURCE_TIMEZONE", SOURCE_TZ_DEFAULT) or SOURCE_TZ_DEFAULT,
            migrate_resident_id=env_bool(get("MIGRATE_RESIDENT_ID"), False),
            retries=max(1, to_int(get("HTTP_RETRIES")) or 4),
            error_log=Path(get("ERROR_LOG", "migration_errors.log") or "migration_errors.log"),
        )


# ===========================================================================
# 3. Supabase REST
# ===========================================================================

class RestError(Exception):
    def __init__(self, status: int | None, body: str, url: str = ""):
        super().__init__(f"HTTP {status}: {body[:500]}")
        self.status = status
        self.body = body
        self.url = url

    @property
    def retryable(self) -> bool:
        return self.status is None or self.status in (408, 429, 500, 502, 503, 504)

    @property
    def details(self) -> str:
        try:
            return json.dumps(json.loads(self.body), ensure_ascii=False)[:600]
        except Exception:
            return self.body[:600]


class Rest:
    """PostgREST 최소 클라이언트 (select / upsert / delete / count)."""

    def __init__(self, base_url: str, key: str, timeout: int = 120, verbose: bool = False):
        if not key:
            die("SUPABASE_SERVICE_ROLE_KEY 가 비어 있습니다. .env 를 확인하세요.")
        import requests  # 지역 import: 테스트는 requests 없이도 돈다

        self.requests = requests
        self.base = base_url.rstrip("/") + "/rest/v1"
        self.key = key
        self.timeout = timeout
        self.verbose = verbose
        self.session = requests.Session()
        self.session.headers.update({
            "apikey": key,
            "Content-Type": "application/json",
            "Accept": "application/json",
        })
        # 예전 JWT(sb_secret_ 이 아닌 eyJ...)는 Authorization 헤더도 함께 보낸다.
        if key.startswith("eyJ"):
            self.session.headers["Authorization"] = f"Bearer {key}"

    # -- 내부 --------------------------------------------------------------
    def _url(self, table: str, query: str = "") -> str:
        url = f"{self.base}/{quote(table, safe='')}"
        return f"{url}?{query}" if query else url

    def _request(self, method: str, table: str, query: str = "", **kwargs):
        url = self._url(table, query)
        try:
            response = self.session.request(method, url, timeout=self.timeout, **kwargs)
        except self.requests.RequestException as exc:  # 네트워크 오류는 재시도 대상
            raise RestError(None, str(exc), url) from exc
        if response.status_code >= 300:
            if self.verbose:
                print(f"  · HTTP {response.status_code} {method} {url}\n    {response.text[:1000]}",
                      file=sys.stderr, flush=True)
            raise RestError(response.status_code, response.text, url)
        return response

    @staticmethod
    def _filter_query(filters: dict[str, str]) -> str:
        parts = []
        for key, value in filters.items():
            if value is None:
                continue
            parts.append(f"{quote(str(key), safe='')}={quote(str(value), safe='()*,.-:')}")
        return "&".join(parts)

    # -- 공개 API ----------------------------------------------------------
    def select(self, table: str, filters: dict[str, str] | None = None,
               select: str = "*", page_size: int = 1000) -> list[dict]:
        rows: list[dict] = []
        offset = 0
        while True:
            query = self._filter_query(filters or {})
            extra = f"select={quote(select, safe='*,()')}&limit={page_size}&offset={offset}"
            query = f"{query}&{extra}" if query else extra
            data = self._request("GET", table, query).json()
            if not isinstance(data, list):
                raise RestError(0, f"예상치 못한 응답: {data!r}")
            rows.extend(data)
            if len(data) < page_size:
                return rows
            offset += page_size

    def count(self, table: str, filters: dict[str, str] | None = None) -> int | None:
        query = self._filter_query(filters or {})
        query = f"{query}&select=id&limit=1" if query else "select=id&limit=1"
        response = self._request("GET", table, query, headers={"Prefer": "count=exact"})
        content_range = response.headers.get("Content-Range", "")
        total = content_range.split("/")[-1]
        return int(total) if total.isdigit() else None

    def upsert(self, table: str, rows: list[dict], conflict: Sequence[str]) -> None:
        if not rows:
            return
        # conflict 가 비어 있으면(부분 유니크 인덱스 테이블) 일반 INSERT
        query = f"on_conflict={quote(','.join(conflict), safe=',')}" if conflict else ""
        prefer = "resolution=merge-duplicates,return=minimal" if conflict else "return=minimal"
        self._request(
            "POST", table, query,
            data=json.dumps(rows, ensure_ascii=False, default=str).encode("utf-8"),
            headers={"Prefer": prefer},
        )

    def find_or_create(self, table: str, row: dict, conflict: Sequence[str],
                       select: str) -> dict:
        condition = {column: f"eq.{row[column]}" for column in conflict}
        found = self.select(table, condition, select=select)
        if found:
            return found[0]
        self.upsert(table, [row], conflict)
        found = self.select(table, condition, select=select)
        if not found:
            raise RestError(0, f"{table} 저장 후 행을 찾지 못했습니다: {condition}")
        return found[0]

    def delete(self, table: str, filters: dict[str, str]) -> int:
        query = self._filter_query(filters)
        if not query:
            raise ValueError("조건 없는 삭제는 허용하지 않습니다")
        self._request("DELETE", table, query, headers={"Prefer": "return=minimal"})
        return 0

    def delete_in(self, table: str, id_column: str, ids: Sequence[str]) -> int:
        deleted = 0
        for start in range(0, len(ids), 100):  # URL 길이 제한 회피
            chunk = ids[start:start + 100]
            values = ",".join(str(value) for value in chunk)
            self.delete(table, {id_column: f"in.({values})"})
            deleted += len(chunk)
        return deleted


# ===========================================================================
# 4. MS-SQL
# ===========================================================================

def connect_mssql(cfg: Config):
    try:
        import pyodbc  # type: ignore
    except ImportError:
        die("pyodbc 가 없습니다.  python -m pip install -r requirements.txt  로 설치하세요.")

    driver = cfg.mssql_driver
    if not driver:
        candidates = [name for name in pyodbc.drivers() if "SQL Server" in name]
        preference = ["ODBC Driver 18 for SQL Server", "ODBC Driver 17 for SQL Server",
                      "ODBC Driver 13 for SQL Server", "SQL Server Native Client 11.0", "SQL Server"]
        driver = next((name for name in preference if name in candidates), "")
        if not driver and candidates:
            driver = candidates[0]
    if not driver:
        die("SQL Server ODBC 드라이버가 없습니다.\n"
            "  'ODBC Driver 18 for SQL Server'를 설치하세요(README_MIGRATE.md 1단계).")

    parts = [f"DRIVER={{{driver}}}", f"SERVER={cfg.mssql_server}", f"DATABASE={cfg.mssql_database}"]
    if cfg.mssql_trusted:
        parts.append("Trusted_Connection=yes")
    else:
        parts.append(f"UID={cfg.mssql_user}")
        parts.append(f"PASSWORD={cfg.mssql_password}")
    if driver.startswith("ODBC Driver"):  # ODBC 17/18 은 기본 암호화 → 자체 서명 인증서 허용
        parts += ["Encrypt=yes", "TrustServerCertificate=yes"]
    connection_string = ";".join(parts) + ";"
    try:
        conn = pyodbc.connect(connection_string, timeout=cfg.mssql_timeout, autocommit=True)
        conn.timeout = cfg.mssql_timeout
        return conn
    except pyodbc.Error as exc:
        die(f"MS-SQL 접속 실패 ({cfg.mssql_server} / {cfg.mssql_database})\n"
            f"  드라이버: {driver}\n  오류: {exc}\n"
            "  · .\\SQLEXPRESS 인스턴스가 켜져 있는지, DB 이름이 맞는지 확인\n"
            "  · Windows 인증이 아니라면 .env 의 MSSQL_USER/MSSQL_PASSWORD 설정")


def fetch_rows(conn, table: str, chunk: int = 2000) -> Iterator[dict]:
    cursor = conn.cursor()
    cursor.execute(f"SELECT * FROM [dbo].[{table}]")
    columns = [column[0] for column in cursor.description]
    try:
        while True:
            rows = cursor.fetchmany(chunk)
            if not rows:
                break
            for row in rows:
                yield dict(zip(columns, row))
    finally:
        cursor.close()


def count_rows(conn, table: str) -> int:
    cursor = conn.cursor()
    try:
        cursor.execute(f"SELECT COUNT_BIG(*) FROM [dbo].[{table}]")
        return int(cursor.fetchone()[0])
    finally:
        cursor.close()


# ===========================================================================
# 5. 이관 문맥
# ===========================================================================

class Ctx:
    def __init__(self, cfg: Config, company_id: str, dry_run: bool,
                 maps: dict[str, dict[str, str]], source_codes: dict[str, set[str]],
                 source_users: dict[str, dict] | None = None):
        self.cfg = cfg
        self.company_id = company_id
        self.dry_run = dry_run
        self.tz = cfg.source_tz
        self.maps = maps                 # customers/items/users: code → uuid
        self.source_codes = source_codes  # 원본 마스터 코드 집합
        self.source_users = source_users or {}  # 원본 User_Tbl: EmplCode → 행
        self.missing: Counter = Counter()

    # 공통 행 앞부분
    def base(self, row: dict) -> dict:
        target = {"company_id": self.company_id}
        return with_times(target, row, self.tz)

    def created_by(self, row: dict) -> str | None:
        code = to_text(row.get("WORK_USER"))
        if not code:
            return None
        found = self.maps["users"].get(code)
        if found:
            return found
        # 사번이 프로필에 없으면 원본 User_Tbl 의 이메일로 한 번 더 찾는다
        source = self.source_users.get(code) or {}
        email = to_text(source.get("EMAIL"))
        if email:
            return self.maps["users"].get("email:" + email.lower())
        return None

    def _resolve(self, kind: str, value: Any, required: bool, label: str) -> str | None:
        code = to_text(value)
        if code is None:
            if required:
                raise RowSkip(f"{label} 없음(NOT NULL)", f"{label} 없음")
            return None
        found = self.maps.get(kind, {}).get(code)
        if found:
            return found
        in_source = code in self.source_codes.get(kind, set())
        if not in_source:
            key = f"{label} 원본 마스터에 없는 코드"
            self.missing[key] += 1
            if required:
                raise RowSkip(f"{label} {code}: {key}", key)
            return None
        key = f"{label} 미이관(Supabase에 아직 없음)"
        self.missing[key] += 1
        if self.dry_run:
            # dry-run: 마스터 이관 전에도 FK 검증이 가능하도록 자리표시자 UUID 사용(전송 안 함)
            return str(uuid.uuid5(uuid.NAMESPACE_URL, f"hanol-dry-run:{kind}:{code}"))
        if required:
            raise RowSkip(f"{label} {code}: {key}", key)
        return None

    def customer(self, value: Any, required: bool = False, label: str = "거래처") -> str | None:
        return self._resolve("customers", value, required, label)

    def item(self, value: Any, required: bool = False, label: str = "품목") -> str | None:
        return self._resolve("items", value, required, label)


# ===========================================================================
# 6. 테이블별 변환기 (원본 MS-SQL 컬럼 → Supabase 컬럼)
# ===========================================================================

CUSTOMER_OPTION_COLS = [
    "SOGU", "TQTYWAY", "UNTWAY", "RNDKEY", "WIGU", "YMKEY", "JAIP", "GERLIST", "HOGI",
    "WHOUSE", "DGU1", "DGU2", "DGU3", "DGU4", "DGU5", "DGU6", "DGU7", "DGU8",
    "BIMGU", "DYEGU", "INGGU", "CHUNGGU", "CHUNGGU1",
]
ITEM_OPTION_COLS = ["JEGU", "ITEM_IMAG", "UNITDAN", "UNITTAX"]
ACT_TIME_COLS = ["AM_T1", "AM_T2", "AM_ACT", "PM_T1", "PM_T2", "PM_ACT", "NT_T1", "NT_T2", "NT_ACT"]
PUB_DISPLAY_COLS = [
    "PRT_PATH", "TRD_JSNO", "TRD_JSNOS", "IWGU", "ICOLORGU", "CCOLORGU", "SUBUL_GUBUN",
    "YPUM_GUBUN", "LOSS_GUBUN", "TONG_GUBUN", "BUSINESS_GUBUN", "ORDER_GUBUN", "ORDER_SORT",
    "SORT_GU", "SOYO_GUBUN", "SOYO_GUBUN1", "SOYO_GUBUN2", "GRADE_GUBUN", "IGSOYO_GUBUN",
    "PROC_CUST1", "PROC_CUST2", "CUST_COUNT", "ORDNO_TAG", "YMKEY", "WIGU", "RNDKEY",
    "ZERO_UNTWAY", "TITLE", "PERIOD", "JEGOC", "PRTFORM_SHOW", "PRTCODE_SHOW", "KADONG_GUBUN",
]


def build_company(row: dict, ctx: Ctx | None = None) -> dict:
    target = {
        "code": to_text(row.get("company_code")) or "01",
        "name": to_text(row.get("company_name")) or "한올텍스",
        "business_id": to_text(row.get("business_id")),
        "representative_name": to_text(row.get("master_name")),
        "business_category": to_text(row.get("status")),
        "business_category_detail": to_text(row.get("status2")),
        "business_item": to_text(row.get("item")),
        "company_type": to_text(row.get("type")),
        "phone": to_text(row.get("office_phone")),
        "fax": to_text(row.get("office_fax")),
        "postal_code": to_text(row.get("post_serial")),
        "address": to_text(row.get("addr")),
        "tax_office_code": to_text(row.get("tax_office_code")),
        "tax_office_name": to_text(row.get("tax_office_name")),
        "tax_manager": to_text(row.get("tax_man")),
        "bank_name": to_text(row.get("BANK")),
        "bank_account_number": to_text(row.get("BANK_ACC")),
        "bank_account_holder": to_text(row.get("BANK_NO")),
    }
    cfg = ctx.cfg if ctx else None
    if cfg and cfg.migrate_resident_id:
        target["resident_id"] = to_text(row.get("jumin_no"))
    tz = cfg.source_tz if cfg else timezone(timedelta(hours=9))
    return with_times(target, row, tz)


def build_company_settings(act: dict | None, pub: dict | None,
                           margins: list[dict], signatures: list[dict], ctx: Ctx) -> dict:
    row: dict[str, Any] = {"company_id": ctx.company_id}
    if act:
        row["shift_times"] = {name: to_int(act.get(name)) for name in ACT_TIME_COLS
                              if to_int(act.get(name)) is not None}
    if pub:
        display = {}
        for name in PUB_DISPLAY_COLS:
            text = to_text(pub.get(name))
            if text is not None:
                display[name.lower()] = text
        row["display_options"] = display
        fiscal = to_int(pub.get("PERIOD")) or to_int(pub.get("YMKEY")) or 1
        row["fiscal_month"] = max(1, min(12, fiscal))
    if margins:
        row["print_margins"] = [{
            "FileName": to_text(m.get("FileName")),
            "UserGu": to_text(m.get("UserGu")),
            "UserName": to_text(m.get("UserName")),
            "TopMargin": to_num(m.get("TopMargin"), 3),
            "LeftMargin": to_num(m.get("LeftMargin"), 3),
            "BottomMargin": to_num(m.get("BottomMargin"), 3),
            "RightMargin": to_num(m.get("RightMargin"), 3),
        } for m in margins]
    if signatures:
        row["print_signatures"] = [{
            "company_code": to_text(s.get("company_code")),
            "gu": to_text(s.get("gu")),
            "class": to_text(s.get("class")),
            "man": to_text(s.get("man")),
        } for s in signatures]
    row["currency"] = "KRW"
    times = act or pub or (margins[0] if margins else None) or (signatures[0] if signatures else None)
    if times:
        with_times(row, times, ctx.tz)
    return row


def build_common_code(source: str, row: dict, ctx: Ctx) -> dict:
    if source == "KAGU":
        return {
            "company_id": ctx.company_id,
            "group_code": "KAGU",
            "group_name": "가구(보관구역)",
            "code": req_text(row.get("KAGU_CODE"), "KAGU_CODE"),
            "name": to_text(row.get("KAGU_NAME")),
            "sort_order": 0,
            "extra": {"gu": to_text(row.get("Kagu_Gu"))} if to_text(row.get("Kagu_Gu")) else {},
            "created_by": ctx.created_by(row),
            **{k: v for k, v in with_times({}, row, ctx.tz).items()},
        }
    target = {
        "company_id": ctx.company_id,
        "group_code": req_text(row.get("WORK_CODE"), "WORK_CODE"),
        "group_name": to_text(row.get("WORK_NAME")),
        "code": req_text(row.get("CODE_VALU"), "CODE_VALU"),
        "name": to_text(row.get("CODE_NAME")),
        "sort_order": to_int(row.get("SMLL_SQEN")) or 0,
        "grade": to_int(row.get("GRAD_GUBN")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_customer(source: str, row: dict, ctx: Ctx) -> dict:
    code = req_text(row.get("cust_id"), "cust_id")
    target = {
        "company_id": ctx.company_id,
        "code": code,
        "name": to_text(row.get("full_name")) or code,
        "short_name": to_text(row.get("short_name")),
        "partner_class": to_text(row.get("class")),
        "representative_name": to_text(row.get("master_name")),
        "business_id": to_text(row.get("business_id")),
        "business_category": to_text(row.get("status")),
        "business_item": to_text(row.get("item")),
        "phone": to_text(row.get("office_phone")),
        "fax": to_text(row.get("office_fax")),
        "mobile": to_text(row.get("Mobile_Phone")),
        "email": to_text(row.get("EMail")),
        "contact_name": to_text(row.get("charger")),
        "note": to_text(row.get("rem")),
        "postal_code": to_text(row.get("post_serial")),
        "address": to_text(row.get("addr")),
        "postal_code2": to_text(row.get("post_serial2")),
        "address2": to_text(row.get("addr2")),
        "payment_term_days": to_int(row.get("NEGO_DAY")),
        "tax_rate": to_num(row.get("TAX"), 2),
        "is_active": True,  # 원본에 사용여부 컬럼 없음
        "options": options_from(row, CUSTOMER_OPTION_COLS, int_keys=("HOGI",)),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_item(source: str, row: dict, ctx: Ctx) -> dict:
    code = req_text(row.get("ITEM_CODE"), "ITEM_CODE")
    delgu = (to_text(row.get("DELGU")) or "").upper()
    target = {
        "company_id": ctx.company_id,
        "code": code,
        "legacy_code": to_text(row.get("ITEMNO")),
        "name": to_text(row.get("ITEM_NAME")) or code,
        "full_name": to_text(row.get("ITEM_FULLNAME")),
        "category": to_text(row.get("ITEM_GU")),
        "sub_category": to_text(row.get("ITEM_MID_GU")),
        "material_category": to_text(row.get("WONJ_MID_GU")),
        "item_type": to_text(row.get("ITEM_TYPE")),
        "supplier_id": ctx.customer(row.get("CUST_CODE"), required=False, label="공급처"),
        "unit": to_text(row.get("UNIT")),
        "unit_code": to_text(row.get("UNIT_CODE")),
        "cost_unit": to_text(row.get("COST_UNIT")),
        "unit_price": to_num(row.get("UNIT_COST"), 2),
        "price": to_num(row.get("UNT"), 2),
        "cost": to_num(row.get("WON_UNT"), 2),
        "denier": to_text(row.get("ITEM_DEN")),
        "density": to_num(row.get("RATE"), 3),
        "size_unit": to_num(row.get("SIZ_UNT"), 3),
        "weight_unit": to_num(row.get("GORI_UNT"), 3),
        "spec_width1": to_int(row.get("OFFR_SPC1")),
        "spec_width2": to_int(row.get("OFFR_SPC2")),
        "jung": to_int(row.get("JUNG")),
        "is_active": delgu not in ("N", "0", "F", "X"),
        "options": options_from(row, ITEM_OPTION_COLS),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_consumption_standard(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "source": source,
        "customer_id": ctx.customer(row.get("CUST_CODE"), required=True, label="거래처"),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), required=True, label="생지품목"),
        "consumption_type": to_int(row.get("SOYO_TYPE")) if to_int(row.get("SOYO_TYPE")) is not None else 0,
        "gubun": to_text(row.get("GUBN")),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), required=False, label="원사품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "width": to_num(row.get("WIDTH"), 3),
        "density": to_num(row.get("DENSITY"), 3),
        "denier": to_num(row.get("DEN"), 3),
        "loss_rates": array_nums(row, [f"LOSS{i}" for i in range(1, 11)]),
        "net": to_num(row.get("NET"), 3),
        "consumption": to_num(row.get("SOYO"), 3),
        "note": to_text(row.get("ETC")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_yarn_transaction(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "direction": "in",  # 원본 IM_WNSA 에는 입/출고 구분 컬럼이 없음
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "slip_no": to_text(row.get("ILNO")),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "receipt_customer_id": ctx.customer(row.get("SIPCUST_CODE"), label="실입고처"),
        "lot_no": to_text(row.get("LOT")),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "tm": to_int(row.get("TM")),
        "box_qty": to_int(row.get("BOX")),
        "cone_qty": to_int(row.get("CON")),
        "weight_kg": to_num(row.get("QTY"), 3),
        "note": to_text(row.get("ETC")),
        "memo": to_text(row.get("MEMO")),
        "note2": to_text(row.get("ETC2")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_yarn_balance(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "gubun": req_text(row.get("GUBN"), "GUBN"),
        "balance_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "quantity": to_num(row.get("QTY"), 3),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_yarn_consumption(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "start_date": to_date(row.get("SDAT"), label="SDAT"),
        "end_date": to_date(row.get("EDAT"), label="EDAT"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "product_qty": to_int(row.get("QTY")),
        "gubun2": to_text(row.get("GUBN2")),
        "consumption_type": to_int(row.get("SOYO_TYPE")),
        "gubun": to_text(row.get("GUBN")),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "consumption": to_num(row.get("SOYO"), 3),
        "loss1": to_num(row.get("LOSS1"), 3),
        "loss2": to_num(row.get("LOSS2"), 3),
        "loss3": to_num(row.get("loss3"), 3),
        "total_consumption": to_num(row.get("TSOYO"), 3),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_yarn_loss(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "gubun": req_text(row.get("GUBN"), "GUBN"),
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "quantity": to_num(row.get("QTY"), 3),
        "note": to_text(row.get("ETC")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_beam_transaction(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "beam_no": req_text(row.get("BIMNO"), "BIMNO"),
        "slip_no": to_text(row.get("ILNO")),
        "gubun": to_text(row.get("GUBN")),
        "customer_id": ctx.customer(row.get("CHCUST_CODE")),
        "receipt_customer_id": ctx.customer(row.get("IPCUST_CODE"), label="실입고처"),
        "scheduled_customer_id": ctx.customer(row.get("SCHCUST_CODE"), label="예정출고처"),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "consumption_gubun": to_text(row.get("SOYO_GUBN")),
        "consumption_type": to_int(row.get("SOYO_TYPE")),
        "df_no": to_text(row.get("DFNO")),
        "lot_no": to_text(row.get("LOT")),
        "qty": to_int(row.get("QTY")),
        "unit": to_text(row.get("UNIT")),
        "unit_price": to_num(row.get("UNT"), 2),
        "tax": to_num(row.get("TAX"), 2),
        "beam_weight": to_num(row.get("BIM_WGHT"), 3),
        "schedule_date": to_date(row.get("S_DAT"), label="S_DAT"),
        "schedule_seq_no": to_text(row.get("S_SEQN_NUMB")),
        "gu": to_text(row.get("GU")),
        "jaip": to_text(row.get("JAIP")),
        "sub_material_note": to_text(row.get("BOO_ETC")),
        "sub_material_qty": to_int(row.get("BOO_QTY")),
        "note": to_text(row.get("ETC")),
        "memo": to_text(row.get("MEMO")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_beam_balance(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "gubun": req_text(row.get("GUBN"), "GUBN"),
        "balance_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "lot_no": to_text(row.get("LOT")),
        "quantity": to_num(row.get("QTY"), 3),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_sub_material_transaction(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "head_no": to_text(row.get("HEAD_NUMB")),
        "gubun": to_text(row.get("GUBN")),
        "customer_id": ctx.customer(row.get("CHCUST_CODE")),
        "receipt_customer_id": ctx.customer(row.get("IPCUST_CODE"), label="입고처"),
        "item_id": ctx.item(row.get("ITEM_CODE"), label="부자재품목"),
        "qty": to_int(row.get("QTY")),
        "note": to_text(row.get("ETC")),
        "gu": to_text(row.get("GU")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_sub_material_balance(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "balance_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "item_id": ctx.item(row.get("ITEM_CODE"), label="부자재품목"),
        "qty": to_int(row.get("QTY")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_weaving_log(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "gubun": req_text(row.get("GUBN"), "GUBN"),
        "slip_no": req_text(row.get("ILNO"), "ILNO"),
        "lot_no": to_text(row.get("LOT")),
        "lot_ct": req_text(row.get("LOTCT"), "LOTCT"),
        "grade": req_text(row.get("GRADE"), "GRADE"),
        "jingu": req_text(row.get("JNGU"), "JNGU"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "detail_qty": array_ints(row, [f"Q{i}" for i in range(1, 11)]),
        "rolls": to_int(row.get("ROLL")),
        "qty": to_int(row.get("QTY")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_fabric_outbound(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "slip_no": req_text(row.get("ILNO"), "ILNO"),
        "lot_no": req_text(row.get("LOT"), "LOT"),
        "grade": req_text(row.get("GRADE"), "GRADE"),
        "outbound_date": to_date(row.get("DAT"), label="DAT"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "outbound_customer_id": ctx.customer(row.get("CHCUST_CODE"), label="출고처"),
        "scheduled_customer_id": ctx.customer(row.get("SCHCUST_CODE"), label="예정출고처"),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "rolls": to_int(row.get("ROLL")),
        "qty": to_int(row.get("QTY")),
        "order_no": to_text(row.get("ordno")),
        "note": to_text(row.get("ETC")),
        "memo": to_text(row.get("MEMO")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_fabric_grade(source: str, row: dict, ctx: Ctx) -> dict:
    lot_serial = to_int(row.get("LOTNO"))
    if lot_serial is None:
        raise RowSkip("LOTNO 없음(NOT NULL)", "LOTNO 없음")
    target = {
        "company_id": ctx.company_id,
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "lot_serial": lot_serial,
        "lot_no": to_text(row.get("LOT")),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "consumption_type": to_int(row.get("SOYO_TYPE")),
        "grade_rolls": array_ints(row, [f"ROLL{i}" for i in range(1, 7)]),
        "grade_qtys": array_ints(row, [f"QTY{i}" for i in range(1, 7)]),
        "total_amount": to_num(row.get("TUNT"), 2),
        "density": to_num(row.get("MIL"), 3),
        "unit_price": to_num(row.get("UNT"), 2),
        "work_qty": to_int(row.get("WORK_MQTY")),
        "sjunt": to_num(row.get("SJUNT"), 3),
        "note": to_text(row.get("ETC")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_fabric_balance(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "balance_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "lot_no": to_text(row.get("LOT")),
        "grade_rolls": array_ints(row, [f"ROLL{i}" for i in range(1, 7)]),
        "grade_qtys": array_ints(row, [f"QTY{i}" for i in range(1, 7)]),
        "kagu_code": to_text(row.get("KAGU_CODE")),  # SJ_JAN 에만 있음
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_fabric_consumption(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "customer_id": ctx.customer(row.get("CUST_CODE"), required=True, label="거래처"),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), required=True, label="생지품목"),
        "consumption_type": to_int(row.get("SOYO_TYPE")) if to_int(row.get("SOYO_TYPE")) is not None else 0,
        "consumption_gubun": req_text(row.get("SOYO_GUBN"), "SOYO_GUBN"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "yarn_item_id": ctx.item(row.get("YPUM_CODE"), label="원사품목"),
        "tm": to_int(row.get("TM")),
        "bon": to_int(row.get("BON")),
        "denier": to_num(row.get("DEN"), 3),
        "hap": to_int(row.get("HAP")),
        "density": to_num(row.get("MIL"), 3),
        "weaving_width": to_num(row.get("SPOG"), 3),
        "loss1": to_num(row.get("LOSS1"), 3),
        "loss2": to_num(row.get("LOSS2"), 3),
        "loss3": to_num(row.get("loss3"), 3),
        "consumption": to_num(row.get("SOYO"), 3),
        "unit_qty": to_num(row.get("UNT"), 3),
        "total_consumption": to_num(row.get("TUNT"), 3),
        "slip_date": to_date(row.get("DAT"), label="DAT"),
        "machine_type": to_text(row.get("MACH_TYPE")),
        "note": to_text(row.get("ETC")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_fabric_memo(source: str, row: dict, ctx: Ctx) -> dict:
    if source == "SJ_ETC":
        target = {
            "company_id": ctx.company_id,
            "source": "SJ_ETC",
            "memo_date": to_date(row.get("DAT"), required=True, label="DAT"),
            "customer_id": ctx.customer(row.get("CUST_CODE"), required=True, label="거래처"),
            "product_item_id": ctx.item(row.get("IPUM_CODE"), required=True, label="생지품목"),
            "memo": to_text(row.get("MEMO")),
            "created_by": ctx.created_by(row),
        }
    else:
        target = {
            "company_id": ctx.company_id,
            "source": "IM_SJ_MEMO",
            "gubun": req_text(row.get("GUBN"), "GUBN"),
            "customer_id": ctx.customer(row.get("CUST_CODE"), required=True, label="거래처"),
            "product_item_id": ctx.item(row.get("ITEM_CODE"), required=True, label="생지품목"),
            "tm": to_int(row.get("TM")),
            "bon": to_int(row.get("BON")),
            "memo": to_text(row.get("MEMO")),
            "created_by": ctx.created_by(row),
        }
    return with_times(target, row, ctx.tz)


def build_fabric_loss(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "lot_no": to_text(row.get("LOT")),
        "grade_rolls": array_ints(row, [f"ROLL{i}" for i in range(1, 7)]),
        "grade_qtys": array_ints(row, [f"QTY{i}" for i in range(1, 7)]),
        "note": to_text(row.get("ETC")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


def build_monthly_settlement(source: str, row: dict, ctx: Ctx) -> dict:
    target = {
        "company_id": ctx.company_id,
        "slip_date": to_date(row.get("DAT"), required=True, label="DAT"),
        "seq_no": req_text(row.get("SEQN_NUMB"), "SEQN_NUMB"),
        "customer_id": ctx.customer(row.get("CUST_CODE")),
        "product_item_id": ctx.item(row.get("IPUM_CODE"), label="생지품목"),
        "unit_price": to_num(row.get("UNT"), 2),
        "qty": to_int(row.get("QTY")),
        "amount": to_num(row.get("AMT"), 2),
        "tax_amount": to_num(row.get("TAXAMT"), 2),
        "total_amount": to_num(row.get("TUNT"), 2),
        "cost_amount": to_num(row.get("MIL"), 2),
        "start_date": to_date(row.get("SDAT"), label="SDAT"),
        "end_date": to_date(row.get("EDAT"), label="EDAT"),
        "invoice_no1": to_text(row.get("MNO1")),
        "invoice_no2": to_text(row.get("MNO2")),
        "invoice_date": to_date(row.get("MNO_DAT"), label="MNO_DAT"),
        "billing_key": to_text(row.get("JKEY")),
        "tmp_memo": to_text(row.get("tmp_Memo")),
        "memo": to_text(row.get("MEMO")),
        "note": to_text(row.get("ETC")),
        "created_by": ctx.created_by(row),
    }
    return with_times(target, row, ctx.tz)


# ===========================================================================
# 7. 이관 단계 정의 (외래키 의존 순서)
# ===========================================================================

@dataclass
class Step:
    key: str                      # 대상 테이블명 (= --tables 이름)
    title: str
    sources: list[str]
    target: str
    conflict: list[str] | None    # upsert on_conflict (fabric_memos 는 부분 유니크라 None)
    builder: Callable[[str, dict, Ctx], dict]
    dedupe_columns: list[str] | None = None
    dedupe_func: Callable[[dict], tuple] | None = None
    delete_filters: list[dict] | None = None  # 부분 유니크 테이블: 원본 구분별 선삭제


STEPS: list[Step] = [
    Step("common_codes", "공통코드 + KAGU", ["COMMON_TBL", "KAGU"], "common_codes",
         ["company_id", "group_code", "code"], build_common_code,
         dedupe_columns=["company_id", "group_code", "code"]),
    Step("customers", "거래처", ["cust_tbl"], "customers",
         ["company_id", "code"], build_customer, dedupe_columns=["company_id", "code"]),
    Step("items", "품목", ["ITEM_INFO"], "items",
         ["company_id", "code"], build_item, dedupe_columns=["company_id", "code"]),
    Step("consumption_standards", "소요량 설계 기준", ["PLAN_DTL", "PLAN_DTL_SB"], "consumption_standards",
         ["company_id", "source", "product_item_id", "customer_id", "consumption_type", "seq_no"],
         build_consumption_standard,
         dedupe_columns=["company_id", "source", "product_item_id", "customer_id",
                         "consumption_type", "seq_no"]),
    Step("yarn_transactions", "원사 입출고", ["IM_WNSA"], "yarn_transactions",
         ["company_id", "slip_date", "seq_no"], build_yarn_transaction,
         dedupe_columns=["company_id", "slip_date", "seq_no"]),
    Step("yarn_balances", "원사 수불/잔량", ["IM_JAN"], "yarn_balances",
         ["company_id", "gubun", "balance_date", "seq_no"], build_yarn_balance,
         dedupe_columns=["company_id", "gubun", "balance_date", "seq_no"]),
    Step("yarn_consumptions", "원사 소요", ["IM_SOYO_TBL"], "yarn_consumptions",
         ["company_id", "slip_date", "seq_no"], build_yarn_consumption,
         dedupe_columns=["company_id", "slip_date", "seq_no"]),
    Step("yarn_losses", "원사 로스", ["IM_LOSS"], "yarn_losses",
         ["company_id", "gubun", "slip_date", "seq_no"], build_yarn_loss,
         dedupe_columns=["company_id", "gubun", "slip_date", "seq_no"]),
    Step("beam_transactions", "빔 입출고", ["BIM_IPCH"], "beam_transactions",
         ["company_id", "slip_date", "beam_no"], build_beam_transaction,
         dedupe_columns=["company_id", "slip_date", "beam_no"]),
    Step("beam_balances", "빔 수불/잔량", ["BIM_JAN"], "beam_balances",
         ["company_id", "gubun", "balance_date", "seq_no"], build_beam_balance,
         dedupe_columns=["company_id", "gubun", "balance_date", "seq_no"]),
    Step("weaving_logs", "직조 생산일보", ["JAJIK_TBL_DTL"], "weaving_logs",
         ["company_id", "gubun", "slip_no", "lot_ct", "grade", "jingu", "seq_no"],
         build_weaving_log,
         dedupe_columns=["company_id", "gubun", "slip_no", "lot_ct", "grade", "jingu", "seq_no"]),
    Step("fabric_grades", "생지 등급(생산 LOT)", ["IM_SJ_GRADE"], "fabric_grades",
         ["company_id", "slip_date", "seq_no", "lot_serial"], build_fabric_grade,
         dedupe_columns=["company_id", "slip_date", "seq_no", "lot_serial"]),
    Step("fabric_outbound", "생지 출고", ["IM_SJ_CHUL"], "fabric_outbound",
         ["company_id", "slip_no", "lot_no", "grade"], build_fabric_outbound,
         dedupe_columns=["company_id", "slip_no", "lot_no", "grade"]),
    # SJ_JAN(구버전 2건)을 먼저 보내고 IM_SJ_JAN 이 같은 키를 덮어쓰도록 순서 고정
    Step("fabric_balances", "생지 수불/재고", ["SJ_JAN", "IM_SJ_JAN"], "fabric_balances",
         ["company_id", "balance_date", "seq_no"], build_fabric_balance,
         dedupe_columns=["company_id", "balance_date", "seq_no"]),
    Step("fabric_consumptions", "생지별 원사 소요", ["IM_SJ_SOYO"], "fabric_consumptions",
         ["company_id", "customer_id", "product_item_id", "consumption_type", "consumption_gubun", "seq_no"],
         build_fabric_consumption,
         dedupe_columns=["company_id", "customer_id", "product_item_id", "consumption_type",
                         "consumption_gubun", "seq_no"]),
    Step("fabric_losses", "생지 로스", ["IM_SJ_LOSS"], "fabric_losses",
         ["company_id", "slip_date", "seq_no"], build_fabric_loss,
         dedupe_columns=["company_id", "slip_date", "seq_no"]),
    # fabric_memos 는 원본 키가 두 갈래(부분 유니크 인덱스 2개)라 upsert 대신 원본 구분별로 지우고 다시 넣는다
    Step("fabric_memos", "생지 메모", ["IM_SJ_MEMO", "SJ_ETC"], "fabric_memos",
         None, build_fabric_memo, dedupe_func=memo_dedupe_key,
         delete_filters=[{"source": "IM_SJ_MEMO"}, {"source": "SJ_ETC"}]),
    Step("monthly_settlements", "임직료 정산", ["IM_TOT"], "monthly_settlements",
         ["company_id", "slip_date", "seq_no"], build_monthly_settlement,
         dedupe_columns=["company_id", "slip_date", "seq_no"]),
    Step("sub_material_transactions", "부자재 입출고", ["BOO_TBL"], "sub_material_transactions",
         ["company_id", "slip_date", "seq_no"], build_sub_material_transaction,
         dedupe_columns=["company_id", "slip_date", "seq_no"]),
    Step("sub_material_balances", "부자재 재고", ["BOO_JAN"], "sub_material_balances",
         ["company_id", "balance_date", "seq_no"], build_sub_material_balance,
         dedupe_columns=["company_id", "balance_date", "seq_no"]),
]

STEP_BY_NAME: dict[str, Step] = {}
for _step in STEPS:
    STEP_BY_NAME[_step.key] = _step
    STEP_BY_NAME[_step.target] = _step
    for _source in _step.sources:
        STEP_BY_NAME[_source.lower()] = _step
STEP_BY_NAME["company"] = None  # type: ignore[assignment]
STEP_BY_NAME["companies"] = None  # type: ignore[assignment]
STEP_BY_NAME["company_tbl"] = None  # type: ignore[assignment]


# ===========================================================================
# 8. 통계 · 오류 기록
# ===========================================================================

@dataclass
class Stats:
    key: str
    title: str
    target: str = ""
    source_rows: int = 0
    built: int = 0
    sent: int = 0
    skipped: int = 0
    duplicates: int = 0
    failed: int = 0
    reasons: Counter = field(default_factory=Counter)
    started: float = field(default_factory=time.time)

    @property
    def elapsed(self) -> float:
        return max(0.001, time.time() - self.started)


class ErrorLog:
    def __init__(self, path: Path):
        self.path = path
        self.count = 0

    def write(self, table: str, reason: str, row: dict, response: str = "") -> None:
        self.count += 1
        record = {
            "ts": datetime.now().astimezone().isoformat(timespec="seconds"),
            "table": table,
            "reason": reason,
            "response": response,
            "row": row,
        }
        with self.path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(record, ensure_ascii=False, default=str) + "\n")

    def note(self, table: str, reason: str, row: dict | None = None, response: str = "") -> None:
        """전송 전에 걸러진 행도 같은 파일에 남긴다."""
        self.write(table, reason, row or {}, response)


# ===========================================================================
# 9. 실행기
# ===========================================================================

def iter_sources(conn, sources: Sequence[str], limit: int | None = None
                 ) -> Iterator[tuple[str, dict]]:
    for source in sources:
        sent = 0
        for row in fetch_rows(conn, source):
            yield source, row
            sent += 1
            if limit is not None and sent >= limit:
                break


def run_step(step: Step, conn, rest: Rest, ctx: Ctx, cfg: Config,
             errors: ErrorLog, dry_run: bool, limit: int | None,
             sample: int = 0) -> Stats:
    stats = Stats(step.key, step.title, target=step.target)
    stats.source_rows = sum(
        (min(count_rows(conn, source), limit) if limit else count_rows(conn, source))
        for source in step.sources
    )
    print(f"\n▶ {step.title}  ({' + '.join(step.sources)} → {step.target})  원본 {stats.source_rows:,}행")

    if step.delete_filters and not dry_run:
        for extra in step.delete_filters:
            filters = {"company_id": f"eq.{ctx.company_id}", **{k: f"eq.{v}" for k, v in extra.items()}}
            rest.delete(step.target, filters)
            print(f"  · 기존 {extra} 데이터 정리 완료")

    batch: "OrderedDict[tuple, dict]" = OrderedDict()

    def flush() -> None:
        nonlocal batch
        if not batch:
            return
        if not dry_run:
            send_with_split(rest, step, list(batch.values()), cfg, stats, errors)
        batch = OrderedDict()
        if stats.source_rows:
            pct = stats.built / stats.source_rows * 100
            print(f"\r  {stats.built:,}/{stats.source_rows:,} ({pct:5.1f}%) · {stats.elapsed:5.1f}s",
                  end="", flush=True)

    for source, row in iter_sources(conn, step.sources, limit):
        try:
            target_row = step.builder(source, row, ctx)
        except RowSkip as skip:
            stats.skipped += 1
            stats.reasons[skip.key] += 1
            if not dry_run:
                errors.note(step.target, str(skip), {"source": source, "key": key_hint(row)})
            continue
        if target_row is None:
            continue
        key = step.dedupe_func(target_row) if step.dedupe_func else dedupe_key(
            target_row, step.dedupe_columns or [])
        stats.built += 1
        if key in batch:
            stats.duplicates += 1
            stats.reasons["원본 키 중복(한 배치 내, 뒤 행 우선)"] += 1
        batch[key] = target_row  # 같은 키가 한 배치에 있으면 뒤 행이 이김(DB upsert 와 동일)
        if sample and stats.built <= sample:
            print(f"  · 샘플 {stats.built}: {json.dumps(target_row, ensure_ascii=False, default=str)[:900]}")
        if len(batch) >= cfg.batch_size:
            flush()
    flush()
    if stats.source_rows:
        print()
    return stats


def key_hint(row: dict) -> dict:
    """오류 로그용 짧은 원본 키 (전체 행은 너무 큼)."""
    hint = {}
    for name in ("DAT", "SDAT", "SEQN_NUMB", "ILNO", "BIMNO", "LOT", "GRADE", "LOTNO",
                 "CUST_CODE", "IPUM_CODE", "ITEM_CODE", "YPUM_CODE", "GUBN", "LOTCT", "JNGU"):
        if name in row and row[name] is not None:
            hint[name] = str(row[name])
    return hint


SCHEMA_ERROR_MARKERS = ("PGRST204", "PGRST205", "PGRST106", "42P01", "42703")


def fatal_rest_error(exc: RestError) -> bool:
    """키·스키마 문제는 행을 쪼개도 해결되지 않으므로 즉시 중단한다."""
    return exc.status in (401, 403, 404, 406) or any(
        marker in exc.body for marker in SCHEMA_ERROR_MARKERS)


def send_with_split(rest: Rest, step: Step, rows: list[dict], cfg: Config,
                    stats: Stats, errors: ErrorLog) -> None:
    if not rows:
        return
    conflict = step.conflict or []
    last_error: RestError | None = None
    for attempt in range(cfg.retries):
        try:
            rest.upsert(step.target, rows, conflict)
            stats.sent += len(rows)
            return
        except RestError as exc:
            last_error = exc
            if exc.retryable and attempt < cfg.retries - 1:
                delay = min(2 ** attempt, 20)
                print(f"\n  · 일시 오류({exc.status}) — {delay}s 후 재시도 "
                      f"({attempt + 1}/{cfg.retries})", flush=True)
                time.sleep(delay)
                continue
            break

    assert last_error is not None
    if fatal_rest_error(last_error):
        die(f"{step.target} 전송을 멈춥니다 — HTTP {last_error.status}\n"
            f"  {last_error.details}\n"
            "  · service_role 키가 맞는지(anon 키 아님), supabase-setup.sql 로 테이블 23개를 만들었는지 확인하세요.")
    if len(rows) == 1:
        stats.failed += 1
        stats.reasons[f"전송 실패 HTTP {last_error.status}"] += 1
        errors.write(step.target, str(last_error), rows[0], last_error.details)
        print(f"\n  · 행 1건 실패: {last_error.details[:200]}", flush=True)
        return
    # 배치에 문제 행이 섞였을 가능성 → 반으로 나눠 재시도(문제 행만 격리)
    middle = len(rows) // 2
    send_with_split(rest, step, rows[:middle], cfg, stats, errors)
    send_with_split(rest, step, rows[middle:], cfg, stats, errors)


# ===========================================================================
# 10. 회사 · 설정 · 마스터 맵
# ===========================================================================

def load_company(conn, rest: Rest, cfg: Config, dry_run: bool) -> tuple[str | None, str, dict | None]:
    rows = list(fetch_rows(conn, "company_tbl"))
    source_code = (to_text(rows[0].get("company_code")) if rows else None) or cfg.company_code
    existing = rest.select("companies", select="id,code,name")

    if not dry_run and rows:
        built = [build_company(row) for row in rows]
        if cfg.migrate_resident_id:
            print("  · MIGRATE_RESIDENT_ID=true — 주민번호를 평문으로 옮깁니다(암호화 설정 확인 필요)")
        rest.upsert("companies", built, ["code"])

    existing = rest.select("companies", select="id,code,name")
    by_code = {row["code"]: row for row in existing}
    found = by_code.get(source_code)
    if not found and len(existing) == 1:
        found = existing[0]
        print(f"  · 원본 회사코드 {source_code} 가 없어 유일한 회사({found['code']} {found['name']})를 사용합니다")
    if found:
        return found["id"], source_code, found
    if dry_run:
        print("  · 회사 행이 아직 없습니다(dry-run) — company_id 자리표시자로 검증합니다")
        return None, source_code, None
    die("Supabase 에 회사(companies) 행이 없습니다. supabase-setup.sql 을 먼저 실행하세요.")


def migrate_company_settings(conn, rest: Rest, ctx: Ctx, dry_run: bool) -> Stats:
    stats = Stats("company_settings", "회사 설정(4개 표 병합)", target="company_settings")
    print("\n▶ 회사 설정 병합  (ACT_TIME·PUB_CONFIG·Margin·printer_man_title → company_settings)")
    act = (list(fetch_rows(conn, "ACT_TIME")) or [None])[0]
    pub = (list(fetch_rows(conn, "PUB_CONFIG")) or [None])[0]
    margins = list(fetch_rows(conn, "Margin"))
    signatures = list(fetch_rows(conn, "printer_man_title"))
    stats.source_rows = (1 if act else 0) + (1 if pub else 0) + len(margins) + len(signatures)
    row = build_company_settings(act, pub, margins, signatures, ctx)
    stats.built = 1
    if dry_run:
        print(f"  · 변환 결과: shift_times={len(row.get('shift_times', {}))}키, "
              f"display_options={len(row.get('display_options', {}))}키, "
              f"여백 {len(row.get('print_margins', []))}건, 서명 {len(row.get('print_signatures', []))}건")
    else:
        rest.upsert("company_settings", [row], ["company_id"])
        stats.sent = 1
        print("  · company_settings 1행 upsert 완료")
    return stats


def load_user_map(rest: Rest, company_id: str | None) -> dict[str, str]:
    """user_profiles 를 사번(employee_code)과 이메일 두 키로 캐시."""
    filters = {"company_id": f"eq.{company_id}"} if company_id else {}
    rows = rest.select("user_profiles", filters, select="id,employee_code,email")
    mapping: dict[str, str] = {}
    for row in rows:
        if row.get("employee_code"):
            mapping[str(row["employee_code"])] = row["id"]
        if row.get("email"):
            mapping["email:" + str(row["email"]).lower()] = row["id"]
    return mapping


def load_source_users(conn) -> dict[str, dict]:
    users: dict[str, dict] = {}
    for row in fetch_rows(conn, "User_Tbl"):
        code = to_text(row.get("EmplCode"))
        if code:
            users[code] = row
    return users


def load_id_map(rest: Rest, table: str, code_column: str, company_id: str | None) -> dict[str, str]:
    filters: dict[str, str] = {}
    if company_id:
        filters["company_id"] = f"eq.{company_id}"
    rows = rest.select(table, filters, select=f"id,{code_column}")
    return {str(row[code_column]): row["id"] for row in rows if row.get(code_column) is not None}


def load_source_codes(conn, table: str, column: str) -> set[str]:
    codes: set[str] = set()
    for row in fetch_rows(conn, table):
        code = to_text(row.get(column))
        if code:
            codes.add(code)
    return codes


# ===========================================================================
# 11. 데모 샘플 정리
# ===========================================================================

def clean_demo(conn, rest: Rest, ctx: Ctx, dry_run: bool) -> None:
    print("\n▶ 데모 샘플 정리(--clean-demo)")
    company = ctx.company_id
    # 1) 원사입고 샘플 26건: 앱이 넣은 일련번호는 4자리(0001), 원본은 6자리(000001)
    rows = rest.select("yarn_transactions",
                       {"company_id": f"eq.{company}",
                        "slip_date": "gte.2025-08-01"},
                       select="id,slip_date,seq_no,customer_id,yarn_item_id")
    demo_ids = [row["id"] for row in rows
                if str(row.get("slip_date") or "") <= "2025-08-07"
                and re.fullmatch(r"\d{4}", str(row.get("seq_no") or ""))]
    if dry_run:
        print(f"  · 원사입고 데모 샘플 {len(demo_ids)}건을 지울 예정(dry-run, 실제 삭제 안 함)")
    elif demo_ids:
        rest.delete_in("yarn_transactions", "id", demo_ids)
        print(f"  · 원사입고 데모 샘플 {len(demo_ids)}건 삭제")
    else:
        print("  · 원사입고 데모 샘플 없음")

    # 2) 앱에서 자동 등록한 거래처·품목(원본 마스터에 없는 코드 + created_by 있음)
    for table, code_column, source_table, source_column in (
        ("customers", "code", "cust_tbl", "cust_id"),
        ("items", "code", "ITEM_INFO", "ITEM_CODE"),
    ):
        target_rows = rest.select(table, {"company_id": f"eq.{company}"},
                                  select=f"id,{code_column},name,created_by")
        extras = [row for row in target_rows
                  if row.get(code_column) not in ctx.source_codes["customers" if table == "customers" else "items"]
                  and row.get("created_by")]
        names = ", ".join(f"{row[code_column]} {row.get('name')}" for row in extras[:10])
        if dry_run:
            print(f"  · {table}: 원본에 없는 앱 등록 행 {len(extras)}건 삭제 예정 {('— ' + names) if names else ''}")
        elif extras:
            rest.delete_in(table, "id", [row["id"] for row in extras])
            print(f"  · {table}: 원본에 없는 앱 등록 행 {len(extras)}건 삭제 {('— ' + names) if names else ''}")
        else:
            print(f"  · {table}: 정리할 앱 등록 행 없음")


# ===========================================================================
# 12. 메인
# ===========================================================================

def parse_selection(value: str | None) -> Callable[[str], bool]:
    if not value or value.strip().lower() in ("all", "*"):
        return lambda key: True
    wanted = {part.strip().lower() for part in value.split(",") if part.strip()}
    unknown = [name for name in wanted
               if name not in STEP_BY_NAME and name not in ("company_settings", "companies", "company_tbl")]
    if unknown:
        die(f"--tables 에 알 수 없는 이름: {', '.join(unknown)}\n"
            f"  사용 가능: companies, company_settings, {', '.join(step.key for step in STEPS)}")

    def include(key: str) -> bool:
        if key.lower() in wanted or key.lower() == "companies" and "company_tbl" in wanted:
            return True
        step = STEP_BY_NAME.get(key.lower())
        if step is None:
            return False
        return any(source.lower() in wanted for source in step.sources)

    return include


def print_summary(stats_list: list[Stats], errors: ErrorLog, rest: Rest,
                  ctx: Ctx, dry_run: bool) -> None:
    print("\n" + "=" * 86)
    print(f"{'테이블':34} {'원본':>9} {'변환':>9} {'전송':>9} {'건너뜀':>7} {'실패':>6} {'중복':>5}")
    print("-" * 86)
    totals = Counter()
    for stats in stats_list:
        print(f"{stats.key:34} {stats.source_rows:9,} {stats.built:9,} "
              f"{stats.sent:9,} {stats.skipped:7,} {stats.failed:6,} {stats.duplicates:5,}")
        for name in ("source_rows", "built", "sent", "skipped", "failed", "duplicates"):
            totals[name] += getattr(stats, name)
    print("-" * 86)
    print(f"{'합계':34} {totals['source_rows']:9,} {totals['built']:9,} "
          f"{totals['sent']:9,} {totals['skipped']:7,} {totals['failed']:6,} {totals['duplicates']:5,}")

    reasons: Counter = Counter()
    for stats in stats_list:
        reasons.update(stats.reasons)
    if ctx.missing:
        reasons.update(ctx.missing)
    if reasons:
        print("\n건너뜀·주의 사유")
        for reason, count in reasons.most_common(15):
            print(f"  · {reason}: {count:,}건")

    if dry_run:
        print("\n[dry-run] Supabase 에는 아무것도 쓰지 않았습니다.")
        print("  결과가 이상 없으면  python migrate_mssql_to_supabase.py  로 실제 이관하세요.")
    else:
        print("\nSupabase 현재 행 수 (해당 회사)")
        for stats in stats_list:
            try:
                if stats.target == "companies":
                    value = len(rest.select("companies", select="id"))
                else:
                    value = rest.count(stats.target, {"company_id": f"eq.{ctx.company_id}"})
            except RestError as exc:
                print(f"  · {stats.target}: 확인 실패 {exc.status}")
                continue
            print(f"  · {stats.target}: {value:,}행" if value is not None else
                  f"  · {stats.target}: ?행")
        print(f"\n오류 로그: {errors.path.resolve() if errors.count else '없음'}"
              + (f" ({errors.count}건)" if errors.count else ""))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="한올텍스 MS-SQL → Supabase 데이터 이관",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument("--dry-run", action="store_true", help="쓰기 없이 검증만")
    parser.add_argument("--tables", help="대상 테이블만 (쉼표 구분, 예: customers,items,yarn_transactions)")
    parser.add_argument("--clean-demo", action="store_true", help="앱 데모 샘플을 먼저 정리")
    parser.add_argument("--batch-size", type=int, help="배치 크기(기본 500)")
    parser.add_argument("--limit", type=int, help="테이블마다 앞 N건만 이관(연결 확인용)")
    parser.add_argument("--sample", type=int, default=0, help="dry-run 변환 샘플 출력 건수")
    parser.add_argument("--env-file", default=str(Path(__file__).with_name(".env")))
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args(argv)

    cfg = Config.from_env(Path(args.env_file))
    if args.batch_size:
        cfg.batch_size = max(50, min(1000, args.batch_size))
    include = parse_selection(args.tables)
    started = time.time()

    print("한올텍스 ERP — MS-SQL → Supabase 이관")
    print(f"  MS-SQL : {cfg.mssql_server} / {cfg.mssql_database} "
          f"({'Windows 인증' if cfg.mssql_trusted else 'SQL 인증'})")
    print(f"  Supabase: {cfg.supabase_url}")
    print(f"  모드    : {'DRY-RUN(검증만)' if args.dry_run else '실제 이관'}"
          f", 배치 {cfg.batch_size}건")
    if not cfg.supabase_key:
        die(".env 에 SUPABASE_SERVICE_ROLE_KEY 가 없습니다. README_MIGRATE.md 2단계를 보세요.")
    if cfg.supabase_key.startswith("eyJ") and len(cfg.supabase_key) < 100:
        die("SUPABASE_SERVICE_ROLE_KEY 가 너무 짧습니다. service_role 키 전체를 복사했는지 확인하세요.")

    cfg.verbose = args.verbose
    rest = Rest(cfg.supabase_url, cfg.supabase_key, verbose=cfg.verbose)
    conn = connect_mssql(cfg)
    errors = ErrorLog(cfg.error_log)

    company_id, source_company_code, _ = load_company(conn, rest, cfg, args.dry_run)
    ctx_company = company_id or PLACEHOLDER_COMPANY_ID

    maps = {
        "customers": load_id_map(rest, "customers", "code", company_id),
        "items": load_id_map(rest, "items", "code", company_id),
        "users": load_user_map(rest, company_id),
    }
    source_users = load_source_users(conn)
    source_codes = {
        "customers": load_source_codes(conn, "cust_tbl", "cust_id"),
        "items": load_source_codes(conn, "ITEM_INFO", "ITEM_CODE"),
    }
    print(f"  마스터 캐시: 거래처 {len(maps['customers']):,} · 품목 {len(maps['items']):,} · "
          f"직원 {len(maps['users']):,}(원본 {len(source_users):,}) / 원본코드 거래처 {len(source_codes['customers']):,} · "
          f"품목 {len(source_codes['items']):,}")
    if not maps["users"]:
        print("  · user_profiles 가 비어 있어 created_by 는 NULL 로 들어갑니다(계정 생성 후 재실행하면 채워집니다)")

    ctx = Ctx(cfg, ctx_company, args.dry_run, maps, source_codes, source_users)

    stats_list: list[Stats] = []
    if args.clean_demo:
        if company_id is None:
            print("  · 회사가 없어 데모 정리를 건너뜁니다")
        else:
            clean_demo(conn, rest, ctx, args.dry_run)

    if include("companies"):
        stats = Stats("companies", "회사", target="companies")
        stats.source_rows = count_rows(conn, "company_tbl")
        stats.built = stats.source_rows
        stats.sent = 0 if args.dry_run else stats.source_rows
        stats_list.append(stats)

    if include("company_settings"):
        stats_list.append(migrate_company_settings(conn, rest, ctx, args.dry_run))

    for step in STEPS:
        if not include(step.key):
            continue
        stats_list.append(run_step(step, conn, rest, ctx, cfg, errors,
                                   args.dry_run, args.limit, args.sample))
        # 마스터를 방금 넣었다면 UUID 캐시를 다시 읽어 전표 FK 로 연결한다
        if not args.dry_run and step.key in ("customers", "items"):
            column = "code"
            ctx.maps[step.key] = load_id_map(rest, step.key, column, company_id)
            print(f"  · ID 캐시 갱신: {step.key} {len(ctx.maps[step.key]):,}건")

    print_summary(stats_list, errors, rest, ctx, args.dry_run)
    print(f"\n총 소요 {time.time() - started:.1f}s")
    return 0 if all(stats.failed == 0 for stats in stats_list) else 2


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        print("\n[중단] 사용자가 중단했습니다. 다시 실행하면 이어서 upsert 합니다.", file=sys.stderr)
        raise SystemExit(130)
    except RestError as exc:
        print(f"\n[중단] Supabase 요청 실패: HTTP {exc.status}\n  {exc.details}", file=sys.stderr)
        raise SystemExit(1)
