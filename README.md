# 한올텍스 임직관리 시스템 — 원사입고 · 업체/품목 마스터 · 기초코드 (Supabase 연동판)

기존 Windows용 임직관리 프로그램의 **임직원사 입고 등록**과 **업체·품명(품목) 등록** 화면을 브라우저·모바일에서 그대로 쓰도록 다시 만든 웹 앱입니다.
Supabase Auth 로그인 + 실제 PostgreSQL 저장·조회로 동작하며, 2단계에서 **품목관리**와 **기초코드(공통코드)** 를, 3단계에서 **빔입고(경사빔 입출고)** 를, 4단계에서 **생산등록(생산일보: 생산 LOT·직조 상세)** 을, 5단계에서 **생지출고·수불/재고(생지 출고 전표·이월·생산·출고·재고 집계)** 를, 6단계에서 **임직료 집계·정산서(월 임가공료 정산과 청구서·정산서 인쇄)** 를 추가했습니다.

- 라이브: **https://cikhan.github.io/hanol-erp-demo/**
- 화면 미리보기(로그인 없이 UI만): https://cikhan.github.io/hanol-erp-demo/?preview=1
- Supabase 프로젝트: `https://aohjesypdrwrvbtgixbx.supabase.co`

## 처음 설정 (1회)

1. **스키마 만들기** — Supabase 대시보드 → SQL Editor 에서 [`supabase-setup.sql`](supabase-setup.sql) **전체를 붙여넣고 Run**.
   테이블 23개 + RLS 정책 + 트리거 + 회사(`한올텍스`) 시드 + 첫 계정 연결까지 한 번에 됩니다. 여러 번 실행해도 안전합니다.
2. **로그인 계정 만들기** — Authentication → Users → Add user → Create new user (**Auto Confirm User** 체크).
   이미 만든 계정이 있으면 SQL이 첫 계정을 자동으로 인증·연결합니다.
3. **로그인** — 위 계정으로 https://cikhan.github.io/hanol-erp-demo/ 에서 로그인.

> 로그인만 되고 화면이 "설정 필요"로 나오면, 그 화면이 **현재 계정 이메일이 들어간 1회용 SQL**을 만들어 줍니다. 복사해서 SQL Editor에서 실행하면 됩니다.

## 실데이터 이관 (MS-SQL → Supabase)

집 PC의 MS-SQL `hanall_db` 실데이터(약 48.5만 행)를 옮기는 스크립트는 [`scripts/`](scripts/) 에 있습니다.
`--dry-run` 검증 → 실제 이관 → 행 수 대조까지 순서대로 안내합니다.

- 안내서: [`scripts/README_MIGRATE.md`](scripts/README_MIGRATE.md)
- 스크립트: [`scripts/migrate_mssql_to_supabase.py`](scripts/migrate_mssql_to_supabase.py)

## 화면과 기능

