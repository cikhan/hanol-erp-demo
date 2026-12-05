-- ===========================================================================
--  한올텍스 ERP — Supabase(PostgreSQL) 스키마
--  원본: MS-SQL 「임직관리 프로그램」 (보강시스템/한올텍스, textile weaving ERP)
--  162개 테이블 중 실제 사용 중인 43개를 분석해 핵심 23개 테이블로 재구성
--
--  실행 위치 : Supabase 대시보드 → SQL Editor (새 프로젝트에서 1회)
--             auth 스키마와 auth.jwt() 를 사용하므로 Supabase 전용입니다.
--  선행 조건 : 없음 (테이블 생성 + RLS + 권한까지 이 파일 하나로 끝)
--  동반 문서 : hanol-erp-demo/db-mapping.md (원본 ↔ 신규 1:1 매핑표)
--
--  설계 원칙
--   1) 테이블명은 복수형 snake_case, `TB_` 접두어 없음
--      (예: 원사입출고 IM_WNSA → yarn_transactions)
--   2) 모든 업무 테이블은 id(uuid PK) + company_id(테넌트) + created_at/updated_at
--   3) 회사 구분이 필요한 유니크 키는 반드시 company_id 를 선두에 둔다
--   4) RLS(Row Level Security)로 회사 단위 격리를 DB에서 강제한다
--   5) 원본 컬럼은 이름을 바꾸되 의미를 잃지 않는다 — 각 컬럼 주석에 원본명 표기
--   6) 날짜는 varchar(YYYYMMDD) → date, 금액/수량은 money/decimal → numeric
--   7) 반복 슬롯(ROLL1~6, Q1~Q10, LOSS1~10)은 배열 컬럼으로 (순서 = 원본 번호)
--
--  공통 컬럼 규칙 (모든 원본 테이블에 공통으로 있던 컬럼)
--    · WORK_USER  → created_by  (uuid, user_profiles.id)
--    · INPT_DATE  → created_at  (timestamptz)
--    · UPDT_DATE  → updated_at  (timestamptz)
--    · WORK_USER_LOG 의 접속 로그는 이관하지 않는다 (Supabase 감사로그로 대체)
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 0. 확장
-- ---------------------------------------------------------------------------
create extension if not exists pgcrypto;   -- gen_random_uuid()


-- ---------------------------------------------------------------------------
-- 0-1. 공통 헬퍼 함수
-- ---------------------------------------------------------------------------

-- updated_at 자동 갱신 (모든 테이블의 BEFORE UPDATE 트리거에서 사용)
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

comment on function public.set_updated_at() is 'updated_at 자동 갱신 트리거 함수';

-- 현재 요청의 테넌트(회사) id.
--   Supabase Auth 커스텀 클레임(company_id)에서 읽는다.
--   · 커스텀 액세스 토큰 훅으로 최상위 클레임에 넣은 경우  : jwt ->> 'company_id'
--   · app_metadata 로 넣은 경우                            : jwt -> 'app_metadata' ->> 'company_id'
--   둘 다 지원하며, 없으면 NULL → 어떤 행도 조회되지 않는다(기본 거부).
create or replace function public.current_company_id()
returns uuid
language sql
stable
set search_path = ''
as $$
  select coalesce(
           nullif(auth.jwt() ->> 'company_id', ''),
           nullif(auth.jwt() -> 'app_metadata' ->> 'company_id', '')
         )::uuid;
$$;

comment on function public.current_company_id() is
  'JWT의 company_id 클레임을 uuid로 반환. RLS 테넌트 격리 기준값';


-- ===========================================================================
-- 1. 플랫폼 · 마스터
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 1-1. companies — 회사(테넌트)                    ← company_tbl (1건)
-- ---------------------------------------------------------------------------
create table public.companies (
  id                        uuid primary key default gen_random_uuid(),
  code                      text not null unique,          -- company_code (2자리)
  name                      text not null,                 -- company_name
  business_id               text,                          -- business_id 사업자등록번호
  representative_name       text,                          -- master_name 대표자
  resident_id               text,                          -- jumin_no (민감정보 — 암호화/마스킹 필수)
  business_category         text,                          -- status  업태
  business_category_detail  text,                          -- status2 업태(보조)
  business_item             text,                          -- item    종목
  company_type              text,                          -- type    회사 구분(1자)
  phone                     text,                          -- office_phone
  fax                       text,                          -- office_fax
  postal_code               text,                          -- post_serial (int → text, 앞자리 0 보존)
  address                   text,                          -- addr
  tax_office_code           text,                          -- tax_office_code
  tax_office_name           text,                          -- tax_office_name
  tax_manager               text,                          -- tax_man 세무 담당
  signature_image_path      text,                          -- Sign_Image(image) → Storage 경로로 대체
  bank_name                 text,                          -- BANK
  bank_account_number       text,                          -- BANK_ACC
  bank_account_holder       text,                          -- BANK_NO (예금주로 추정)
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now()
);

comment on table public.companies is
  '회사(테넌트) 마스터 — 원본 company_tbl (1건). 계정·인쇄·세금계산서 기본정보';
comment on column public.companies.code is '원본 company_code. 테넌트 식별용 회사코드(2자리)';

create index companies_name_idx on public.companies (name);


-- ---------------------------------------------------------------------------
-- 1-2. user_profiles — 임직원(앱 사용자)           ← User_Tbl (1건) + USER_MENU·PRGM_USER 병합
-- ---------------------------------------------------------------------------
create table public.user_profiles (
  id                uuid primary key references auth.users (id) on delete cascade,
  company_id        uuid not null references public.companies (id) on delete cascade,
  employee_code     text,                                    -- EmplCode 사번
  name              text not null,                           -- EMPLNAME
  department_code   text,                                    -- PART_CODE 부서코드
  phone             text,                                    -- MB_PHONE
  email             text,                                    -- EMAIL
  initials          text,                                    -- INITIAL (서명/이니셜)
  role              text not null default 'staff'
                    check (role in ('owner', 'admin', 'manager', 'staff', 'viewer')),
  is_active         boolean not null default true,           -- ADMISSION 재직 여부
  left_on           date,                                    -- OUTDAT 퇴사일
  menu_permissions  jsonb not null default '{}'::jsonb,      -- USER_MENU + PRGM_USER (메뉴별 저장/삭제/조회 권한)
  legacy_meta       jsonb not null default '{}'::jsonb,      -- View_Unt, CmdType, InsUp, Area_Gubn, UNT_UP, PAYMASTER
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  constraint user_profiles_company_employee_key unique (company_id, employee_code)
);

