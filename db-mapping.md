# 한올텍스 ERP — DB 매핑표 (MS-SQL → Supabase/PostgreSQL)

> 원본: `attachments/2026-12-03/결과-ce78d77bce8d484083b8ceba173672d6.csv` (UTF-8-SIG, 2,893행 = 테이블·컬럼 단위)
> 산출물: **`db-mapping.md`**(이 문서) · **`supabase-schema.sql`**(실행 가능한 DDL 23개 테이블)
> 분석일: 2026-12-03

---

## 1. 한눈에 보기

```
전체 162개 테이블 · 2,893개 컬럼 · 총 814,437행
├─ 0건(미사용)      119개  ← 무역(TRD)·염색가공(KAKG)·설비 등 다른 업종 모듈 껍데기
└─ 사용 중           43개
   ├─ 이관(Migrate)  22개  485,285행  → 22개 테이블로 그대로 옮김
   ├─ 병합(Merge)    10개      248행  → 다른 테이블 컬럼/jsonb로 합침
   └─ 제외(Exclude)  11개  328,904행  → 이관하지 않음
```

- **실제 장부를 들고 있는 핵심 업무 테이블은 16개**(475,524행)입니다. 나머지는 마스터(거래처·품목·코드·회사)와 설정입니다.
- 가장 큰 두 테이블(`WORK_USER_LOG` 285,746행, `post_tbl` 43,018행)은 **의미상 이관 대상이 아니라서** 제외하면, 실제로 옮길 데이터는 **48만 5천 행**입니다.
- 새 스키마는 **23개 테이블**입니다 — 이관 22개 + 병합 전용 `company_settings` 1개.

| 구분 | 테이블 수 | 행 수 |
| --- | ---: | ---: |
| 이관(Migrate) | 22 | 485,285 |
| 병합(Merge) | 10 | 248 |
| 제외(Exclude) | 11 | 328,904 |
| **합계** | **43** | **814,437** |

---

## 2. 원본 DB 성격 (왜 119개가 비어 있나)

원본은 한올텍스 전용으로 만든 DB가 아니라 **보강시스템의 통합 ERP 프레임워크**입니다. 한 DB에 무역(`TRD_ORD*`, `OFFER*`), 염색가공(`KAKG_*`, `KAKONG_*`), 가구(`KAGU`), 인사·급여(`PAYMENT*`), 설비(`MACH_*`) 모듈 테이블이 다 들어 있고, 한올텍스는 그중 **직조(원사 → 빔 → 생지 → 임직료 정산)** 모듈만 씁니다. 0건 테이블 119개가 그것입니다.

메뉴 화면 이름과 테이블의 대응은 다음과 같습니다.

| 화면 | 주 테이블 |
| --- | --- |
| 원사입고등록 / 원사수불명세서 | `IM_WNSA`, `IM_JAN` |
| 빔입고등록 / 빔수불명세서 | `BIM_IPCH`, `BIM_JAN` |
| 부자재입출고등록 / 부자재 재고 | `BOO_TBL`, `BOO_JAN` |
| 생산등록(자직) | `JAJIK_TBL_DTL`, `IM_SJ_GRADE` |
| 소요량등록 | `IM_SJ_SOYO`, `IM_SOYO_TBL`, `PLAN_DTL` |
| 출고등록 / 생지수불명세서 | `IM_SJ_CHUL`, `IM_SJ_JAN` |
| 생지로스등록 / 원사로스등록 | `IM_SJ_LOSS`, `IM_LOSS` |
| 임직료집계등록 / 정산서 | `IM_TOT` |
| 거래처등록 / 품목등록 | `cust_tbl`, `ITEM_INFO` |

---

## 3. 새 이름 규칙

사용자 결정에 따라 **`TB_` 접두어 없이, 요즘 추세인 복수형 snake_case**로 갑니다.