| 영역 | 내용 |
| --- | --- |
| 로그인 | Supabase 이메일·비밀번호, 세션 유지(새로고침해도 로그인 유지), 로그아웃 |
| 상단 메뉴 | 원사입고 · **빔입고** · **생산등록** · **생지출고** · **임직료** · 업체관리 · **품목관리** · **기초코드** |
| 요약 KPI | 조회 건수 · 총 BOX · 총 CON · 총 입고 수량(Kg) |
| 원사입고 등록 | 일자, 일련번호(자동 채번), 거래처, 실입고처, 원사LOT, 원사품명, TM, BOX, CON, 수량(Kg), 운임, 비고 |
| 원사입고 내역 | 기간·거래처·원사품명 검색, 합계 행, 행 클릭 → 수정, 삭제 |
| **업체관리** | `customers` 전체 컬럼(코드·업체명·약칭·거래처구분·사업자번호·대표자·업태·종목·전화·팩스·휴대폰·이메일·담당자·우편번호/주소 2종·여신일수·세율·사용여부·비고·원본 옵션) 조회·등록·수정·삭제. 통합검색(코드·업체명·약칭·사업자번호·전화·담당자 등), 구분/사용여부 필터, 컬럼 정렬, 페이지 이동, CSV 내보내기. 전표에서 참조 중이면 삭제 대신 사용중지로 안내 |
| **품목관리** | `items` 전체 컬럼(품목코드·구품번·품목명·정식품명·품목구분·중분류·원사중분류·품목유형·공급처·단위/단위코드/단가단위·통당단가·단가·원사단가·SIZING료·통/고리·데니어·밀도·제직폭 2종·JUNG·사용여부·비고·원본 옵션) 조회·등록·수정·삭제. 통합검색·구분/사용여부 필터·컬럼 정렬·페이지(20/50/100)·CSV 내보내기. 전표·소요량에서 참조 중이면 삭제 대신 사용중지로 안내 |
| **기초코드** | `common_codes` 코드그룹별 목록·검색, 코드 등록·수정·사용중지·삭제, 그룹명 수정, 기본 코드 채우기(품목구분·원사종류·원사구분·단위·등급 17건). 등록된 코드는 업체관리의 거래처구분과 품목관리의 품목구분·단위 선택지·라벨에 그대로 연결 |
| **빔입고** | `beam_transactions` 전체 컬럼(전표일자·전표번호·빔번호·구분·거래처/입고처/점입가공처·원사/생지 품목·연도(T/M)·본수·수량/단위·단가·세액·빔중량·LOT·D/F·소요구분/타입·부자재·예정일·GU/재입·비고·메모) 조회·등록·수정·삭제. 기간·구분·거래처·통합검색(빔번호·전표·LOT·D/F·거래처명·품명·메모) 필터, 컬럼 정렬, 페이지(20/50/100), KPI(건수·총 본수·총 중량·합계 세액), CSV(UTF-8 BOM). 같은 일자+빔번호는 등록 전에 확인해 한국어로 안내하고, 삭제 전 같은 LOT의 직조·생지·수불 기록 참조를 확인해 있으면 삭제 대신 안내 |
| **생산등록** | 두 탭으로 나뉩니다. ① **생산 LOT**(`fabric_grades`) — 일자·전표번호(자동 채번)·LOT 순번·LOT NO·거래처·생지품목·소요타입·등급별(MA·A·B·C·자치·D) 척수·수량·T단가·밀도·총금액·작업수량·SJUNT·비고. ② **직조 상세**(`weaving_logs`) — 전표번호·구분·LOT·LOT차수·등급·직기·일련번호·척수·수량·Q1~Q10. 통합검색·기간·거래처·품목·등급 필터, 컬럼 정렬, 페이지(20/50/100), KPI(건수·총 척수·총 수량·금액 또는 전표 수)와 등급별 집계, CSV(UTF-8 BOM). 생산 LOT 상세에는 같은 LOT의 직조 상세가 함께 보이고, 삭제 시 같은 LOT의 출고·수불 참조를 먼저 확인해 있으면 삭제 대신 안내하며, 직조 상세가 있으면 함께 삭제할지 확인합니다 |
| **생지출고·수불** | 두 탭으로 나뉩니다. ① **생지출고**(`fabric_outbound`) — 일자·전표번호(자동 채번)·거래처/출고처/예정출고처·생지품목·주문번호·비고/메모를 전표 단위로 묶고, LOT NO·등급·척수·수량을 여러 줄로 등록합니다. LOT·등급을 고르면 생산(`fabric_grades`) − 기출고(`fabric_outbound`) **잔량**을 줄마다 계산해 표시하고, 잔량을 넘으면 저장 전에 경고합니다. ② **수불·재고** — ㉠ 수불 집계: 기간·품목·등급 기준으로 LOT·등급별 **이월(`fabric_balances` 최근 스냅샷) + 생산 − 출고 − 로스(`fabric_losses`) = 재고**를 계산해 조회(컬럼 정렬·페이징·등급별 재고 요약·KPI·CSV). ㉡ 이월계상 원장: `fabric_balances`를 기간·품목·등급·검색으로 조회(등급별 척수·수량, KPI, CSV, 조회 전용). 통합검색·기간·거래처/품목/등급 필터, 컬럼 정렬, 페이징(20/50/100), 삭제 전 이월계상 참조 확인, 모바일 카드 UI 지원 |
| **임직료·정산서** | 두 탭으로 나뉩니다. ① **임직료 집계**(`monthly_settlements`) — 정산일·일련번호(YYMM-0001 자동 채번, 중복 확인)·거래처·생지품목·단가·수량·공급가액·부가세·총금액·밀도(MIL)·정산기간·계산서번호 2종·발행일·구분(JKEY)·임시값·비고/메모 전체 컬럼 조회·등록·수정·삭제. 거래처와 정산기간을 고르면 해당 기간 `fabric_outbound` 생지 출고를 조회해 **참고 전표 수·수량·척수·단가 적용 참고 금액**을 보여 주고, [출고 수량 채우기]·[금액 계산]을 누를 때만 수량·금액·부가세(10%)를 채웁니다(자동 저장 없음). 통합검색(일련번호·계산서번호·거래처명·품명·비고)·기간·거래처·품목·구분 필터, 컬럼 정렬, 페이징(20/50/100), KPI(건수·총 수량·공급가액·부가세·총금액), CSV(UTF-8 BOM), 모바일 카드 UI. ② **정산서·인쇄** — 거래처와 기간을 정하면 임직료 집계를 품명별로 합산한 **청구서(표지)** 와 **[임수탁 정산서](내역)** 를 만들고, 청구 내역·소요자재 정산 내역(`fabric_consumptions` 경사/위사)·원단 출고 내역(`fabric_outbound`)을 함께 실어 `@media print`(A4)로 인쇄·PDF 저장합니다 |
| 원사품목 자동완성 | 원사입고 등록의 품명 자동완성은 `items` 마스터를 그대로 사용(목록에 없으면 저장 시 자동 등록) |
| CSV | 원사입고 조회 결과 · 업체 목록 · 품목 목록 · 임직료 집계를 UTF-8(BOM) CSV로 다운로드 |
| 샘플 | 원본 화면(2025-08) 26건을 DB에 넣기(중복은 건너뜀) |