comment on table public.user_profiles is
  '임직원/앱 사용자 — 원본 User_Tbl(1건) + USER_MENU(43건)·PRGM_USER(5건)의 메뉴권한을 병합';
comment on column public.user_profiles.id is
  'auth.users.id 와 동일. Supabase Auth 가입 후 프로필 행을 연결한다';
comment on column public.user_profiles.menu_permissions is
  '남은 USER_MENU 병합: EMPL_CODE별 PRGM_IDNT, MENU_CSS1, MENU_CSS2, MENU_CSS3, PRNT_NODE, FORM_NAME, FORM_LAVL,
   IMAG_INDX, SAVE_AUTH, DEL_AUTH, FIND_AUTH + PRGM_USER(USER_IDNT, PRGM_IDNT, MENU_CSS1, PRNT_NODE,
   FORM_NAME, FORM_LAVL, IMAG_INDX)';
comment on column public.user_profiles.legacy_meta is
  'User_Tbl 잔여: CmdPass(이관 제외), COMPANY_CODE, View_Unt, CmdType, InsUp, Area_Gubn, UNT_UP, PAYMASTER — 기존 평문 비밀번호는 Supabase Auth 비밀번호 재설정으로 대체';

create index user_profiles_company_idx on public.user_profiles (company_id);


-- ---------------------------------------------------------------------------
-- 1-3. company_settings — 회사별 환경설정
--        ← ACT_TIME(1) + Margin(3) + PUB_CONFIG(1) + printer_man_title(4) 병합
-- ---------------------------------------------------------------------------
create table public.company_settings (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null unique references public.companies (id) on delete cascade,
  shift_times       jsonb not null default '{}'::jsonb,      -- ACT_TIME: AM_T1/AM_T2/AM_ACT, PM_*, NT_*
  print_margins     jsonb not null default '{}'::jsonb,      -- Margin: 보고서별 상/하/좌/우 여백
  print_signatures  jsonb not null default '[]'::jsonb,      -- printer_man_title: 담당/대리/부장/대표 서명
  display_options   jsonb not null default '{}'::jsonb,      -- PUB_CONFIG: 인쇄·표시 옵션 30여 개
  currency          text not null default 'KRW',
  fiscal_month      smallint not null default 1 check (fiscal_month between 1 and 12),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null
);

comment on table public.company_settings is
  '회사별 환경설정 1행 — 원본 ACT_TIME(1)·Margin(3)·PUB_CONFIG(1)·printer_man_title(4) 병합(회사당 1건)';
comment on column public.company_settings.shift_times is
  'ACT_TIME 병합: AM_T1, AM_T2, AM_ACT, PM_T1, PM_T2, PM_ACT, NT_T1, NT_T2, NT_ACT (분 단위)';
comment on column public.company_settings.print_margins is
  'Margin 병합: FileName, UserGu, UserName, TopMargin, LeftMargin, BottomMargin, RightMargin';
comment on column public.company_settings.print_signatures is
  'printer_man_title 병합: company_code, gu, class, man — 인쇄 서명 입력값';
comment on column public.company_settings.display_options is
  'PUB_CONFIG 병합: PRT_PATH, TRD_JSNO, TRD_JSNOS, IWGU, ICOLORGU, CCOLORGU, SUBUL_GUBUN, YPUM_GUBUN,
   LOSS_GUBUN, TONG_GUBUN, BUSINESS_GUBUN, ORDER_GUBUN, ORDER_SORT, SORT_GU, SOYO_GUBUN, SOYO_GUBUN1,
   SOYO_GUBUN2, GRADE_GUBUN, IGSOYO_GUBUN, PROC_CUST1, PROC_CUST2, CUST_COUNT, ORDNO_TAG, YMKEY, WIGU,
   RNDKEY, ZERO_UNTWAY, PERIOD, JEGOC, PRTFORM_SHOW, PRTCODE_SHOW, KADONG_GUBUN (키는 원본 소문자)';
comment on column public.company_settings.fiscal_month is 'PUB_CONFIG.PERIOD / YMKEY 기산월';


-- ---------------------------------------------------------------------------
-- 1-4. common_codes — 공통코드                     ← COMMON_TBL (464건) + KAGU(1건) 병합
-- ---------------------------------------------------------------------------
create table public.common_codes (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete cascade,
  group_code  text not null,                                 -- WORK_CODE
  group_name  text,                                          -- WORK_NAME
  code        text not null,                                 -- CODE_VALU
  name        text,                                          -- CODE_NAME
  sort_order  integer not null default 0,                    -- SMLL_SQEN
  grade       integer,                                       -- GRAD_GUBN
  is_active   boolean not null default true,
  extra       jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  created_by  uuid references public.user_profiles (id) on delete set null,
  constraint common_codes_unique_key unique (company_id, group_code, code)
);

comment on table public.common_codes is
  '공통코드 — 원본 COMMON_TBL(464건). KAGU(가구, 1건)는 group_code=''KAGU'' 로 병합';
comment on column public.common_codes.group_code is '원본 WORK_CODE. 예: 등급, 구분, 소요구분 등 코드 그룹';
comment on column public.common_codes.extra is
  'KAGU 병합분: {"gu": Kagu_Gu} — code=KAGU_CODE(6자), name=KAGU_NAME. 원본 SQEN_NUMB 는 이관하지 않음(자연키 사용)';

create index common_codes_group_idx on public.common_codes (company_id, group_code, sort_order);


-- ---------------------------------------------------------------------------
-- 1-5. customers — 거래처                          ← cust_tbl (914건)
-- ---------------------------------------------------------------------------
create table public.customers (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  code                text not null,                         -- cust_id (4자리)
  name                text not null,                         -- full_name
  short_name          text,                                  -- short_name
  partner_class       text,                                  -- class 거래처 구분
  representative_name text,                                  -- master_name
  business_id         text,                                  -- business_id
  business_category   text,                                  -- status 업태
  business_item       text,                                  -- item   종목
  phone               text,                                  -- office_phone
  fax                 text,                                  -- office_fax
  mobile              text,                                  -- Mobile_Phone
  email               text,                                  -- EMail
  contact_name        text,                                  -- charger 담당자
  note                text,                                  -- rem 비고
  postal_code         text,                                  -- post_serial
  address             text,                                  -- addr
  postal_code2        text,                                  -- post_serial2
  address2            text,                                  -- addr2
  payment_term_days   integer,                               -- NEGO_DAY 여신(결제) 일수
  tax_rate            numeric(5, 2),                         -- TAX
  is_active           boolean not null default true,         -- 원본에 사용여부 컬럼 없음(기본 true)
  options             jsonb not null default '{}'::jsonb,    -- SOGU, TQTYWAY, UNTWAY, RNDKEY, WIGU, YMKEY, JAIP,
                                                             -- GERLIST, HOGI, WHOUSE, DGU1, DGU2, DGU3, DGU4, DGU5, DGU6,
                                                             -- DGU7, DGU8, BIMGU, DYEGU, INGGU, CHUNGGU, CHUNGGU1 등
                                                             -- 계산·표시 옵션
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid references public.user_profiles (id) on delete set null,
  constraint customers_unique_key unique (company_id, code)
);