| 원본 | 신규 | 규칙 |
| --- | --- | --- |
| `IM_WNSA` | `yarn_transactions` | 원사(yarn) 입출고 = transaction(전표) |
| `IM_JAN` | `yarn_balances` | 잔량·수불장 = balance |
| `IM_SOYO_TBL` | `yarn_consumptions` | 소요 = consumption |
| `IM_LOSS` | `yarn_losses` | 로스 = loss |
| `BIM_IPCH` | `beam_transactions` | 빔(경사빔) 입출고 |
| `BOO_TBL` | `sub_material_transactions` | 부자재 |
| `JAJIK_TBL_DTL` | `weaving_logs` | 자직 생산일보 = log |
| `IM_SJ_CHUL` | `fabric_outbound` | 생지 출고 |
| `IM_SJ_GRADE` | `fabric_grades` | 생지 등급별 출수 |
| `IM_SJ_JAN` | `fabric_balances` | 생지 수불·재고 |
| `IM_SJ_SOYO` | `fabric_consumptions` | 생지별 원사 소요 |
| `IM_TOT` | `monthly_settlements` | 임직료(가공비) 정산 |
| `cust_tbl` | `customers` | |
| `ITEM_INFO` | `items` | |
| `COMMON_TBL` | `common_codes` | |
| `company_tbl` | `companies` | |

- 테이블은 복수형, 컬럼은 단수(`created_at`, `slip_date`).
- 날짜 컬럼은 `_date`, 금액은 `_amount`, 수량은 `_qty`, 코드는 `code`, 원본 약어(`SIPCUST_CODE`)는 의미 있는 이름(`receipt_customer_id`)으로.
- **원본 이름은 버리지 않습니다.** `supabase-schema.sql`의 모든 컬럼 주석에 원본 컬럼명을 달아 두었으니, 원본 화면과 대조할 때 그 주석을 보면 됩니다.

---

## 4. 컬럼·타입 변환 규칙

| 원본 타입/패턴 | 예시 | 신규 | 변환 방법 |
| --- | --- | --- | --- |
| `varchar(8)` 날짜 (`DAT`, `SDAT`, `EDAT`, `S_DAT`, `MNO_DAT`, `SJ_ETC.DAT`) | `'20250806'` | `date` (`slip_date`, `start_date`, `end_date`, `schedule_date`) | `to_date(nullif(v,''), 'YYYYMMDD')` |
| `datetime` (`INPT_DATE`, `UPDT_DATE`) | | `created_at`, `updated_at` `timestamptz` | 값 그대로 + 기본값 `now()` |
| `varchar(10)` (`WORK_USER`) | `'1001'` | `created_by uuid` → `user_profiles.id` | `User_Tbl.EmplCode` 로 직원 매핑, 미매칭은 NULL |
| `money`, `decimal(9)` (금액) | `3,248,952` | `numeric(14,2)` | `_amount` |
| `decimal(9)` (수량·중량) | `22.100` | `numeric(14,3)` | `_qty`, `weight_kg` |
| `int` (BOX, ROLL, QTY) | `29` | `integer` | |
| `char(1)`/`varchar(1)` 코드 | `'1'`, `'Y'` | `text` | 값 정의가 확인된 것만 `check` 제약 (지금은 미확정이라 생략) |
| `varchar(n)` | | `text` | 길이 제한은 앱 검증으로. 원본 길이는 문서·주석에 남김 |
| `image` (`Sign_Image`, `stempInfo`) | 도장·서명 이미지 | `text` (Storage 경로) | 파일로 추출 → Supabase Storage 업로드 후 경로 저장 |
| 반복 슬롯 `ROLL1~6`, `QTY1~6`, `Q1~Q10`, `LOSS1~10` | | `integer[]`, `numeric[]` | 배열 index 1 = 원본 1번 (아래 부록 A) |
| `jumin_no` (주민번호) | | `text` + 암호화 | 평문 저장 금지. Supabase Vault(pgsodium) 권장 |

**멀티테넌시를 위한 고정 컬럼** — 모든 업무 테이블에 다음 4개가 반드시 있습니다.