### 권한 (`user_profiles.role`)

| role | 권한 |
| --- | --- |
| `owner` / `admin` | 등록 · 수정 · 삭제 · 조회 |
| `manager` / `staff` | 등록 · 수정 · 조회 (삭제 불가) |
| `viewer` | 조회 전용 |

## DB 매핑

- 원본 MS-SQL 162개 테이블 → 23개 테이블 설계: [`db-mapping.md`](db-mapping.md)
- 스키마 전문(주석 포함): [`supabase-schema.sql`](supabase-schema.sql) / 주석 제거본: [`supabase-schema-clean.sql`](supabase-schema-clean.sql)
- **실행용**: [`supabase-setup.sql`](supabase-setup.sql) — 주석 제거본에 `current_company_id()` 보강(프로필 기반 fallback), 회사 시드, 첫 계정 자동 연결 트리거를 더한 파일

이 화면이 쓰는 테이블:

| 화면 필드 | 테이블.컬럼 |
| --- | --- |
| 일자 | `yarn_transactions.slip_date` |
| 일련번호 | `yarn_transactions.seq_no` (일자별 자동 채번, 화면 표시 `YYMM-0001`) |
| 거래처 / 실입고처 | `yarn_transactions.customer_id` / `receipt_customer_id` → `customers` |
| 원사품명 | `yarn_transactions.yarn_item_id` → `items` |
| BOX / CON / 수량 | `box_qty` / `cone_qty` / `weight_kg` |
| 운임 | `slip_no` (원본 `IM_WNSA.ILNO`, 운임 전표번호) |
| 비고 | `note` |

### 빔입고 화면 → 테이블 매핑