comment on table public.customers is
  '거래처 마스터 — 원본 cust_tbl (914건). 매입처·매출처·실입고처를 모두 포함';
comment on column public.customers.options is
  '원본의 1자 옵션 플래그(SOGU·WIGU·DGU1~8 등)를 jsonb 로 묶음. 의미는 db-mapping.md 참고';
comment on column public.customers.partner_class is
  '원본 class — 거래처 구분 코드(1자). 값 정의는 COMMON_TBL 코드그룹 확인 필요';
comment on column public.customers.note is '원본 rem — 거래처 비고(30자)';
-- 원본 PASS_WORD(평문 허용 비밀번호)는 보안상 이관하지 않는다. 거래처 포털이 필요하면 Supabase Auth 초대로 대체.

create index customers_name_idx on public.customers (company_id, name);
create index customers_class_idx on public.customers (company_id, partner_class);


-- ---------------------------------------------------------------------------
-- 1-6. items — 품목(원사·생지·원단·부자재)         ← ITEM_INFO (8,378건)
-- ---------------------------------------------------------------------------
create table public.items (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete cascade,
  code               text not null,                          -- ITEM_CODE (7자리)
  legacy_code        text,                                   -- ITEMNO (구 코드/바코드)
  name               text not null,                          -- ITEM_NAME
  full_name          text,                                   -- ITEM_FULLNAME
  category           text,                                   -- ITEM_GU 대분류(원사/생지/원단/부자재)
  sub_category       text,                                   -- ITEM_MID_GU
  material_category  text,                                   -- WONJ_MID_GU
  item_type          text,                                   -- ITEM_TYPE
  supplier_id        uuid references public.customers (id) on delete set null,  -- CUST_CODE (거래처별 품목)
  unit               text,                                   -- UNIT
  unit_code          text,                                   -- UNIT_CODE
  cost_unit          text,                                   -- COST_UNIT
  unit_price         numeric(14, 2),                         -- UNIT_COST
  price              numeric(14, 2),                         -- UNT
  cost               numeric(14, 2),                         -- WON_UNT
  denier             text,                                   -- ITEM_DEN
  density            numeric(10, 3),                         -- RATE (밀도)
  size_unit          numeric(10, 3),                         -- SIZ_UNT
  weight_unit        numeric(10, 3),                         -- GORI_UNT
  spec_width1        integer,                                -- OFFR_SPC1 (제직폭)
  spec_width2        integer,                                -- OFFR_SPC2 (제직폭)
  jung               integer,                                -- JUNG
  is_active          boolean not null default true,          -- DELGU(사용여부) 반영
  options            jsonb not null default '{}'::jsonb,     -- JEGU, ITEM_IMAG, UNITDAN, UNITTAX
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  created_by         uuid references public.user_profiles (id) on delete set null,
  constraint items_unique_key unique (company_id, code)
);

comment on table public.items is
  '품목 마스터 — 원본 ITEM_INFO (8,378건). 원사/생지/원단/부자재를 한 테이블에서 category 로 구분';
comment on column public.items.category is
  '원본 ITEM_GU (2자) — 대분류. 원사·생지·원단·부자재 구분값';

create index items_category_idx on public.items (company_id, category);
create index items_name_idx on public.items (company_id, name);
create index items_supplier_idx on public.items (company_id, supplier_id);


-- ---------------------------------------------------------------------------
-- 1-7. consumption_standards — 소요량 산출 기준    ← PLAN_DTL(3) + PLAN_DTL_SB(3) 병합
-- ---------------------------------------------------------------------------
create table public.consumption_standards (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  source            text not null default 'PLAN_DTL'
                    check (source in ('PLAN_DTL', 'PLAN_DTL_SB')),
  customer_id       uuid not null references public.customers (id) on delete cascade,
  product_item_id   uuid not null references public.items (id) on delete cascade,   -- IPUM_CODE (생지 품명)
  consumption_type  integer not null,                        -- SOYO_TYPE 1=경사, 2=위사
  gubun             text,                                    -- GUBN 설계 구분
  seq_no            text not null,                           -- SEQN_NUMB
  yarn_item_id      uuid references public.items (id) on delete set null,           -- YPUM_CODE (원사 품명)
  tm                integer,                                 -- TM 연도(연수/T·M)
  bon               integer,                                 -- BON 본수
  width             numeric(10, 3),                          -- WIDTH 제직폭
  density           numeric(10, 3),                          -- DENSITY
  denier            numeric(10, 3),                          -- DEN
  loss_rates        numeric(10, 3)[] not null default '{}',  -- LOSS1~LOSS10 (순서 그대로)
  net               numeric(10, 3),                          -- NET
  consumption       numeric(10, 3),                          -- SOYO 소요량(g)
  note              text,                                    -- ETC
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint consumption_standards_unique_key
    unique (company_id, source, product_item_id, customer_id, consumption_type, seq_no)
);

comment on table public.consumption_standards is
  '소요량 산출 기준(설계값) — 원본 PLAN_DTL(3건) + PLAN_DTL_SB(3건). source 로 원본 구분';
comment on column public.consumption_standards.loss_rates is
  '원본 LOSS1~LOSS10. 배열 index 1 = LOSS1 … index 10 = LOSS10 (0~9 아님)';
comment on column public.consumption_standards.customer_id is '원본 CUST_CODE (거래처별 설계 기준)';
comment on column public.consumption_standards.consumption_type is '원본 SOYO_TYPE — 1=경사, 2=위사';
comment on column public.consumption_standards.gubun is '원본 GUBN — 설계 구분(1자)';

create index consumption_standards_product_idx
  on public.consumption_standards (company_id, product_item_id, consumption_type);