| 컬럼 | 타입 | 설명 |
| --- | --- | --- |
| `id` | `uuid primary key default gen_random_uuid()` | 행 식별자 |
| `company_id` | `uuid not null references companies(id)` | 회사(테넌트) |
| `created_at` | `timestamptz not null default now()` | 생성일 (`INPT_DATE`) |
| `updated_at` | `timestamptz not null default now()` | 수정일 (`UPDT_DATE`, 트리거로 자동 갱신) |

---

## 5. 43개 테이블 1:1 매핑표

처리 구분 — **Migrate**: 그대로 이관 · **Merge**: 다른 테이블로 합침 · **Exclude**: 이관 안 함

### 5-1. 플랫폼 · 마스터

| 원본 | 의미 | 행수 | 신규 테이블 | 처리 | 비고 |
| --- | --- | ---: | --- | --- | --- |
| `company_tbl` | 회사 정보 | 1 | `companies` | Migrate | 사업자번호·대표자·은행·도장 |
| `User_Tbl` | 임직원(로그인) | 1 | `user_profiles` | Migrate | `auth.users` 와 1:1, 평문 비밀번호는 이관 안 함 |
| `USER_MENU` | 사용자별 메뉴 권한 | 43 | `user_profiles.menu_permissions` | Merge | 저장/삭제/조회 권한 → jsonb |
| `PRGM_USER` | 사용자별 프로그램 권한 | 5 | `user_profiles.menu_permissions` | Merge | `USER_MENU` 와 같은 개념의 중복 테이블 |
| `ACT_TIME` | 교대·작업시간 설정 | 1 | `company_settings.shift_times` | Merge | 오전/오후/야간 시작·종료 |
| `PUB_CONFIG` | 인쇄·표시 옵션 33개 | 1 | `company_settings.display_options` | Merge | 1자 플래그 묶음 |
| `Margin` | 보고서별 인쇄 여백 | 3 | `company_settings.print_margins` | Merge | 파일별 상/하/좌/우 |
| `printer_man_title` | 인쇄 서명자 | 4 | `company_settings.print_signatures` | Merge | 담당/대리/부장/대표 |
| `COMMON_TBL` | 공통코드 | 464 | `common_codes` | Migrate | 코드그룹 + 코드 + 이름 |
| `KAGU` | 가구(보관구역) 코드 | 1 | `common_codes` (group `KAGU`) | Merge | 의미 확인 필요 — 6-4 참고 |
| `cust_tbl` | 거래처 | 914 | `customers` | Migrate | 옵션 플래그 23개는 `options jsonb` |
| `ITEM_INFO` | 품목(원사/생지/원단/부자재) | 8,378 | `items` | Migrate | `ITEM_GU` 로 대분류 |
| `PLAN_DTL` | 소요량 설계 기준 | 3 | `consumption_standards` | Migrate | 폭·밀도·LOSS1~10 → 소요량 |
| `PLAN_DTL_SB` | 소요량 설계(별도판) | 3 | `consumption_standards` (`source='PLAN_DTL_SB'`) | Merge | 컬럼 구성이 `PLAN_DTL` 과 동일 |

### 5-2. 원사 · 빔 · 부자재

| 원본 | 의미 | 행수 | 신규 테이블 | 처리 | 비고 |
| --- | --- | ---: | --- | --- | --- |
| `IM_WNSA` | 원사 입출고 | 14,335 | `yarn_transactions` | Migrate | 원사입고등록 화면의 주 테이블 |
| `IM_JAN` | 원사 수불·잔량 | 4,130 | `yarn_balances` | Migrate | 원사수불명세서(재고) |
| `IM_SOYO_TBL` | 원사 소요 | 164,968 | `yarn_consumptions` | Migrate | 전체 2위. 기간(시작~종료) 소요 |
| `IM_LOSS` | 원사 로스 | 12,387 | `yarn_losses` | Migrate | 원사로스등록 |
| `BIM_IPCH` | 빔 입출고 | 10,802 | `beam_transactions` | Migrate | 빔번호·T/M·본수·중량 |
| `BIM_JAN` | 빔 잔량 | 3 | `beam_balances` | Migrate | 빔수불명세서(재고) |
| `BOO_TBL` | 부자재 입출고 | 6,402 | `sub_material_transactions` | Migrate | |
| `BOO_JAN` | 부자재 재고 | 54 | `sub_material_balances` | Migrate | |

