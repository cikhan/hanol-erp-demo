# MS-SQL → Supabase 데이터 이관 안내

집 PC의 MS-SQL(`.\SQLEXPRESS` 의 `hanall_db`)에 있는 **실데이터 약 48.5만 행**을
Supabase(`https://aohjesypdrwrvbtgixbx.supabase.co`)로 옮기는 스크립트입니다.

- 스크립트: [`migrate_mssql_to_supabase.py`](migrate_mssql_to_supabase.py)
- 매핑 기준: [`../db-mapping.md`](../db-mapping.md) · 스키마: [`../supabase-schema.sql`](../supabase-schema.sql)
- 원본을 **읽기만** 하고, Supabase 에는 `service_role` 키로 씁니다.
- 여러 번 실행해도 중복이 생기지 않습니다(전표는 upsert, 메모는 원본 구분별 재적재).

---

## 0. 먼저 확인 — 이관 전제

| 항목 | 확인 |
| --- | --- |
| 스키마 | Supabase SQL Editor 에서 **`supabase-setup.sql` 을 먼저 실행** (테이블 23개) |
| 계정 | 앱 로그인용 Auth 계정 1개 이상 생성 (Dashboard → Authentication → Users) |
| MS-SQL | `.\SQLEXPRESS` 인스턴스가 켜져 있고 `hanall_db` 가 복원되어 있음 |
| 네트워크 | 집 PC에서 `https://aohjesypdrwrvbtgixbx.supabase.co` 접속 가능 |
| 민감정보 | `.env` 는 **절대 GitHub 에 올리지 마세요**. `.gitignore` 에 이미 제외되어 있습니다 |

**옮기지 않는 것**(설계상 제외 — `db-mapping.md` 5-4·11장)

- `WORK_USER_LOG`(28.5만 행 접속 로그), `post_tbl`(옛 우편번호), 인쇄 버퍼 `tmpBill`·`IMSI_*` 등 11개 표
- 평문 비밀번호(`User_Tbl.CmdPass`, `cust_tbl.PASS_WORD`) → Supabase Auth 로 대체
- 회사 도장 이미지(`company_tbl.Sign_Image`) → Storage 업로드는 별도 작업
- 주민번호(`company_tbl.jumin_no`) → **기본값은 이관 안 함**. 필요하면 2단계의 `MIGRATE_RESIDENT_ID=true`
  (평문 저장이므로 Supabase Vault/암호화 설정을 먼저 하세요)
- `user_profiles`(임직원) → Auth 계정을 만든 뒤 `created_by` 매핑에만 사용.
  계정 프로필의 `employee_code` 가 원본 `User_Tbl.EmplCode`(사번)와 같거나, 프로필 이메일이
  원본 `User_Tbl.EMAIL` 과 같으면 `created_by` 가 연결됩니다. 둘 다 아니면 NULL 로 들어갑니다.
  (사번이 비어 있으면 앱 설정에서 채우거나 `update public.user_profiles set employee_code='1001' where email='...';` 실행 후 재이관)

---

## 1. Python 과 ODBC 드라이버 준비 (집 PC, 1회)

PowerShell 기준입니다.

```powershell
# Python 3.10 이상인지 확인
python --version

# 필요한 패키지
cd <저장소>\scripts
python -m pip install -r requirements.txt
```

**SQL Server ODBC 드라이버**가 필요합니다. 아래 명령으로 설치된 드라이버를 확인하세요.

```powershell
Get-OdbcDriver | Where-Object { $_.Name -like "*SQL Server*" } | Select-Object Name
```

`ODBC Driver 18 for SQL Server` 가 없으면 Microsoft 배포 페이지에서 설치합니다.
<https://learn.microsoft.com/sql/connect/odbc/download-odbc-driver-for-sql-server>

> 드라이버 17/18 은 기본으로 암호화 연결을 시도합니다. 스크립트가 `Encrypt=yes;TrustServerCertificate=yes`
> 를 자동으로 넣으므로 로컬 자체 서명 인증서로도 접속됩니다.
> 그래도 `SSL Provider: ... certificate` 오류가 나면 `MSSQL_DRIVER=ODBC Driver 17 for SQL Server` 로 바꿔 보세요.

연결만 먼저 확인하려면:

```powershell
python - <<'PY'
import pyodbc
print(pyodbc.drivers())
cn = pyodbc.connect(r"DRIVER={ODBC Driver 18 for SQL Server};SERVER=.\SQLEXPRESS;DATABASE=hanall_db;Trusted_Connection=yes;Encrypt=yes;TrustServerCertificate=yes")
print(cn.execute("select count(*) from [dbo].[IM_WNSA]").fetchone())
PY
```

---

## 2. `.env` 만들기 (1회)