-- ===========================================================================
-- 2. 원사 · 빔 · 부자재
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 2-1. yarn_transactions — 원사 입출고             ← IM_WNSA (14,335건)
-- ---------------------------------------------------------------------------
create table public.yarn_transactions (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null references public.companies (id) on delete cascade,
  direction            text not null default 'in' check (direction in ('in', 'out')),
  slip_date            date not null,                        -- DAT
  seq_no               text not null,                        -- SEQN_NUMB (6자리)
  slip_no              text,                                 -- ILNO 전표번호
  customer_id          uuid references public.customers (id) on delete set null,   -- CUST_CODE 거래처
  receipt_customer_id  uuid references public.customers (id) on delete set null,   -- SIPCUST_CODE 실입고처
  lot_no               text,                                 -- LOT
  yarn_item_id         uuid references public.items (id) on delete set null,       -- YPUM_CODE 원사품명
  tm                   integer,                              -- TM 연도(연수/T·M)
  box_qty              integer,                              -- BOX
  cone_qty             integer,                              -- CON
  weight_kg            numeric(14, 3),                       -- QTY 수량(Kg)
  note                 text,                                 -- ETC
  memo                 text,                                 -- MEMO
  note2                text,                                 -- ETC2
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  created_by           uuid references public.user_profiles (id) on delete set null,
  constraint yarn_transactions_slip_key unique (company_id, slip_date, seq_no)
);

comment on table public.yarn_transactions is
  '원사 입출고 — 원본 IM_WNSA (14,335건). 원사입고등록 화면의 주 테이블';
comment on column public.yarn_transactions.direction is
  'IM_WNSA 에는 입/출고 구분 컬럼이 없어 이관 시 전량 ''in''. 출고 화면 추가 시 ''out'' 사용';
comment on column public.yarn_transactions.weight_kg is '원본 QTY (Kg, 소수 3자리)';

create index yarn_transactions_customer_idx
  on public.yarn_transactions (company_id, customer_id, slip_date desc);
create index yarn_transactions_item_idx
  on public.yarn_transactions (company_id, yarn_item_id, slip_date desc);
create index yarn_transactions_lot_idx
  on public.yarn_transactions (company_id, lot_no);


-- ---------------------------------------------------------------------------
-- 2-2. yarn_balances — 원사 수불/잔량             ← IM_JAN (4,130건)
-- ---------------------------------------------------------------------------
create table public.yarn_balances (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  gubun          text not null,                              -- GUBN 수불 구분
  balance_date   date not null,                              -- DAT
  seq_no         text not null,                              -- SEQN_NUMB
  customer_id    uuid references public.customers (id) on delete set null,   -- CUST_CODE
  yarn_item_id   uuid references public.items (id) on delete set null,       -- YPUM_CODE
  tm             integer,                                    -- TM
  bon            integer,                                    -- BON 본수
  quantity       numeric(14, 3),                             -- QTY 잔량(Kg)
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint yarn_balances_key unique (company_id, gubun, balance_date, seq_no)
);

comment on table public.yarn_balances is
  '원사 수불장/재고(이월계상 포함) — 원본 IM_JAN (4,130건). 원사수불명세서 조회용';

create index yarn_balances_item_idx
  on public.yarn_balances (company_id, yarn_item_id, balance_date desc);
create index yarn_balances_customer_idx
  on public.yarn_balances (company_id, customer_id, balance_date desc);


-- ---------------------------------------------------------------------------
-- 2-3. yarn_consumptions — 원사 소요               ← IM_SOYO_TBL (164,968건)
-- ---------------------------------------------------------------------------
create table public.yarn_consumptions (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  slip_date           date not null,                         -- DAT 등록일
  seq_no              text not null,                         -- SEQN_NUMB
  start_date          date,                                  -- SDAT 소요 시작일
  end_date            date,                                  -- EDAT 소요 종료일
  customer_id         uuid references public.customers (id) on delete set null,   -- CUST_CODE
  product_item_id     uuid references public.items (id) on delete set null,       -- IPUM_CODE 생지품명
  product_qty         integer,                               -- QTY 생산(제직) 수량
  gubun2              text,                                  -- GUBN2
  consumption_type    integer,                               -- SOYO_TYPE 1=경사, 2=위사
  gubun               text,                                  -- GUBN
  yarn_item_id        uuid references public.items (id) on delete set null,       -- YPUM_CODE 원사품명
  tm                  integer,                               -- TM 연도(연수/T·M)
  bon                 integer,                               -- BON 본수
  consumption         numeric(14, 3),                        -- SOYO 소요량
  loss1               numeric(10, 3),                        -- LOSS1
  loss2               numeric(10, 3),                        -- LOSS2
  loss3               numeric(10, 3),                        -- loss3
  total_consumption   numeric(14, 3),                        -- TSOYO 총소요량(Kg)
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid references public.user_profiles (id) on delete set null,
  constraint yarn_consumptions_key unique (company_id, slip_date, seq_no)
);

comment on table public.yarn_consumptions is
  '원사 소요(실적) — 원본 IM_SOYO_TBL (164,968건). 원사소요량 명세서·원사수불의 기초';
comment on column public.yarn_consumptions.product_qty is '원본 QTY — 소요가 발생한 제직(생지) 수량';

create index yarn_consumptions_product_idx
  on public.yarn_consumptions (company_id, product_item_id, start_date desc);
create index yarn_consumptions_yarn_idx
  on public.yarn_consumptions (company_id, yarn_item_id, start_date desc);


-- ---------------------------------------------------------------------------
-- 2-4. yarn_losses — 원사 로스                     ← IM_LOSS (12,387건)
-- ---------------------------------------------------------------------------
create table public.yarn_losses (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  gubun          text not null,                              -- GUBN 로스 구분
  slip_date      date not null,                              -- DAT
  seq_no         text not null,                              -- SEQN_NUMB
  customer_id    uuid references public.customers (id) on delete set null,   -- CUST_CODE
  yarn_item_id   uuid references public.items (id) on delete set null,       -- YPUM_CODE
  tm             integer,                                    -- TM
  bon            integer,                                    -- BON
  quantity       numeric(14, 3),                             -- QTY 로스 수량
  note           text,                                       -- ETC
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint yarn_losses_key unique (company_id, gubun, slip_date, seq_no)
);

comment on table public.yarn_losses is
  '원사 로스 — 원본 IM_LOSS (12,387건). 원사로스등록/수불 반영';

create index yarn_losses_item_idx on public.yarn_losses (company_id, yarn_item_id, slip_date desc);