### 5-3. 생지(직조) · 정산

| 원본 | 의미 | 행수 | 신규 테이블 | 처리 | 비고 |
| --- | --- | ---: | --- | --- | --- |
| `JAJIK_TBL_DTL` | 자직 생산일보 | 38,152 | `weaving_logs` | Migrate | 로트별 등급·척수·수량 |
| `IM_SJ_CHUL` | 생지 출고 | 22,721 | `fabric_outbound` | Migrate | 출고등록 |
| `IM_SJ_GRADE` | 생지 등급별 출수 | 72,078 | `fabric_grades` | Migrate | 등급 6종(MA/A/B/C/자치/D) × 척수·수량 |
| `IM_SJ_JAN` | 생지 수불·재고 | 101,298 | `fabric_balances` | Migrate | 전체 3위. 생지수불명세서 |
| `SJ_JAN` | 생지 재고(구버전) | 2 | `fabric_balances` | Merge | 2건뿐. `KAGU_CODE` 컬럼만 흡수 |
| `IM_SJ_SOYO` | 생지별 원사 소요 | 15,003 | `fabric_consumptions` | Migrate | 생산등록 상단 소요량 그리드 |
| `IM_SJ_MEMO` | 생지 메모(품목·본수별) | 222 | `fabric_memos` | Migrate | `source='IM_SJ_MEMO'` |
| `SJ_ETC` | 생지 메모(일자별) | 185 | `fabric_memos` | Merge | `source='SJ_ETC'`, 원본 키가 다름 |
| `IM_SJ_LOSS` | 생지 로스 | 218 | `fabric_losses` | Migrate | 생지로스등록 |
| `IM_TOT` | 임직료(가공비) 정산 | 12,751 | `monthly_settlements` | Migrate | 임직료집계등록·정산서 |

### 5-4. 이관 제외

| 원본 | 의미 | 행수 | 처리 | 이유 / 대체 |
| --- | --- | ---: | --- | --- |
| `post_tbl` | 옛 우편번호 마스터 | 43,018 | Exclude | 카카오/도로명주소 API로 대체 |
| `WORK_USER_LOG` | 프로그램 접속 로그 | 285,746 | Exclude | Supabase 감사로그·로그인 이력으로 대체 |
| `tmpBill` | 인쇄용 임시 명세서 | 58 | Exclude | 인쇄 시점에 다시 생성 |
| `tmpTotBill` | 인쇄용 임시 합계 | 4 | Exclude | 위와 동일 |
| `IMSI_WNSA` | 원사입고 인쇄 대기(도장 이미지) | 2 | Exclude | 인쇄 버퍼 |
| `IMSI_BIM_IPCH` | 빔입고 인쇄 대기 | 2 | Exclude | 인쇄 버퍼 |
| `IMSI_ILNO` | 출고 인쇄 대기 | 18 | Exclude | 인쇄 버퍼 |
| `KADONG_DAY` | 가동일보(설비 2대) | 5 | Exclude | 5건뿐, 설비 로그는 새로 설계 |
| `ORDR_TOTL` | 주문·매출 집계(구) | 1 | Exclude | 1건, 과거 집계용 |
| `SJPM_TOT` | 생지 판매 집계(구) | 2 | Exclude | 2건, 미사용 |
| `PRGM_GRUP` | 프로그램(메뉴) 정의 | 48 | Exclude | 새 앱 내비게이션은 코드로 정의 |

> 판단 근거를 남겨 둡니다: 제외한 11개는 ① 재생성 가능한 인쇄 버퍼 5개(tmpBill·tmpTotBill·IMSI 3개), ② 다른 서비스로 대체되는 마스터·로그 2개, ③ 1~5건짜리 구버전·집계 테이블 3개, ④ 앱 코드로 대체되는 메뉴 정의 1개입니다. **업무 데이터가 담긴 장부는 하나도 버리지 않았습니다.**

---

## 6. 병합(Merge) 상세