```powershell
Copy-Item .env.example .env
notepad .env
```

채울 값:

| 키 | 값 | 설명 |
| --- | --- | --- |
| `MSSQL_SERVER` | `.\SQLEXPRESS` | 인스턴스 이름. 원격이면 `192.168.0.10\SQLEXPRESS` 처럼 |
| `MSSQL_DATABASE` | `hanall_db` | 복원된 DB 이름 |
| `MSSQL_TRUSTED_CONNECTION` | `yes` | Windows 인증(집 PC에서 가장 간단) |
| `MSSQL_USER` / `MSSQL_PASSWORD` | (비움) | SQL 인증을 쓸 때만 채우고 `MSSQL_TRUSTED_CONNECTION=no` |
| `SUPABASE_URL` | `https://aohjesypdrwrvbtgixbx.supabase.co` | 그대로 |
| `SUPABASE_SERVICE_ROLE_KEY` | **service_role 키 전체** | 아래 설명 |
| `MIGRATE_COMPANY_CODE` | `01` | 원본 `company_tbl.company_code` |
| `BATCH_SIZE` | `500` | 200~1000. 메모리/응답 크기 문제 시 낮춤 |
| `SOURCE_TIMEZONE` | `Asia/Seoul` | 원본 datetime 해석 기준 |
| `MIGRATE_RESIDENT_ID` | `false` | 주민번호 이관 여부(민감) |

### service_role 키 복사 위치

1. <https://supabase.com/dashboard/project/aohjesypdrwrvbtgixbx> 접속
2. **Project Settings**(톱니) → **API Keys**
3. **service_role** 키를 복사
   - 예전 화면: `Legacy API keys` 탭의 `service_role` (JWT, `eyJ...`)
   - 새 화면: `Secret keys` 의 `sb_secret_...`
4. `.env` 의 `SUPABASE_SERVICE_ROLE_KEY=` 뒤에 붙여넣기 (따옴표 없이)

> ⚠️ `service_role` 키는 **RLS 를 우회하는 관리자 키**입니다. 앱 코드·GitHub·메신저에 절대 넣지 마세요.
> 이 스크립트는 이 키를 `.env` 에서만 읽고, 화면에 출력하지 않습니다.

---

## 3. `--dry-run` 으로 먼저 검증 (Supabase 에 아무것도 쓰지 않음)

```powershell
python migrate_mssql_to_supabase.py --dry-run --sample 2
```

하는 일:

- MS-SQL 접속 → 표별 원본 행 수 확인
- **모든 행을 실제로 변환**해 날짜·숫자·문자·배열·jsonb·FK 매핑을 검사
- Supabase 는 `select`(읽기)만 하며 `insert/update/delete` 를 하지 않음
- `--sample 2` 는 표마다 변환 결과 2건을 화면에 보여 줍니다(개인정보 포함 가능 → 캡처 주의)

마지막 요약에서 확인할 것:

| 항목 | 기대 |
| --- | --- |
| 원본 합계 | **485,484행** (이관 22개 표 + 병합 표의 원본 행) |
| 건너뜀 | 0 또는 소수. 사유가 `원본 마스터에 없는 코드` 면 진짜 고아 코드, `형식 오류` 면 날짜 깨짐 |
| 마스터 캐시 | 거래처 914 · 품목 8,378 (스키마만 넣은 상태면 0 — 정상) |

> dry-run 은 **원본 마스터(`cust_tbl`·`ITEM_INFO`)의 코드 존재 여부**로 FK 를 검증합니다.
> Supabase 에 마스터가 아직 없어도 `미이관(Supabase에 아직 없음)` 으로만 집계하고 행을 버리지 않으므로,
> 첫 실행 전에도 전체 행의 변환 가능 여부를 확인할 수 있습니다.

---

## 4. 실제 이관

```powershell
python migrate_mssql_to_supabase.py
```

실행 순서(외래키 의존 순서):

```
companies
  → company_settings (ACT_TIME·PUB_CONFIG·Margin·printer_man_title 병합)
  → common_codes (+KAGU)
  → customers → items
  → consumption_standards (PLAN_DTL·PLAN_DTL_SB)
  → yarn_transactions → yarn_balances → yarn_consumptions → yarn_losses
  → beam_transactions → beam_balances
  → weaving_logs → fabric_grades → fabric_outbound → fabric_balances
  → fabric_consumptions → fabric_losses → fabric_memos
  → monthly_settlements
  → sub_material_transactions → sub_material_balances
```

특징:

- **500건 배치** 전송, 진행률·속도 표시
- 일시 오류(429/5xx/네트워크)는 지수 backoff 로 4회 재시도
- 배치가 400 으로 실패하면 **반씩 쪼개 문제 행만 격리**하고, 나머지는 계속 넣습니다
- 실패 행은 `migration_errors.log` 에 JSON 으로 남고 전체는 멈추지 않습니다
- 이미 넣은 행은 `on_conflict` 로 갱신 → **재실행 안전**

예상 소요: 집 PC·네트워크에 따라 5~20분(48.5만 행).

### 특정 표만 / 일부만

```powershell
# 마스터만 먼저
python migrate_mssql_to_supabase.py --tables customers,items

# 원사 계열만 (원본 표 이름도 가능)
python migrate_mssql_to_supabase.py --tables IM_WNSA,IM_JAN,IM_SOYO_TBL,IM_LOSS

# 연결·변환만 빠르게 확인 (표마다 100건)
python migrate_mssql_to_supabase.py --tables yarn_transactions --limit 100
```

`--tables` 에 쓸 수 있는 이름: `companies`, `company_settings`,
`common_codes`, `customers`, `items`, `consumption_standards`,
`yarn_transactions`, `yarn_balances`, `yarn_consumptions`, `yarn_losses`,
`beam_transactions`, `beam_balances`, `weaving_logs`, `fabric_grades`,
`fabric_outbound`, `fabric_balances`, `fabric_consumptions`, `fabric_losses`,
`fabric_memos`, `monthly_settlements`, `sub_material_transactions`, `sub_material_balances`
(원본 이름 `cust_tbl`, `ITEM_INFO`, `IM_WNSA` … 도 인식)

### 앱 데모 샘플 정리 (`--clean-demo`)

앱의 **"샘플 26건 넣기"** 로 들어간 원사입고 26건과, 그 과정에서 자동 등록된 거래처·품목을 지웁니다.

```powershell
python migrate_mssql_to_supabase.py --clean-demo --dry-run   # 미리 보기
python migrate_mssql_to_supabase.py --clean-demo             # 실제 삭제 후 이관
```

- 원사입고: `slip_date 2025-08-01~07` 이면서 `seq_no` 가 **4자리**(0001)인 행만 삭제.
  원본 데이터는 6자리(`000001`)라 겹치지 않습니다.
- 거래처·품목: **원본 마스터에 없는 코드이면서 `created_by` 가 있는 행**(앱이 만든 행)만 삭제.
- 이미 실데이터를 넣은 뒤 이 옵션을 다시 쓰면, 그때 앱에서 직접 추가한 거래처·품목도 지워질 수 있습니다.
  최초 이관 때 한 번만 쓰세요.

---

## 5. 이관 결과 확인

### 5-1. 스크립트가 출력하는 표

```
테이블                              원본      변환      전송   건너뜀   실패   중복
yarn_transactions                 14,335    14,335    14,335      0      0      0
...
합계                             485,285   485,285   485,285      0      0      0
```

`전송` 이 `변환` 보다 적으면 `migration_errors.log` 를 확인하세요.

### 5-2. Supabase SQL Editor 에서 행 수 대조

```sql
select 'companies' t, count(*) from companies
union all select 'common_codes', count(*) from common_codes          -- 464 + KAGU 1 = 465 기대
union all select 'customers', count(*) from customers                -- 914
union all select 'items', count(*) from items                        -- 8,378
union all select 'consumption_standards', count(*) from consumption_standards  -- 6
union all select 'yarn_transactions', count(*) from yarn_transactions          -- 14,335
union all select 'yarn_balances', count(*) from yarn_balances                  -- 4,130
union all select 'yarn_consumptions', count(*) from yarn_consumptions          -- 164,968
union all select 'yarn_losses', count(*) from yarn_losses                      -- 12,387
union all select 'beam_transactions', count(*) from beam_transactions          -- 10,802
union all select 'beam_balances', count(*) from beam_balances                  -- 3
union all select 'weaving_logs', count(*) from weaving_logs                    -- 38,152
union all select 'fabric_grades', count(*) from fabric_grades                  -- 72,078
union all select 'fabric_outbound', count(*) from fabric_outbound              -- 22,721
union all select 'fabric_balances', count(*) from fabric_balances              -- 101,298 (+SJ_JAN 2)
union all select 'fabric_consumptions', count(*) from fabric_consumptions      -- 15,003
union all select 'fabric_losses', count(*) from fabric_losses                  -- 218
union all select 'fabric_memos', count(*) from fabric_memos                    -- 407 (222+185)
union all select 'monthly_settlements', count(*) from monthly_settlements      -- 12,751
union all select 'sub_material_transactions', count(*) from sub_material_transactions  -- 6,402
union all select 'sub_material_balances', count(*) from sub_material_balances  -- 54
order by 1;
```

`fabric_balances` 는 `IM_SJ_JAN` 101,298 + `SJ_JAN` 2 중 키가 겹치지 않는 만큼만 늘어납니다.