-- ---------------------------------------------------------------------------
-- 2-5. beam_transactions — 빔 입출고               ← BIM_IPCH (10,802건)
-- ---------------------------------------------------------------------------
create table public.beam_transactions (
  id                     uuid primary key default gen_random_uuid(),
  company_id             uuid not null references public.companies (id) on delete cascade,
  slip_date              date not null,                      -- DAT
  beam_no                text not null,                      -- BIMNO 빔번호
  slip_no                text,                               -- ILNO
  gubun                  text,                               -- GUBN
  customer_id            uuid references public.customers (id) on delete set null,   -- CHCUST_CODE 거래처
  receipt_customer_id    uuid references public.customers (id) on delete set null,   -- IPCUST_CODE 실입고처
  scheduled_customer_id  uuid references public.customers (id) on delete set null,   -- SCHCUST_CODE
  yarn_item_id           uuid references public.items (id) on delete set null,       -- YPUM_CODE 원사품명
  product_item_id        uuid references public.items (id) on delete set null,       -- IPUM_CODE 생지품명
  tm                     integer,                            -- TM 연수(T/M)
  bon                    integer,                            -- BON 본수
  consumption_gubun      text,                               -- SOYO_GUBN
  consumption_type       integer,                            -- SOYO_TYPE
  df_no                  text,                               -- DFNO
  lot_no                 text,                               -- LOT
  qty                    integer,                            -- QTY 수량(본)
  unit                   text,                               -- UNIT
  unit_price             numeric(14, 2),                     -- UNT
  tax                    numeric(14, 2),                     -- TAX
  beam_weight            numeric(14, 3),                     -- BIM_WGHT 빔 중량
  schedule_date          date,                               -- S_DAT 예정일
  schedule_seq_no        text,                               -- S_SEQN_NUMB 예정 일련번호
  gu                     text,                               -- GU
  jaip                    text,                               -- JAIP (재입 여부 등 1자)
  sub_material_note      text,                               -- BOO_ETC 부자재 비고
  sub_material_qty       integer,                            -- BOO_QTY 부자재 수량
  note                   text,                               -- ETC
  memo                   text,                               -- MEMO
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  created_by             uuid references public.user_profiles (id) on delete set null,
  constraint beam_transactions_slip_key unique (company_id, slip_date, beam_no)
);

comment on table public.beam_transactions is
  '빔(경사빔) 입출고 — 원본 BIM_IPCH (10,802건). 빔입고등록·빔수불명세서의 기초';
comment on column public.beam_transactions.beam_no is '원본 BIMNO — 빔 번호(8~10자리)';

create index beam_transactions_customer_idx
  on public.beam_transactions (company_id, customer_id, slip_date desc);
create index beam_transactions_yarn_idx
  on public.beam_transactions (company_id, yarn_item_id, slip_date desc);


-- ---------------------------------------------------------------------------
-- 2-6. beam_balances — 빔 수불/잔량                ← BIM_JAN (3건)
-- ---------------------------------------------------------------------------
create table public.beam_balances (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  gubun          text not null,                              -- GUBN
  balance_date   date not null,                              -- DAT
  seq_no         text not null,                              -- SEQN_NUMB
  customer_id    uuid references public.customers (id) on delete set null,   -- CUST_CODE
  yarn_item_id   uuid references public.items (id) on delete set null,       -- YPUM_CODE
  tm             integer,                                    -- TM 연수
  bon            integer,                                    -- BON 본수
  lot_no         text,                                       -- LOT
  quantity       numeric(14, 3),                             -- QTY 잔량
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint beam_balances_key unique (company_id, gubun, balance_date, seq_no)
);

comment on table public.beam_balances is
  '빔 수불/잔량 — 원본 BIM_JAN (3건). 빔수불명세서 재고 화면용';


-- ---------------------------------------------------------------------------
-- 2-7. sub_material_transactions — 부자재 입출고   ← BOO_TBL (6,402건)
-- ---------------------------------------------------------------------------
create table public.sub_material_transactions (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null references public.companies (id) on delete cascade,
  slip_date            date not null,                        -- DAT
  seq_no               text not null,                        -- SEQN_NUMB
  head_no              text,                                 -- HEAD_NUMB 상위 전표번호
  gubun                text,                                 -- GUBN
  customer_id          uuid references public.customers (id) on delete set null,   -- CHCUST_CODE 거래처
  receipt_customer_id  uuid references public.customers (id) on delete set null,   -- IPCUST_CODE 입고처
  item_id              uuid references public.items (id) on delete set null,       -- ITEM_CODE 부자재 품목
  qty                  integer,                              -- QTY
  note                 text,                                 -- ETC
  gu                   text,                                 -- GU
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  created_by           uuid references public.user_profiles (id) on delete set null,
  constraint sub_material_transactions_key unique (company_id, slip_date, seq_no)
);

comment on table public.sub_material_transactions is
  '부자재 입출고 — 원본 BOO_TBL (6,402건). 부자재입출고등록 화면의 주 테이블';

create index sub_material_transactions_item_idx
  on public.sub_material_transactions (company_id, item_id, slip_date desc);


-- ---------------------------------------------------------------------------
-- 2-8. sub_material_balances — 부자재 재고         ← BOO_JAN (54건)
-- ---------------------------------------------------------------------------
create table public.sub_material_balances (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  balance_date   date not null,                              -- DAT
  seq_no         text not null,                              -- SEQN_NUMB
  customer_id    uuid references public.customers (id) on delete set null,   -- CUST_CODE
  item_id        uuid references public.items (id) on delete set null,       -- ITEM_CODE
  qty            integer,                                    -- QTY
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint sub_material_balances_key unique (company_id, balance_date, seq_no)
);

comment on table public.sub_material_balances is
  '부자재 재고 — 원본 BOO_JAN (54건). 부자재 수불장/재고 화면용';


-- ===========================================================================
-- 3. 직조 · 생지 · 정산
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 3-1. weaving_logs — 자직 생산(직조)              ← JAJIK_TBL_DTL (38,152건)
-- ---------------------------------------------------------------------------
create table public.weaving_logs (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete cascade,
  gubun         text not null,                               -- GUBN
  slip_no       text not null,                               -- ILNO 전표번호
  lot_no        text,                                        -- LOT 원단 로트
  lot_ct        text not null,                               -- LOTCT (로트 차수로 추정 — 확인 필요)
  grade         text not null,                               -- GRADE 등급(MA/A/B/C/자치/D)
  jingu         text not null,                               -- JNGU (직구분/직기 코드로 추정 — 확인 필요)
  seq_no        text not null,                               -- SEQN_NUMB
  detail_qty    integer[] not null default '{}',             -- Q1~Q10 (index 1~10, 의미 확인 필요)
  rolls         integer,                                     -- ROLL 척수
  qty           integer,                                     -- QTY 수량
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  created_by    uuid references public.user_profiles (id) on delete set null,
  constraint weaving_logs_key
    unique (company_id, gubun, slip_no, lot_ct, grade, jingu, seq_no)
);

comment on table public.weaving_logs is
  '자직 생산(직조) 일보 — 원본 JAJIK_TBL_DTL (38,152건). 생산등록 화면의 상세 행';