### 6-1. 설정 4개 → `company_settings` 1행
`ACT_TIME`(작업시간), `PUB_CONFIG`(인쇄·표시 옵션 33개), `Margin`(여백), `printer_man_title`(서명자)은 모두 **회사당 1건**짜리 설정입니다. 테이블 4개를 유지할 이유가 없어 `company_settings` 한 행의 jsonb 컬럼으로 모았습니다. 원본 컬럼명은 각 컬럼 주석에 전부 적어 두었습니다.

### 6-2. 권한 2개 → `user_profiles.menu_permissions`
`USER_MENU`(43건)와 `PRGM_USER`(5건)는 같은 개념(사용자 × 메뉴)을 두 번 만든 테이블입니다. 새 앱은 역할(`role`) 기반으로 가고, 예외 권한만 jsonb로 남깁니다.

```json
{ "JAJIK_TBL_DTL": { "save": true, "delete": false, "find": true } }
```

### 6-3. 메모 2개 → `fabric_memos`
| 원본 | 키 | 신규 컬럼 |
| --- | --- | --- |
| `IM_SJ_MEMO` (222) | `GUBN + CUST_CODE + ITEM_CODE + TM + BON` | `source='IM_SJ_MEMO'`, `gubun`, `tm`, `bon` |
| `SJ_ETC` (185) | `CUST_CODE + IPUM_CODE + DAT` | `source='SJ_ETC'`, `memo_date` |

키가 서로 달라서 **부분 유니크 인덱스 2개**로 각각의 원본 키를 그대로 보존했습니다.
```sql
-- IM_SJ_MEMO 원본 키
unique (company_id, gubun, customer_id, product_item_id, tm, bon) where source='IM_SJ_MEMO'
-- SJ_ETC 원본 키
unique (company_id, customer_id, product_item_id, memo_date)      where source='SJ_ETC'
```

### 6-4. `KAGU` → `common_codes`
`KAGU`는 1건뿐이고 `KAGU_CODE`(6자)·`KAGU_NAME`·`Kagu_Gu` 만 있습니다. 별도 테이블을 만들지 않고 `common_codes` 의 코드그룹 `KAGU` 로 넣습니다(`code`, `name`, `extra.gu`).

> ⚠️ `KAGU`(가구)는 **의미가 확실하지 않습니다**. `SJ_JAN`(생지 재고)과 `ORDR_TOTL`(주문)에서 `KAGU_CODE` 로 참조되므로 "생지 보관 구역/치공구"로 추정했지만, 현장에 확인이 필요합니다(11장).

### 6-5. `SJ_JAN`(2건) → `fabric_balances`
`IM_SJ_JAN` 과 컬럼이 거의 같고 `KAGU_CODE` 만 추가로 있습니다. 2건만 있는 구버전이라 `fabric_balances.kagu_code` 로 흡수했습니다.

---

## 7. 멀티테넌시 · 보안 (RLS)

### 7-1. 구조
- 한올텍스 1호점만 쓰더라도 **처음부터 `company_id` 를 넣고 1개 회사로 시작**합니다. 나중에 고객사가 늘면 같은 DB에 회사만 추가하면 되고, 보안이 민감한 업체만 DB를 따로 띄우면 됩니다.
- 모든 업무 테이블의 유니크 키는 `company_id` 로 시작합니다 — 회사가 달라도 같은 전표번호를 쓸 수 있습니다.
  - `(company_id, code)` — 거래처·품목·공통코드
  - `(company_id, slip_date, seq_no)` — 원사·소요·로스·정산 등 전표형
  - `(company_id, slip_no, lot_no, grade)` — 생지 출고
  - `(company_id, slip_date, seq_no, lot_serial)` — 생지 등급
  - `(company_id, gubun, balance_date, seq_no)` — 수불·잔량형
- 원본의 실제 키 컬럼을 확인해 **테이블마다 다른 키**를 썼습니다. 예를 들어 `IM_SJ_GRADE` 는 `DAT+SEQN_NUMB+LOTNO` 3개가 NOT NULL 이라 `lot_serial` 을 키에 포함했습니다. 일괄로 `(company_id, slip_date, seq_no)` 만 걸면 데이터가 충돌합니다.