| 화면 필드 | 테이블.컬럼 | 원본 |
| --- | --- | --- |
| 일자 | `beam_transactions.slip_date` | `DAT` |
| 전표번호 | `slip_no` | `ILNO` |
| 빔번호 | `beam_no` | `BIMNO` |
| 구분 | `gubun` | `GUBN` |
| 거래처 / 입고처 / 점입가공처 | `customer_id` / `receipt_customer_id` / `scheduled_customer_id` → `customers` | `CHCUST_CODE` / `IPCUST_CODE` / `SCHCUST_CODE` |
| 원사품명 / 생지품명 | `yarn_item_id` / `product_item_id` → `items` | `YPUM_CODE` / `IPUM_CODE` |
| 연도(T/M) / 본수 | `tm` / `bon` | `TM` / `BON` |
| 수량 / 단위 / 빔중량 | `qty` / `unit` / `beam_weight` | `QTY` / `UNIT` / `BIM_WGHT` |
| 단가 / 세액 | `unit_price` / `tax` | `UNT` / `TAX` |
| LOT NO / D/F NO | `lot_no` / `df_no` | `LOT` / `DFNO` |
| 소요구분 / 소요타입 | `consumption_gubun` / `consumption_type` | `SOYO_GUBN` / `SOYO_TYPE` |
| 부자재 수량 / 비고 | `sub_material_qty` / `sub_material_note` | `BOO_QTY` / `BOO_ETC` |
| 예정일 / 예정 일련번호 | `schedule_date` / `schedule_seq_no` | `S_DAT` / `S_SEQN_NUMB` |
| GU / 재입 / 비고 / 메모 | `gu` / `jaip` / `note` / `memo` | `GU` / `JAIP` / `ETC` / `MEMO` |

### 생산등록 화면 → 테이블 매핑

| 화면 | 필드 | 테이블.컬럼 | 원본 |
| --- | --- | --- | --- |
| 생산 LOT | 일자 / 전표번호 / LOT 순번 | `fabric_grades.slip_date` / `seq_no` / `lot_serial` | `DAT` / `SEQN_NUMB` / `LOTNO` |
| 생산 LOT | LOT NO / 거래처 / 생지품목 | `lot_no` / `customer_id` / `product_item_id` | `LOT` / `CUST_CODE` / `IPUM_CODE` |
| 생산 LOT | 소요타입 | `consumption_type` | `SOYO_TYPE` |
| 생산 LOT | 등급별 척수·수량 | `grade_rolls[]` / `grade_qtys[]` (차례대로 MA·A·B·C·자치·D) | `ROLL1~6` / `QTY1~6` |
| 생산 LOT | T단가 / 밀도 / 총금액 / 작업수량 / SJUNT / 비고 | `unit_price` / `density` / `total_amount` / `work_qty` / `sjunt` / `note` | `UNT` / `MIL` / `TUNT` / `WORK_MQTY` / `SJUNT` / `ETC` |
| 직조 상세 | 구분 / 전표번호 / 일련번호 | `weaving_logs.gubun` / `slip_no` / `seq_no` | `GUBN` / `ILNO` / `SEQN_NUMB` |
| 직조 상세 | LOT NO / LOT차수 / 등급 / 직기 | `lot_no` / `lot_ct` / `grade` / `jingu` | `LOT` / `LOTCT` / `GRADE` / `JNGU` |
| 직조 상세 | 척수 / 수량 | `rolls` / `qty` | `ROLL` / `QTY` |
| 직조 상세 | 상세 수량 Q1~Q10 | `detail_qty[]` (index 1 = Q1) | `Q1~Q10` |

### 생지출고·수불 화면 → 테이블 매핑

| 화면 | 필드 | 테이블.컬럼 | 원본 |
| --- | --- | --- | --- |
| 생지출고 | 일자 / 전표번호 | `fabric_outbound.outbound_date` / `slip_no` | `DAT` / `ILNO` |
| 생지출고 | 거래처 / 출고처 / 예정출고처 | `customer_id` / `outbound_customer_id` / `scheduled_customer_id` → `customers` | `CUST_CODE` / `CHCUST_CODE` / `SCHCUST_CODE` |
| 생지출고 | 생지품목 | `product_item_id` → `items` | `IPUM_CODE` |
| 생지출고 | LOT NO / 등급 | `lot_no` / `grade` | `LOT` / `GRADE` |
| 생지출고 | 척수 / 수량 | `rolls` / `qty` | `ROLL` / `QTY` |
| 생지출고 | 주문번호 / 비고 / 메모 | `order_no` / `note` / `memo` | `ordno` / `ETC` / `MEMO` |
| 수불 집계 | 이월 | `fabric_balances.grade_rolls/grade_qtys` (기간 시작일 이전 최근 `balance_date` 스냅샷) | `IM_SJ_JAN` `ROLL1~6` / `QTY1~6` |
| 수불 집계 | 생산 | `fabric_grades.grade_rolls/grade_qtys` (기간 내 `slip_date`) | `IM_SJ_GRADE` |
| 수불 집계 | 출고 | `fabric_outbound.rolls/qty` (기간 내 `outbound_date`, 등급별) | `IM_SJ_CHUL` |
| 수불 집계 | 로스 | `fabric_losses.grade_rolls/grade_qtys` (기간 내 `slip_date`) | `IM_SJ_LOSS` |
| 수불 집계 | 재고 | 계산값 (이월 + 생산 − 출고 − 로스) | 생지수불명세서 재고 |
| 이월계상 원장 | 일자 / 순번 / LOT / 가구 | `fabric_balances.balance_date` / `seq_no` / `lot_no` / `kagu_code` | `DAT` / `SEQN_NUMB` / `LOT` / `KAGU_CODE` |

