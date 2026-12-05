# 한올텍스 임직관리 시스템 — 임직원사 입고 (Supabase 연동판)

기존 Windows용 임직관리 프로그램의 **`임직원사 입고 등록`** 화면을 브라우저·모바일에서 그대로 쓰도록 다시 만든 웹 앱입니다.
이제 **Supabase Auth 로그인 + 실제 PostgreSQL 저장·조회**로 동작합니다.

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

## 화면과 기능

| 영역 | 내용 |
| --- | --- |
| 로그인 | Supabase 이메일·비밀번호, 세션 유지(새로고침해도 로그인 유지), 로그아웃 |
| 요약 KPI | 조회 건수 · 총 BOX · 총 CON · 총 입고 수량(Kg) |
| 원사입고 등록 | 일자, 일련번호(자동 채번), 거래처, 실입고처, 원사LOT, 원사품명, TM, BOX, CON, 수량(Kg), 운임, 비고 |
| 원사입고 내역 | 기간·거래처·원사품명 검색, 합계 행, 행 클릭 → 수정, 삭제 |
| 기초코드 관리 | 거래처·원사품목 조회/추가/이름·사용여부 수정 (등록 폼의 자동완성과 즉시 연동) |
| CSV | 조회 결과를 UTF-8(BOM) CSV로 다운로드 |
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

- 목록은 최근 1,000건까지 읽고, 기간·거래처·품명 필터는 그 범위 안에서 처리합니다.
- 원사품목 자동완성은 이름순 상위 2,000건을 불러옵니다. 입력한 이름이 목록에 없으면 DB에서 정확히 다시 찾고, 없으면 새로 등록합니다.
- 인쇄(수불명세서·정산서)와 실데이터 이관(MS-SQL → Supabase)은 다음 단계입니다.