### 7-2. RLS 정책
```sql
-- JWT의 company_id 클레임을 uuid로
create function public.current_company_id() returns uuid
  language sql stable
as $$
  select coalesce(nullif(auth.jwt() ->> 'company_id',''),
                  nullif(auth.jwt() -> 'app_metadata' ->> 'company_id',''))::uuid;
$$;

-- 테이블마다 같은 템플릿
alter table public.customers enable row level security;
create policy customers_tenant on public.customers
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());
```

- `companies` 는 자기 회사 행만, `user_profiles` 는 같은 회사 동료 조회 + 본인 행만 수정.
- `anon`(비로그인)은 정책을 만들지 않아 **아무 행도 못 봅니다**. `service_role`(서버)만 RLS를 우회합니다.

### 7-3. 클레임 심는 법 (Supabase)
Authentication → Hooks → **Custom Access Token** 에서:
```sql
select jsonb_set(claims, '{company_id}', to_jsonb(u.company_id))
from public.user_profiles u
where u.id = (claims->>'sub')::uuid;
```

### 7-4. 남은 구멍 하나 (알고 두실 것)
`company_id` 는 RLS로 **읽기·쓰기 범위**를 막지만, FK 자체는 uuid 전역이라 **다른 회사 행의 id를 참조하는 값**은 이론상 들어갈 수 있습니다. 필요해지면 `(company_id, id)` 복합 유니크 + 복합 FK로 강화하면 됩니다(한올텍스 1개사 운영 중에는 영향 없음).

---

## 8. 이관 절차와 검증 쿼리

### 8-1. 순서
1. `supabase-schema.sql` 실행 (테이블 23개 + RLS + 권한)
2. `companies` ← `company_tbl` (1행)
3. Supabase Auth 에 임직원 계정 생성 → `user_profiles` ← `User_Tbl` (`EmplCode` 로 매핑)
4. `common_codes` ← `COMMON_TBL` + `KAGU`, `customers` ← `cust_tbl`, `items` ← `ITEM_INFO`
5. `consumption_standards` ← `PLAN_DTL` + `PLAN_DTL_SB`
6. 장부: 원사 → 빔 → 부자재 → 직조 → 생지 → 정산 순서
7. 이관 후 `reset` 없이 행 수 대조

### 8-2. 이관 전 확인 (원본에서)
```sql
-- ① 키 중복: 있으면 유니크 제약에 걸린다
select dat, seqn_numb, count(*) from IM_WNSA group by 1,2 having count(*) > 1;
select dat, seqn_numb, lotno from IM_SJ_GRADE group by 1,2,3 having count(*) > 1;
select ilno, lot, grade from IM_SJ_CHUL group by 1,2,3 having count(*) > 1;

-- ② 날짜 형식이 깨진 행
select dat from IM_WNSA where dat is not null and dat not like '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]';

-- ③ 마스터에 없는 코드(고아 코드) — FK 위반이 된다
select distinct s.cust_code from IM_WNSA s
 left join cust_tbl c on c.cust_id = s.cust_code where c.cust_id is null;
select distinct i.ypum_code from IM_WNSA i
 left join ITEM_INFO t on t.item_code = i.ypum_code where t.item_code is null;

-- ④ NOT NULL 이 깨진 값 (빈 문자열 '' 주의)
select count(*) from IM_WNSA where qty is null;
```

### 8-3. 이관 후 확인 (Supabase)
```sql
select 'yarn_transactions' t, count(*) from yarn_transactions   -- 14,335 기대
union all select 'yarn_consumptions', count(*) from yarn_consumptions  -- 164,968
union all select 'fabric_balances', count(*) from fabric_balances      -- 101,298
union all select 'fabric_grades', count(*) from fabric_grades          -- 72,078
union all select 'weaving_logs', count(*) from weaving_logs            -- 38,152
union all select 'monthly_settlements', count(*) from monthly_settlements  -- 12,751
union all select 'customers', count(*) from customers                  -- 914
union all select 'items', count(*) from items                          -- 8,378
order by 1;
```