comment on column public.weaving_logs.detail_qty is
  '원본 Q1~Q10. 배열 index 1 = Q1 … index 10 = Q10';

create index weaving_logs_lot_idx on public.weaving_logs (company_id, lot_no);
create index weaving_logs_grade_idx on public.weaving_logs (company_id, grade);


-- ---------------------------------------------------------------------------
-- 3-2. fabric_outbound — 생지 출고                 ← IM_SJ_CHUL (22,721건)
-- ---------------------------------------------------------------------------
create table public.fabric_outbound (
  id                     uuid primary key default gen_random_uuid(),
  company_id             uuid not null references public.companies (id) on delete cascade,
  slip_no                text not null,                      -- ILNO 전표번호
  lot_no                 text not null,                      -- LOT
  grade                  text not null,                      -- GRADE 등급
  outbound_date          date,                               -- DAT
  customer_id            uuid references public.customers (id) on delete set null,   -- CUST_CODE 거래처
  outbound_customer_id   uuid references public.customers (id) on delete set null,   -- CHCUST_CODE 출고처
  scheduled_customer_id  uuid references public.customers (id) on delete set null,   -- SCHCUST_CODE
  product_item_id        uuid references public.items (id) on delete set null,       -- IPUM_CODE 생지품명
  rolls                  integer,                            -- ROLL 척수
  qty                    integer,                            -- QTY 수량
  order_no               text,                               -- ordno 주문번호
  note                   text,                               -- ETC
  memo                   text,                               -- MEMO
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  created_by             uuid references public.user_profiles (id) on delete set null,
  constraint fabric_outbound_key unique (company_id, slip_no, lot_no, grade)
);

comment on table public.fabric_outbound is
  '생지 출고 — 원본 IM_SJ_CHUL (22,721건). 출고등록 화면의 주 테이블';

create index fabric_outbound_date_idx
  on public.fabric_outbound (company_id, outbound_date desc);
create index fabric_outbound_lot_idx on public.fabric_outbound (company_id, lot_no);
create index fabric_outbound_customer_idx
  on public.fabric_outbound (company_id, customer_id, outbound_date desc);


-- ---------------------------------------------------------------------------
-- 3-3. fabric_grades — 생지 등급(생산·검사)        ← IM_SJ_GRADE (72,078건)
-- ---------------------------------------------------------------------------
create table public.fabric_grades (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  slip_date           date not null,                         -- DAT
  seq_no              text not null,                         -- SEQN_NUMB
  lot_serial          integer not null,                      -- LOTNO (로트 순번)
  lot_no              text,                                  -- LOT
  customer_id         uuid references public.customers (id) on delete set null,   -- CUST_CODE
  product_item_id     uuid references public.items (id) on delete set null,       -- IPUM_CODE 생지품명
  consumption_type    integer,                               -- SOYO_TYPE
  grade_rolls         integer[] not null default '{}',       -- ROLL1~6 (index1=MA, 2=A, 3=B, 4=C, 5=자치, 6=D)
  grade_qtys          integer[] not null default '{}',       -- QTY1~6  (위 등급 순서와 동일)
  total_amount        numeric(14, 2),                        -- TUNT 총금액
  density             numeric(10, 3),                        -- MIL (밀도로 추정 — 확인 필요)
  unit_price          numeric(14, 2),                        -- UNT T단가
  work_qty            integer,                               -- WORK_MQTY 작업수량
  sjunt               numeric(14, 3),                        -- SJUNT (의미 확인 필요)
  note                text,                                  -- ETC
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid references public.user_profiles (id) on delete set null,
  constraint fabric_grades_key unique (company_id, slip_date, seq_no, lot_serial)
);

comment on table public.fabric_grades is
  '생지 등급별 생산/출수 수량 — 원본 IM_SJ_GRADE (72,078건). 생산등록 우측 등급 그리드';
comment on column public.fabric_grades.grade_rolls is
  '원본 ROLL1~ROLL6 — 등급별 척수. index 1=MA, 2=A, 3=B, 4=C, 5=자치, 6=D';
comment on column public.fabric_grades.grade_qtys is
  '원본 QTY1~QTY6 — 등급별 수량. grade_rolls 와 같은 순서';

create index fabric_grades_lot_idx on public.fabric_grades (company_id, lot_no);
create index fabric_grades_date_idx on public.fabric_grades (company_id, slip_date desc);


-- ---------------------------------------------------------------------------
-- 3-4. fabric_balances — 생지 수불/재고            ← IM_SJ_JAN (101,298건) + SJ_JAN(2건) 병합
-- ---------------------------------------------------------------------------
create table public.fabric_balances (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  balance_date      date not null,                           -- DAT
  seq_no            text not null,                           -- SEQN_NUMB
  customer_id       uuid references public.customers (id) on delete set null,   -- CUST_CODE
  product_item_id   uuid references public.items (id) on delete set null,       -- IPUM_CODE
  lot_no            text,                                    -- LOT
  grade_rolls       integer[] not null default '{}',         -- ROLL1~6
  grade_qtys        integer[] not null default '{}',         -- QTY1~6
  kagu_code         text,                                    -- KAGU_CODE (SJ_JAN 2건 병합)
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint fabric_balances_key unique (company_id, balance_date, seq_no)
);

comment on table public.fabric_balances is
  '생지 수불장/재고(이월계상 포함) — 원본 IM_SJ_JAN (101,298건) + SJ_JAN(2건) 병합';
comment on column public.fabric_balances.kagu_code is
  'SJ_JAN 에만 있던 KAGU_CODE — 가구(보관구역) 코드로 추정, 원본 2건만 사용';

create index fabric_balances_item_idx
  on public.fabric_balances (company_id, product_item_id, balance_date desc);
create index fabric_balances_lot_idx on public.fabric_balances (company_id, lot_no);