## 로컬 실행

```bash
python3 -m http.server 8000
# http://localhost:8000
```

## 배포

GitHub Pages가 `gh-pages` 브랜치를 소스로 빌드합니다.

```bash
git push origin main
git push -f origin main:gh-pages
```

## 한계

- 거래처구분(`customers.partner_class`)과 품목구분·단위(`items.category`, `items.unit`)는 기초코드(`common_codes`)의 그룹 값과 연결되어 있습니다. 그룹에 코드를 등록하면 해당 화면의 선택지와 라벨에 바로 나타납니다.
- `items` 테이블에는 비고 컬럼이 없어 **비고는 `options` jsonb의 `MEMO` 키**에 저장합니다. 나머지 원본 옵션(JEGU·ITEM_IMAG·UNITDAN·UNITTAX 등)은 키/값으로 직접 편집합니다.
- 품목 목록의 품목구분 선택지는 기초코드 '품목구분' 그룹 + 현재 조회된 데이터의 구분값을 합쳐서 보여 줍니다. 데이터 전체를 한 번에 집계하지는 않습니다(최대 1,000행 기준).
- 원사입고 목록은 최근 1,000건까지 읽고, 기간·거래처·품명 필터는 그 범위 안에서 처리합니다. 업체관리·품목관리는 검색·정렬·페이지를 DB에서 처리하며, CSV는 최대 1,000행까지 내려받습니다.
- 거래처구분(`customers.partner_class`)의 원본 `cust_tbl.class` 값 정의는 아직 확정되지 않았습니다. 기초코드 '거래처구분' 그룹에 실제 의미를 등록하면 화면 라벨이 `1 · 매입처`처럼 표시됩니다.
- 원본 옵션(`options` jsonb)의 키와 원본 화면 항목 대응표는 아직 확정하지 않았습니다.
- 원본 빔입고 화면의 **소요원사 자동계산**(NET중량·연사LOSS·정경LOSS·총소요량)과 **세액 자동계산**은 수식이 확정되지 않았습니다. `beam_transactions`에 계산 결과를 담는 컬럼이 없어, 3단계에서는 계산하지 않고 단가·세액·중량을 직접 입력·저장합니다. 확정되면 4단계(생산등록 `weaving_logs`)나 별도 소요 테이블에서 다룹니다.
- 빔입고 삭제 전 참조 확인은 `weaving_logs`·`fabric_grades`·`fabric_outbound`·`beam_balances`의 **같은 LOT NO** 기록을 기준으로 합니다(빔 PK를 직접 참조하는 FK는 스키마에 없음).
- 빔입고 목록도 검색·정렬·페이지를 DB에서 처리하며, CSV는 최대 1만 행, KPI 합계는 최대 2만 행까지 집계합니다.
- 5단계 생지출고의 **잔량**은 요청대로 `생산(fabric_grades) − 기출고(fabric_outbound)` 로 계산합니다. 월말 이월계상(`fabric_balances`)은 잔량에 넣지 않았습니다(이월은 수불 집계에서만 반영).
- `fabric_outbound`에는 **단가·금액 컬럼이 없어** 출고 단가·금액은 저장하지 않습니다. 상세 화면에서 같은 LOT의 생산 LOT(`fabric_grades.unit_price`) T단가로 계산한 **참고 금액**만 보여 줍니다.
- 수불 집계의 **이월**은 기간 시작일 이전의 가장 최근 `fabric_balances` 스냅샷 한 번을 씁니다. 월중 이월계상이 여러 번 있으면 마지막 스냅샷만 반영합니다.
- 수불 집계는 `fabric_balances`·`fabric_grades`·`fabric_outbound`·`fabric_losses`를 각각 최대 2만 건까지 읽어 앱에서 LOT·등급별로 합산하며, 표시는 최대 5,000행입니다. 데이터가 커지면 DB 집계 함수(RPC)로 옮겨야 합니다.
- 이월계상 원장(`fabric_balances`)은 월말 스냅샷이라 이 화면에서는 **조회 전용**입니다(등록·수정·삭제는 이월계상 생성 단계에서 다룹니다).
- 출고 전표 삭제 전에는 같은 LOT의 `fabric_balances` 참조를 확인해, 이월계상이 남아 있으면 삭제 대신 안내합니다.
- `fabric_outbound.grade`는 기초코드 '등급' 그룹(MA·A·B·C·자치·D)과 연결해 라벨을 표시합니다. 그룹에 없는 등급 값도 저장·조회는 그대로 됩니다(수불 집계에서는 등급별 재고 요약에서 빠짐).
- 인쇄는 6단계에서 **임직료 정산서(청구서 표지 + 임수탁 정산서 내역)** 를 브라우저 인쇄(`window.print()`, `@media print`)로 구현했습니다. 수불명세서·원사수불 등 나머지 원본 출력물과 실데이터 이관(MS-SQL → Supabase)은 다음 단계입니다.
- `monthly_settlements`는 원본 `IT_TOT`/`IM_TOT` 화면의 **마스터(일자·거래처·일련번호·총금액·부가세·구분)** 와 **상세(품명·수량·단가·공급가액)** 를 한 테이블로 합친 구조라, 한 정산서의 여러 품목은 **일련번호가 다른 행**으로 저장됩니다. 정산서에서는 거래처·기간으로 행을 모아 품명별로 합산합니다(같은 품명에 단가가 여러 개면 단가 열을 `복수`로 표시).
- 정산서 금액은 **저장된 값 그대로** 씁니다. 단가×수량·부가세 10% 계산은 화면의 [금액 계산] 버튼을 눌렀을 때만 입력칸을 채우고, 저장 전 확인을 거칩니다(자동 계산·자동 저장 없음).
- `fabric_outbound`에는 단가·금액이 없어 **출고 연계 참고 금액**은 정산 전표에 입력한 단가 × 해당 기간(같은 품목) 출고 수량으로 계산한 참고값입니다.
- 소요자재 정산 내역은 `fabric_consumptions`(고객·품목 기준 소요량)를 그대로 보여 줍니다. 실제 생산 실적(`weaving_logs`·`fabric_grades`)으로 계산한 소요량과는 다를 수 있습니다.
- 회사 정보(주소·사업자번호·은행·계좌)는 `companies`에 저장된 값을 쓰고, 비어 있는 항목은 청구서 표지에서 생략합니다.
- 원본 `IM_TOT.MIL`은 정산서 '밀도' 열 값으로 보고 `cost_amount`에 저장합니다(원본 의미 확인 전까지 화면 라벨은 `밀도 (MIL)`).
- 4단계 생산등록의 **LOTCT(로트 차수)·JNGU(직기)·Q1~Q10(상세 수량)·SOYO_TYPE** 의미는 아직 확정되지 않아, 화면은 원본 컬럼명을 힌트로 보여 주고 입력값을 그대로 저장·조회만 합니다(임의 계산 없음).
- 생산 LOT의 **총금액**도 확정 전이라 자동 저장하지 않습니다. 합계수량×T단가×밀도는 참고값으로만 표시합니다.
- `weaving_logs`에는 일자 컬럼이 없어 직조 상세 탭은 기간 필터 없이 전표번호·LOT·등급·직기로 조회합니다. 생산 LOT 탭의 등급 필터는 등급 배열(`grade_rolls`/`grade_qtys`)을 앱에서 확인하므로 최대 2만 건까지만 적용됩니다.