---

## 9. 부록 A — 반복 슬롯(배열) 매핑

원본은 한 행에 등급/구간을 6~10개씩 펼쳐 놓았습니다(`ROLL1..6`, `Q1..10`, `LOSS1..10`). 컬럼을 60개 만드는 대신 배열로 옮겼고, **배열 index 1 = 원본 1번**입니다(0이 아님).

| 신규 컬럼 | 원본 | 의미 | 길이 |
| --- | --- | --- | --- |
| `fabric_grades.grade_rolls` | `ROLL1~ROLL6` | 등급별 척수 | 6 (1=MA, 2=A, 3=B, 4=C, 5=자치, 6=D) |
| `fabric_grades.grade_qtys` | `QTY1~QTY6` | 등급별 수량 | 6 (같은 순서) |
| `fabric_balances.grade_rolls` / `grade_qtys` | `ROLL1~6` / `QTY1~6` | 생지 재고의 등급별 척수·수량 | 6 |
| `fabric_losses.grade_rolls` / `grade_qtys` | `ROLL1~6` / `QTY1~6` | 로스 등급별 | 6 |
| `weaving_logs.detail_qty` | `Q1~Q10` | 생산 세부 수량 (**의미 확인 필요**) | 10 |
| `consumption_standards.loss_rates` | `LOSS1~LOSS10` | 설계 LOSS율 | 10 |

등급 순서(MA·A·B·C·자치·D)는 「임직생산 등록」 화면의 등급 그리드에서 확인한 것입니다. 등급 코드가 `COMMON_TBL` 에 있다면 조회 시 코드그룹으로 이름을 붙이면 됩니다.

---

## 10. 부록 B — 0건 테이블 119개

이관하지 않습니다. 필요해지면 원본 백업에서 해당 테이블만 꺼내 쓰면 됩니다.

```
BADN_TBL, BIM_JAJIK, BIM_LOSS, BIM_SOYO, BIMNO_TBL, BOO_BIMNO, BT_DTL, BT_REMARK, BT_TBL,
Car_Request, CLAM_JUNS, CLASS_ACT, CRED_JAN, CRED_TBL, CRED2_TBL, DAIL_WORK, DG_RATE,
DOWN_SCHD, DRYPEACH_TBL, dtproperties, EndDat, ETC_AMT, HIGCH_JAN, HIGCH_TBL, HSNO_TBL,
HSNO2_TBL, IG_ETC, IGCH_JAN, IGCH_TBL, IM_BOO_TBL, IMJIK_GRADE, IMJIK_TBL, IMJIK_TBL_COLOR,
IMJIK_TOT, IMSI_YPUM, ING, ITEM_0609, ITEM_IMGE, item_syg, JAJIK_GRADE, JAJIK_GRADE_BAD,
JAJIK_TBL, KADONG_ETC, KAKG_JAN, KAKG_LOSS, KAKG_TBL, KAKONG_INOUT, KAKONG_TBL, KAKONG_TOT,
MACH_CODE, MACH_STAT, MEMO, NEGO_JAN, OC_CHDT, OC_CHMT, OFFER_OUT, OFFER_TBL, OFFER2_OUT,
OFFER2_TBL, ORDR_DATE, PAYMENT, PAYMENT_JAN, PLAN_DTL_OLD, PLAN_ETC, PLAN_JOJIK, PLAN_JOPHO,
PLAN_TBL, PLAN_TBL_OLD, PLAN_WON, PRGM_GRUP_, PRGM_GRUP_Bef091113, PROC_CUST, PROC_CUST_QTY,
RATE_TBL, REED_TBL, SIZ_TBL, SJ_IPCH, SJ_IPCH_COL, SJ_JAN_ETC, SJ_LOSS, SJ_NEGO, SJ_SOYO,
SJGM_DO, SJGM_DO_COLOR, SJGM_TOT, SJPM_CLAM, SJPM_DATE, SJPM_JUNS, SJPM_ORD, SJPM_ORD_UNT,
SOYO_TBL, STOP_TABL, tmpHStock, TONG_UNT, TRD_CLAM, TRD_ETC, TRD_JANT, TRD_NEGO, TRD_ORD,
TRD_ORD_ADMISSION, TRD_ORD_ETC, TRD_ORD_MEMO, TRD_ORD_NO, TRD_ORD_RATE, TRD_ORD_WON,
TRD_ORDC, TRD_ORDNO, TRD_ORDTAG, UNT, USER_MENU_, USER_MENU_Bef091113, WEAV_MEMO, WEAV_UNIT,
YLOT_TBL, YPUM_INOUT, YPUM_INOUT_DTL, YPUM_JAN, YPUM_TOT, YPUM_WH_INOUT
```