-- ---------------------------------------------------------------------------
-- 3-5. fabric_consumptions — 생지 소요(원사 소요 산출) ← IM_SJ_SOYO (15,003건)
-- ---------------------------------------------------------------------------
create table public.fabric_consumptions (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  customer_id         uuid not null references public.customers (id) on delete cascade,  -- CUST_CODE
  product_item_id     uuid not null references public.items (id) on delete cascade,      -- IPUM_CODE 생지품명
  consumption_type    integer not null,                      -- SOYO_TYPE 1=경사, 2=위사
  consumption_gubun   text not null,                         -- SOYO_GUBN
  seq_no              text not null,                         -- SEQN_NUMB
  yarn_item_id        uuid references public.items (id) on delete set null,              -- YPUM_CODE 원사품명
  tm                  integer,                               -- TM 연수(T/N)
  bon                 integer,                               -- BON 본수
  denier              numeric(10, 3),                        -- DEN 연축(추정)
  hap                 integer,                               -- HAP (의미 확인 필요)
  density             numeric(10, 3),                        -- MIL (의미 확인 필요)
  weaving_width       numeric(10, 3),                        -- SPOG 제직폭
  loss1               numeric(10, 3),                        -- LOSS1
  loss2               numeric(10, 3),                        -- LOSS2
  loss3               numeric(10, 3),                        -- loss3
  consumption         numeric(14, 3),                        -- SOYO 소요량(g)
  unit_qty            numeric(14, 3),                        -- UNT (의미 확인 필요)
  total_consumption   numeric(14, 3),                        -- TUNT 총소요량(Kg)
  slip_date           date,                                  -- DAT
  machine_type        text,                                  -- MACH_TYPE
  note                text,                                  -- ETC
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid references public.user_profiles (id) on delete set null,
  constraint fabric_consumptions_key
    unique (company_id, customer_id, product_item_id, consumption_type, consumption_gubun, seq_no)
);

comment on table public.fabric_consumptions is
  '생지별 원사 소요 기준/실적 — 원본 IM_SJ_SOYO (15,003건). 임직생산 등록의 상단 소요량 그리드';

create index fabric_consumptions_product_idx
  on public.fabric_consumptions (company_id, product_item_id, consumption_type);
create index fabric_consumptions_yarn_idx
  on public.fabric_consumptions (company_id, yarn_item_id);


-- ---------------------------------------------------------------------------
-- 3-6. fabric_memos — 생지 메모                    ← IM_SJ_MEMO (222건) + SJ_ETC (185건) 병합
-- ---------------------------------------------------------------------------
create table public.fabric_memos (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid not null references public.companies (id) on delete cascade,
  source           text not null check (source in ('IM_SJ_MEMO', 'SJ_ETC')),
  gubun            text,                                     -- IM_SJ_MEMO.GUBN
  memo_date        date,                                     -- SJ_ETC.DAT
  customer_id      uuid not null references public.customers (id) on delete cascade,   -- CUST_CODE
  product_item_id  uuid not null references public.items (id) on delete cascade,       -- ITEM_CODE / IPUM_CODE
  tm               integer,                                  -- IM_SJ_MEMO.TM
  bon              integer,                                  -- IM_SJ_MEMO.BON
  memo             text,                                     -- MEMO
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  created_by       uuid references public.user_profiles (id) on delete set null
);

comment on table public.fabric_memos is
  '생지 관련 메모 — 원본 IM_SJ_MEMO(222건, 품목·연도·본수별) + SJ_ETC(185건, 일자별) 병합';

-- IM_SJ_MEMO: (GUBN, CUST_CODE, ITEM_CODE, TM, BON) 이 원본 키
create unique index fabric_memos_item_key
  on public.fabric_memos (company_id, gubun, customer_id, product_item_id, tm, bon)
  where source = 'IM_SJ_MEMO';

-- SJ_ETC: (CUST_CODE, IPUM_CODE, DAT) 이 원본 키
create unique index fabric_memos_daily_key
  on public.fabric_memos (company_id, customer_id, product_item_id, memo_date)
  where source = 'SJ_ETC';


-- ---------------------------------------------------------------------------
-- 3-7. fabric_losses — 생지 로스                   ← IM_SJ_LOSS (218건)
-- ---------------------------------------------------------------------------
create table public.fabric_losses (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  slip_date         date not null,                           -- DAT
  seq_no            text not null,                           -- SEQN_NUMB
  customer_id       uuid references public.customers (id) on delete set null,   -- CUST_CODE
  product_item_id   uuid references public.items (id) on delete set null,       -- IPUM_CODE
  lot_no            text,                                    -- LOT
  grade_rolls       integer[] not null default '{}',         -- ROLL1~6
  grade_qtys        integer[] not null default '{}',         -- QTY1~6
  note              text,                                    -- ETC
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint fabric_losses_key unique (company_id, slip_date, seq_no)
);

comment on table public.fabric_losses is
  '생지 로스 — 원본 IM_SJ_LOSS (218건). 생지로스등록 화면의 주 테이블';

create index fabric_losses_lot_idx on public.fabric_losses (company_id, lot_no);


-- ---------------------------------------------------------------------------
-- 3-8. monthly_settlements — 임직료 정산            ← IM_TOT (12,751건)
-- ---------------------------------------------------------------------------
create table public.monthly_settlements (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  slip_date         date not null,                           -- DAT 정산(청구)일
  seq_no            text not null,                           -- SEQN_NUMB 일련번호
  customer_id       uuid references public.customers (id) on delete set null,   -- CUST_CODE
  product_item_id   uuid references public.items (id) on delete set null,       -- IPUM_CODE
  unit_price        numeric(14, 2),                          -- UNT 단가
  qty               integer,                                 -- QTY 수량(VDS)
  amount            numeric(14, 2),                          -- AMT 금액
  tax_amount        numeric(14, 2),                          -- TAXAMT 부가세
  total_amount      numeric(14, 2),                          -- TUNT 총금액
  cost_amount       numeric(14, 2),                          -- MIL 원가(추정 — 확인 필요)
  start_date        date,                                    -- SDAT 정산 기간 시작
  end_date          date,                                    -- EDAT 정산 기간 종료
  invoice_no1       text,                                    -- MNO1 (세금계산서/계산서 번호)
  invoice_no2       text,                                    -- MNO2
  invoice_date      date,                                    -- MNO_DAT 발행일
  billing_key       text,                                    -- JKEY 구분(화면: 1.청구)
  tmp_memo          text,                                    -- tmp_Memo (원본 1자 임시값)
  memo              text,                                    -- MEMO
  note              text,                                    -- ETC 비고
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint monthly_settlements_key unique (company_id, slip_date, seq_no)
);

comment on table public.monthly_settlements is
  '임직료(가공비) 정산 — 원본 IM_TOT (12,751건). 임직료집계등록·정산서 화면의 주 테이블';

create index monthly_settlements_customer_idx
  on public.monthly_settlements (company_id, customer_id, slip_date desc);
create index monthly_settlements_item_idx
  on public.monthly_settlements (company_id, product_item_id, slip_date desc);


-- ===========================================================================
-- 4. updated_at 트리거
-- ===========================================================================
create trigger companies_set_updated_at
  before update on public.companies
  for each row execute function public.set_updated_at();

create trigger user_profiles_set_updated_at
  before update on public.user_profiles
  for each row execute function public.set_updated_at();

create trigger company_settings_set_updated_at
  before update on public.company_settings
  for each row execute function public.set_updated_at();

create trigger common_codes_set_updated_at
  before update on public.common_codes
  for each row execute function public.set_updated_at();