### 5-3. 값이 제대로 붙었는지 표본 확인

```sql
-- 원사입고 5건: 일자·거래처명·품명·수량
select t.slip_date, t.seq_no, c.name customer, i.name yarn, t.weight_kg
from yarn_transactions t
left join customers c on c.id = t.customer_id
left join items i on i.id = t.yarn_item_id
order by t.slip_date desc limit 5;

-- 생지 등급 배열이 6칸으로 들어갔는지
select slip_date, seq_no, lot_serial, grade_rolls, grade_qtys
from fabric_grades order by slip_date desc limit 3;

-- FK 가 NULL 인 비율(고아 코드가 많았는지)
select count(*) total,
       count(*) filter (where customer_id is null) no_customer,
       count(*) filter (where yarn_item_id is null) no_item
from yarn_transactions;
```

### 5-4. 앱에서 확인

<https://cikhan.github.io/hanol-erp-demo/> 에 로그인해 원사입고·빔입고·생산등록·생지출고·임직료 화면에서
최근 날짜 데이터가 보이는지 확인합니다.

---

## 6. 문제 해결

| 증상 | 원인 / 해결 |
| --- | --- |
| `pyodbc` 설치 실패 | Python 64비트 + ODBC 드라이버 64비트가 맞는지 확인. `python -m pip install --upgrade pip` 후 재시도 |
| `IM002 Data source name not found` | ODBC 드라이버 미설치. 1단계 다시 |
| `28000 Login failed` | Windows 인증이 아니거나 계정 권한 없음. `MSSQL_TRUSTED_CONNECTION=yes` 또는 SQL 계정 확인 |
| `Cannot open database "hanall_db"` | DB 이름 오타/복원 전. SSMS 에서 확인 |
| `SSL Provider ... certificate` | `MSSQL_DRIVER=ODBC Driver 17 for SQL Server` 로 변경 |
| `401 Invalid API key` | `SUPABASE_SERVICE_ROLE_KEY` 가 anon 키이거나 일부만 복사됨 |
| `404 relation ... does not exist` | `supabase-setup.sql` 미실행. SQL Editor 에서 먼저 실행 |
| `PGRST204 Could not find the '...' column` | 스키마 버전 불일치. 최신 `supabase-setup.sql` 재실행 |
| `23503 foreign key violation` | 마스터(`customers`/`items`)보다 전표를 먼저 넣은 경우. `--tables customers,items` 먼저 |
| `23505 duplicate key` | 같은 키가 원본에 중복. `migration_errors.log` 확인(대개 마지막 행만 반영하면 됨) |
| 한글 깨짐 | Windows 시스템 로캘이 한국어인지 확인. 필요하면 `chcp 65001` 후 실행 |
| 배치 400 반복 | `--batch-size 200` 으로 낮추고 `migration_errors.log` 의 `response` 확인 |
| 중간에 끊김 | 그냥 다시 실행. upsert 라 중복 없이 이어집니다(메모 표는 원본 구분별로 다시 넣음) |

---

## 7. 다시 실행 / 롤백

- **다시 실행**: 같은 명령을 그대로. 마스터는 코드 기준, 전표는 원본 키 기준으로 갱신됩니다.
- **특정 표만 다시**: `--tables fabric_grades,weaving_logs`
- **전체 비우기(주의)**: Supabase SQL Editor 에서 아래를 직접 실행해야 합니다. 스크립트는 전체 삭제 기능을 제공하지 않습니다.

```sql
-- 정말 필요할 때만. 앱에서 입력한 데이터도 함께 사라집니다.
truncate table
  public.sub_material_balances, public.sub_material_transactions,
  public.monthly_settlements, public.fabric_memos, public.fabric_losses,
  public.fabric_consumptions, public.fabric_balances, public.fabric_outbound,
  public.fabric_grades, public.weaving_logs, public.beam_balances,
  public.beam_transactions, public.yarn_losses, public.yarn_consumptions,
  public.yarn_balances, public.yarn_transactions, public.consumption_standards,
  public.items, public.customers, public.common_codes, public.company_settings
  restart identity;
```

---

## 8. 파일

| 파일 | 설명 |
| --- | --- |
| `migrate_mssql_to_supabase.py` | 이관 스크립트 본체 |
| `requirements.txt` | `pyodbc`, `requests`, `python-dotenv` |
| `.env.example` | 설정 템플릿(실제 키 없음) |
| `test_migration_transforms.py` | 변환 함수 단위 테스트 26개 |
| `test_migration_pipeline.py` | 배치·건너뜀·중복·정리 동작 테스트 4개 |

테스트 실행:

```powershell
python -m unittest discover -v
```