---

## 11. 확인이 필요한 것 (원본 의미 미확인)

스키마는 **데이터를 잃지 않는 쪽**으로 잡았습니다. 아래는 컬럼명만으로 의미가 확정되지 않아 원본 컬럼명을 그대로 살린 것들입니다. 현장(또는 원본 화면) 확인 후 이름만 바꾸면 되고, 데이터 이관에는 영향이 없습니다.

| 원본 | 신규 컬럼 | 현재 표기 | 확인 방법 |
| --- | --- | --- | --- |
| `KAGU`, `KAGU_CODE` | `common_codes` 그룹 `KAGU`, `fabric_balances.kagu_code` | 가구(보관구역) 추정 | 생지 재고 화면에서 가구 열 확인 |
| `JNGU` | `weaving_logs.jingu` | 직구분/직기 코드 추정 | 생산등록 화면 우측 상단 |
| `LOTCT` | `weaving_logs.lot_ct` | 로트 차수 추정 | 생지수불명세서 LOT 옆 숫자 |
| `Q1~Q10` | `weaving_logs.detail_qty[]` | 생산 세부 수량 추정 | 일보/생산등록 출력물 |
| `SJUNT` | `fabric_grades.sjunt` | 생지 정산금액 추정 | 정산서 계산식 |
| `MIL`, `HAP`, `UNT` | `fabric_grades.density`, `fabric_consumptions.hap/density/unit_qty` | 밀도·합·단가 추정 | 소요량등록 화면 컬럼 |
| `denier`(`DEN`) | `fabric_consumptions.denier` | 연축 추정 | 원사 스펙 |
| `IM_WNSA` 입/출고 구분 | `yarn_transactions.direction` | 원본에 구분 컬럼 없음(전량 `in`) | 출고 전표가 이 테이블에 있는지 |
| `BON` | `bon` | 본수(묶음 수) | 빔입고 일보 "본수" 열 |
| `class`(거래처) | `customers.partner_class` | 구분 코드 값 정의 | `COMMON_TBL` 코드그룹 |
| `TM` | `tm` | 연도(연수/T·M) — 화면마다 표기 다름 | 원사 스펙 |
| `PASS_WORD`, `CmdPass` | (이관 안 함) | 평문 비밀번호 | Supabase Auth 재설정 |
| `jumin_no` | `companies.resident_id` | 주민번호(민감) | 암호화 저장 |

---

## 12. 파일

| 파일 | 내용 |
| --- | --- |
| `hanol-erp-demo/supabase-schema.sql` | 테이블 23개 + 인덱스 36 + RLS 25정책 + 트리거 23. 컬럼마다 원본명 주석 |
| `hanol-erp-demo/db-mapping.md` | 이 문서 (매핑표·변환규칙·이관절차) |
| `hanol-erp-demo/supabase-setup.sql` | 실행용 통합본(스키마 + RLS + 회사 시드 + 첫 계정 자동 연결). 여러 번 실행해도 안전 |
| `hanol-erp-demo/index.html` | 원사입고 웹 앱 — Supabase Auth 로그인 + `yarn_transactions` 실 DB 저장·조회 |

> `supabase-schema.sql`은 PostgreSQL 파서로 전체 문장 구문 검증과, FK·유니크·인덱스·정책 참조 검사를 마쳤습니다. 실제 Supabase 프로젝트에 적용한 것은 아닙니다(다음 단계).