create trigger customers_set_updated_at
  before update on public.customers
  for each row execute function public.set_updated_at();

create trigger items_set_updated_at
  before update on public.items
  for each row execute function public.set_updated_at();

create trigger consumption_standards_set_updated_at
  before update on public.consumption_standards
  for each row execute function public.set_updated_at();

create trigger yarn_transactions_set_updated_at
  before update on public.yarn_transactions
  for each row execute function public.set_updated_at();

create trigger yarn_balances_set_updated_at
  before update on public.yarn_balances
  for each row execute function public.set_updated_at();

create trigger yarn_consumptions_set_updated_at
  before update on public.yarn_consumptions
  for each row execute function public.set_updated_at();

create trigger yarn_losses_set_updated_at
  before update on public.yarn_losses
  for each row execute function public.set_updated_at();

create trigger beam_transactions_set_updated_at
  before update on public.beam_transactions
  for each row execute function public.set_updated_at();

create trigger beam_balances_set_updated_at
  before update on public.beam_balances
  for each row execute function public.set_updated_at();

create trigger sub_material_transactions_set_updated_at
  before update on public.sub_material_transactions
  for each row execute function public.set_updated_at();

create trigger sub_material_balances_set_updated_at
  before update on public.sub_material_balances
  for each row execute function public.set_updated_at();

create trigger weaving_logs_set_updated_at
  before update on public.weaving_logs
  for each row execute function public.set_updated_at();

create trigger fabric_outbound_set_updated_at
  before update on public.fabric_outbound
  for each row execute function public.set_updated_at();

create trigger fabric_grades_set_updated_at
  before update on public.fabric_grades
  for each row execute function public.set_updated_at();

create trigger fabric_balances_set_updated_at
  before update on public.fabric_balances
  for each row execute function public.set_updated_at();

create trigger fabric_consumptions_set_updated_at
  before update on public.fabric_consumptions
  for each row execute function public.set_updated_at();

create trigger fabric_memos_set_updated_at
  before update on public.fabric_memos
  for each row execute function public.set_updated_at();

create trigger fabric_losses_set_updated_at
  before update on public.fabric_losses
  for each row execute function public.set_updated_at();

create trigger monthly_settlements_set_updated_at
  before update on public.monthly_settlements
  for each row execute function public.set_updated_at();


-- ===========================================================================
-- 5. Row Level Security — 회사(테넌트) 단위 격리
--
--   · companies          : 자기 회사 행만 조회/수정
--   · user_profiles      : 같은 회사 동료 조회, 본인 행만 수정
--   · 나머지 업무 테이블 : company_id = current_company_id() 인 행만 CRUD
--   · anon(비로그인)은 어떤 행도 볼 수 없도록 정책을 만들지 않는다
--   · service_role(서버·관리 작업)은 BYPASSRLS 로 정책을 우회한다
-- ===========================================================================

alter table public.companies enable row level security;

create policy companies_self_select on public.companies
  for select to authenticated
  using (id = public.current_company_id());

create policy companies_self_update on public.companies
  for update to authenticated
  using (id = public.current_company_id())
  with check (id = public.current_company_id());


alter table public.user_profiles enable row level security;

create policy user_profiles_company_select on public.user_profiles
  for select to authenticated
  using (company_id = public.current_company_id());

create policy user_profiles_self_update on public.user_profiles
  for update to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());


alter table public.company_settings enable row level security;

create policy company_settings_tenant on public.company_settings
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.common_codes enable row level security;

create policy common_codes_tenant on public.common_codes
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.customers enable row level security;

create policy customers_tenant on public.customers
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.items enable row level security;

create policy items_tenant on public.items
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.consumption_standards enable row level security;

create policy consumption_standards_tenant on public.consumption_standards
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.yarn_transactions enable row level security;

create policy yarn_transactions_tenant on public.yarn_transactions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.yarn_balances enable row level security;

create policy yarn_balances_tenant on public.yarn_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.yarn_consumptions enable row level security;

create policy yarn_consumptions_tenant on public.yarn_consumptions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.yarn_losses enable row level security;

create policy yarn_losses_tenant on public.yarn_losses
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.beam_transactions enable row level security;

create policy beam_transactions_tenant on public.beam_transactions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.beam_balances enable row level security;

create policy beam_balances_tenant on public.beam_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.sub_material_transactions enable row level security;

create policy sub_material_transactions_tenant on public.sub_material_transactions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.sub_material_balances enable row level security;

create policy sub_material_balances_tenant on public.sub_material_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.weaving_logs enable row level security;

create policy weaving_logs_tenant on public.weaving_logs
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.fabric_outbound enable row level security;

create policy fabric_outbound_tenant on public.fabric_outbound
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.fabric_grades enable row level security;

create policy fabric_grades_tenant on public.fabric_grades
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.fabric_balances enable row level security;

create policy fabric_balances_tenant on public.fabric_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.fabric_consumptions enable row level security;

create policy fabric_consumptions_tenant on public.fabric_consumptions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.fabric_memos enable row level security;

create policy fabric_memos_tenant on public.fabric_memos
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.fabric_losses enable row level security;

create policy fabric_losses_tenant on public.fabric_losses
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


alter table public.monthly_settlements enable row level security;

create policy monthly_settlements_tenant on public.monthly_settlements
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());


-- ===========================================================================
-- 6. 권한
--   · anon(비로그인) 은 아무 권한도 주지 않는다
--   · authenticated(로그인 사용자) 는 테이블 권한 + RLS 로 회사 범위만
--   · service_role(서버) 은 마이그레이션·관리용으로 전체 권한
-- ===========================================================================
revoke all on all tables in schema public from anon;
revoke all on all tables in schema public from public;

grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to service_role;

grant execute on function public.current_company_id() to authenticated, service_role;
grant execute on function public.set_updated_at() to authenticated, service_role;


-- ===========================================================================
-- 7. 테넌트 클레임 설정 예시 (참고 — 실행하지 않음)
--
--   Supabase Auth 사용자에게 company_id 클레임을 심는 방법(둘 중 하나):
--   1) 대시보드 → Authentication → Hooks → Custom Access Token
--      select jsonb_set(claims, '{company_id}', to_jsonb(u.company_id))
--      from public.user_profiles u where u.id = claims->>'sub'::uuid;
--   2) 사용자 app_metadata 에 company_id 추가 (서버/서비스롤에서만 수정 가능)
--
--   이후 브라우저에서:
--     const { data } = await supabase.from('customers').select('*');
--   → JWT 의 company_id 와 같은 회사 행만 반환된다.
-- ===========================================================================

-- 끝.
