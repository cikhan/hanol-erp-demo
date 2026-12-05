-- ===========================================================================
--  한올텍스 ERP — Supabase 초기 설정 (1회 실행)
--  프로젝트: https://aohjesypdrwrvbtgixbx.supabase.co
--
--  실행 위치 : Supabase 대시보드 → SQL Editor (전체 복사 → 붙여넣기 → Run)
--  성질      : 여러 번 실행해도 안전합니다(if not exists / drop ... if exists / or replace).
--
--  이 파일이 하는 일
--   1) 테이블 23개 + 인덱스 + RLS 정책 + updated_at 트리거
--   2) current_company_id() 를 JWT 클레임이 없어도 user_profiles 로 회사를 찾도록 보강
--      (브라우저 앱만으로 동작 — Custom Access Token 훅 설정 불필요)
--   3) 회사 '한올텍스' 1건 생성
--   4) 새 Auth 사용자가 생기면 프로필을 자동 연결하는 트리거
--      · 첫 사용자 = owner(관리자), 그 다음 사용자 = staff
--
--  사용 순서
--   ① 이 SQL 실행
--   ② Authentication → Users → Add user (Auto Confirm User 체크) 로 계정 생성
--      → 트리거가 자동으로 user_profiles 에 연결합니다.
--   ③ https://cikhan.github.io/hanol-erp-demo/ 에서 그 계정으로 로그인
--   (트리거 적용 전에 만든 계정이라면, 앱이 안내하는 연결 SQL 을 한 번 실행)
-- ===========================================================================

create extension if not exists pgcrypto;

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

create table if not exists public.companies (
  id                        uuid primary key default gen_random_uuid(),
  code                      text not null unique,
  name                      text not null,
  business_id               text,
  representative_name       text,
  resident_id               text,
  business_category         text,
  business_category_detail  text,
  business_item             text,
  company_type              text,
  phone                     text,
  fax                       text,
  postal_code               text,
  address                   text,
  tax_office_code           text,
  tax_office_name           text,
  tax_manager               text,
  signature_image_path      text,
  bank_name                 text,
  bank_account_number       text,
  bank_account_holder       text,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now()
);

comment on table public.companies is
  '회사(테넌트) 마스터 — 원본 company_tbl (1건). 계정·인쇄·세금계산서 기본정보';
comment on column public.companies.code is '원본 company_code. 테넌트 식별용 회사코드(2자리)';

create index if not exists companies_name_idx on public.companies (name);

create table if not exists public.user_profiles (
  id                uuid primary key references auth.users (id) on delete cascade,
  company_id        uuid not null references public.companies (id) on delete cascade,
  employee_code     text,
  name              text not null,
  department_code   text,
  phone             text,
  email             text,
  initials          text,
  role              text not null default 'staff'
                    check (role in ('owner', 'admin', 'manager', 'staff', 'viewer')),
  is_active         boolean not null default true,
  left_on           date,
  menu_permissions  jsonb not null default '{}'::jsonb,
  legacy_meta       jsonb not null default '{}'::jsonb,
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

create index if not exists user_profiles_company_idx on public.user_profiles (company_id);

create table if not exists public.company_settings (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null unique references public.companies (id) on delete cascade,
  shift_times       jsonb not null default '{}'::jsonb,
  print_margins     jsonb not null default '{}'::jsonb,
  print_signatures  jsonb not null default '[]'::jsonb,
  display_options   jsonb not null default '{}'::jsonb,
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

create table if not exists public.common_codes (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies (id) on delete cascade,
  group_code  text not null,
  group_name  text,
  code        text not null,
  name        text,
  sort_order  integer not null default 0,
  grade       integer,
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

create index if not exists common_codes_group_idx on public.common_codes (company_id, group_code, sort_order);

create table if not exists public.customers (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  code                text not null,
  name                text not null,
  short_name          text,
  partner_class       text,
  representative_name text,
  business_id         text,
  business_category   text,
  business_item       text,
  phone               text,
  fax                 text,
  mobile              text,
  email               text,
  contact_name        text,
  note                text,
  postal_code         text,
  address             text,
  postal_code2        text,
  address2            text,
  payment_term_days   integer,
  tax_rate            numeric(5, 2),
  is_active           boolean not null default true,
  options             jsonb not null default '{}'::jsonb,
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

create index if not exists customers_name_idx on public.customers (company_id, name);
create index if not exists customers_class_idx on public.customers (company_id, partner_class);

create table if not exists public.items (
  id                 uuid primary key default gen_random_uuid(),
  company_id         uuid not null references public.companies (id) on delete cascade,
  code               text not null,
  legacy_code        text,
  name               text not null,
  full_name          text,
  category           text,
  sub_category       text,
  material_category  text,
  item_type          text,
  supplier_id        uuid references public.customers (id) on delete set null,
  unit               text,
  unit_code          text,
  cost_unit          text,
  unit_price         numeric(14, 2),
  price              numeric(14, 2),
  cost               numeric(14, 2),
  denier             text,
  density            numeric(10, 3),
  size_unit          numeric(10, 3),
  weight_unit        numeric(10, 3),
  spec_width1        integer,
  spec_width2        integer,
  jung               integer,
  is_active          boolean not null default true,
  options            jsonb not null default '{}'::jsonb,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  created_by         uuid references public.user_profiles (id) on delete set null,
  constraint items_unique_key unique (company_id, code)
);

comment on table public.items is
  '품목 마스터 — 원본 ITEM_INFO (8,378건). 원사/생지/원단/부자재를 한 테이블에서 category 로 구분';
comment on column public.items.category is
  '원본 ITEM_GU (2자) — 대분류. 원사·생지·원단·부자재 구분값';

create index if not exists items_category_idx on public.items (company_id, category);
create index if not exists items_name_idx on public.items (company_id, name);
create index if not exists items_supplier_idx on public.items (company_id, supplier_id);

create table if not exists public.consumption_standards (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  source            text not null default 'PLAN_DTL'
                    check (source in ('PLAN_DTL', 'PLAN_DTL_SB')),
  customer_id       uuid not null references public.customers (id) on delete cascade,
  product_item_id   uuid not null references public.items (id) on delete cascade,
  consumption_type  integer not null,
  gubun             text,
  seq_no            text not null,
  yarn_item_id      uuid references public.items (id) on delete set null,
  tm                integer,
  bon               integer,
  width             numeric(10, 3),
  density           numeric(10, 3),
  denier            numeric(10, 3),
  loss_rates        numeric(10, 3)[] not null default '{}',
  net               numeric(10, 3),
  consumption       numeric(10, 3),
  note              text,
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

create index if not exists consumption_standards_product_idx
  on public.consumption_standards (company_id, product_item_id, consumption_type);

create table if not exists public.yarn_transactions (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null references public.companies (id) on delete cascade,
  direction            text not null default 'in' check (direction in ('in', 'out')),
  slip_date            date not null,
  seq_no               text not null,
  slip_no              text,
  customer_id          uuid references public.customers (id) on delete set null,
  receipt_customer_id  uuid references public.customers (id) on delete set null,
  lot_no               text,
  yarn_item_id         uuid references public.items (id) on delete set null,
  tm                   integer,
  box_qty              integer,
  cone_qty             integer,
  weight_kg            numeric(14, 3),
  note                 text,
  memo                 text,
  note2                text,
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

create index if not exists yarn_transactions_customer_idx
  on public.yarn_transactions (company_id, customer_id, slip_date desc);
create index if not exists yarn_transactions_item_idx
  on public.yarn_transactions (company_id, yarn_item_id, slip_date desc);
create index if not exists yarn_transactions_lot_idx
  on public.yarn_transactions (company_id, lot_no);

create table if not exists public.yarn_balances (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  gubun          text not null,
  balance_date   date not null,
  seq_no         text not null,
  customer_id    uuid references public.customers (id) on delete set null,
  yarn_item_id   uuid references public.items (id) on delete set null,
  tm             integer,
  bon            integer,
  quantity       numeric(14, 3),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint yarn_balances_key unique (company_id, gubun, balance_date, seq_no)
);

comment on table public.yarn_balances is
  '원사 수불장/재고(이월계상 포함) — 원본 IM_JAN (4,130건). 원사수불명세서 조회용';

create index if not exists yarn_balances_item_idx
  on public.yarn_balances (company_id, yarn_item_id, balance_date desc);
create index if not exists yarn_balances_customer_idx
  on public.yarn_balances (company_id, customer_id, balance_date desc);

create table if not exists public.yarn_consumptions (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  slip_date           date not null,
  seq_no              text not null,
  start_date          date,
  end_date            date,
  customer_id         uuid references public.customers (id) on delete set null,
  product_item_id     uuid references public.items (id) on delete set null,
  product_qty         integer,
  gubun2              text,
  consumption_type    integer,
  gubun               text,
  yarn_item_id        uuid references public.items (id) on delete set null,
  tm                  integer,
  bon                 integer,
  consumption         numeric(14, 3),
  loss1               numeric(10, 3),
  loss2               numeric(10, 3),
  loss3               numeric(10, 3),
  total_consumption   numeric(14, 3),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid references public.user_profiles (id) on delete set null,
  constraint yarn_consumptions_key unique (company_id, slip_date, seq_no)
);

comment on table public.yarn_consumptions is
  '원사 소요(실적) — 원본 IM_SOYO_TBL (164,968건). 원사소요량 명세서·원사수불의 기초';
comment on column public.yarn_consumptions.product_qty is '원본 QTY — 소요가 발생한 제직(생지) 수량';

create index if not exists yarn_consumptions_product_idx
  on public.yarn_consumptions (company_id, product_item_id, start_date desc);
create index if not exists yarn_consumptions_yarn_idx
  on public.yarn_consumptions (company_id, yarn_item_id, start_date desc);

create table if not exists public.yarn_losses (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  gubun          text not null,
  slip_date      date not null,
  seq_no         text not null,
  customer_id    uuid references public.customers (id) on delete set null,
  yarn_item_id   uuid references public.items (id) on delete set null,
  tm             integer,
  bon            integer,
  quantity       numeric(14, 3),
  note           text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint yarn_losses_key unique (company_id, gubun, slip_date, seq_no)
);

comment on table public.yarn_losses is
  '원사 로스 — 원본 IM_LOSS (12,387건). 원사로스등록/수불 반영';

create index if not exists yarn_losses_item_idx on public.yarn_losses (company_id, yarn_item_id, slip_date desc);

create table if not exists public.beam_transactions (
  id                     uuid primary key default gen_random_uuid(),
  company_id             uuid not null references public.companies (id) on delete cascade,
  slip_date              date not null,
  beam_no                text not null,
  slip_no                text,
  gubun                  text,
  customer_id            uuid references public.customers (id) on delete set null,
  receipt_customer_id    uuid references public.customers (id) on delete set null,
  scheduled_customer_id  uuid references public.customers (id) on delete set null,
  yarn_item_id           uuid references public.items (id) on delete set null,
  product_item_id        uuid references public.items (id) on delete set null,
  tm                     integer,
  bon                    integer,
  consumption_gubun      text,
  consumption_type       integer,
  df_no                  text,
  lot_no                 text,
  qty                    integer,
  unit                   text,
  unit_price             numeric(14, 2),
  tax                    numeric(14, 2),
  beam_weight            numeric(14, 3),
  schedule_date          date,
  schedule_seq_no        text,
  gu                     text,
  jaip                    text,
  sub_material_note      text,
  sub_material_qty       integer,
  note                   text,
  memo                   text,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  created_by             uuid references public.user_profiles (id) on delete set null,
  constraint beam_transactions_slip_key unique (company_id, slip_date, beam_no)
);

comment on table public.beam_transactions is
  '빔(경사빔) 입출고 — 원본 BIM_IPCH (10,802건). 빔입고등록·빔수불명세서의 기초';
comment on column public.beam_transactions.beam_no is '원본 BIMNO — 빔 번호(8~10자리)';

create index if not exists beam_transactions_customer_idx
  on public.beam_transactions (company_id, customer_id, slip_date desc);
create index if not exists beam_transactions_yarn_idx
  on public.beam_transactions (company_id, yarn_item_id, slip_date desc);

create table if not exists public.beam_balances (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  gubun          text not null,
  balance_date   date not null,
  seq_no         text not null,
  customer_id    uuid references public.customers (id) on delete set null,
  yarn_item_id   uuid references public.items (id) on delete set null,
  tm             integer,
  bon            integer,
  lot_no         text,
  quantity       numeric(14, 3),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint beam_balances_key unique (company_id, gubun, balance_date, seq_no)
);

comment on table public.beam_balances is
  '빔 수불/잔량 — 원본 BIM_JAN (3건). 빔수불명세서 재고 화면용';

create table if not exists public.sub_material_transactions (
  id                   uuid primary key default gen_random_uuid(),
  company_id           uuid not null references public.companies (id) on delete cascade,
  slip_date            date not null,
  seq_no               text not null,
  head_no              text,
  gubun                text,
  customer_id          uuid references public.customers (id) on delete set null,
  receipt_customer_id  uuid references public.customers (id) on delete set null,
  item_id              uuid references public.items (id) on delete set null,
  qty                  integer,
  note                 text,
  gu                   text,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  created_by           uuid references public.user_profiles (id) on delete set null,
  constraint sub_material_transactions_key unique (company_id, slip_date, seq_no)
);

comment on table public.sub_material_transactions is
  '부자재 입출고 — 원본 BOO_TBL (6,402건). 부자재입출고등록 화면의 주 테이블';

create index if not exists sub_material_transactions_item_idx
  on public.sub_material_transactions (company_id, item_id, slip_date desc);

create table if not exists public.sub_material_balances (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete cascade,
  balance_date   date not null,
  seq_no         text not null,
  customer_id    uuid references public.customers (id) on delete set null,
  item_id        uuid references public.items (id) on delete set null,
  qty            integer,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references public.user_profiles (id) on delete set null,
  constraint sub_material_balances_key unique (company_id, balance_date, seq_no)
);

comment on table public.sub_material_balances is
  '부자재 재고 — 원본 BOO_JAN (54건). 부자재 수불장/재고 화면용';

create table if not exists public.weaving_logs (
  id            uuid primary key default gen_random_uuid(),
  company_id    uuid not null references public.companies (id) on delete cascade,
  gubun         text not null,
  slip_no       text not null,
  lot_no        text,
  lot_ct        text not null,
  grade         text not null,
  jingu         text not null,
  seq_no        text not null,
  detail_qty    integer[] not null default '{}',
  rolls         integer,
  qty           integer,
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

create index if not exists weaving_logs_lot_idx on public.weaving_logs (company_id, lot_no);
create index if not exists weaving_logs_grade_idx on public.weaving_logs (company_id, grade);

create table if not exists public.fabric_outbound (
  id                     uuid primary key default gen_random_uuid(),
  company_id             uuid not null references public.companies (id) on delete cascade,
  slip_no                text not null,
  lot_no                 text not null,
  grade                  text not null,
  outbound_date          date,
  customer_id            uuid references public.customers (id) on delete set null,
  outbound_customer_id   uuid references public.customers (id) on delete set null,
  scheduled_customer_id  uuid references public.customers (id) on delete set null,
  product_item_id        uuid references public.items (id) on delete set null,
  rolls                  integer,
  qty                    integer,
  order_no               text,
  note                   text,
  memo                   text,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  created_by             uuid references public.user_profiles (id) on delete set null,
  constraint fabric_outbound_key unique (company_id, slip_no, lot_no, grade)
);

comment on table public.fabric_outbound is
  '생지 출고 — 원본 IM_SJ_CHUL (22,721건). 출고등록 화면의 주 테이블';

create index if not exists fabric_outbound_date_idx
  on public.fabric_outbound (company_id, outbound_date desc);
create index if not exists fabric_outbound_lot_idx on public.fabric_outbound (company_id, lot_no);
create index if not exists fabric_outbound_customer_idx
  on public.fabric_outbound (company_id, customer_id, outbound_date desc);

create table if not exists public.fabric_grades (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  slip_date           date not null,
  seq_no              text not null,
  lot_serial          integer not null,
  lot_no              text,
  customer_id         uuid references public.customers (id) on delete set null,
  product_item_id     uuid references public.items (id) on delete set null,
  consumption_type    integer,
  grade_rolls         integer[] not null default '{}',
  grade_qtys          integer[] not null default '{}',
  total_amount        numeric(14, 2),
  density             numeric(10, 3),
  unit_price          numeric(14, 2),
  work_qty            integer,
  sjunt               numeric(14, 3),
  note                text,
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

create index if not exists fabric_grades_lot_idx on public.fabric_grades (company_id, lot_no);
create index if not exists fabric_grades_date_idx on public.fabric_grades (company_id, slip_date desc);

create table if not exists public.fabric_balances (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  balance_date      date not null,
  seq_no            text not null,
  customer_id       uuid references public.customers (id) on delete set null,
  product_item_id   uuid references public.items (id) on delete set null,
  lot_no            text,
  grade_rolls       integer[] not null default '{}',
  grade_qtys        integer[] not null default '{}',
  kagu_code         text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint fabric_balances_key unique (company_id, balance_date, seq_no)
);

comment on table public.fabric_balances is
  '생지 수불장/재고(이월계상 포함) — 원본 IM_SJ_JAN (101,298건) + SJ_JAN(2건) 병합';
comment on column public.fabric_balances.kagu_code is
  'SJ_JAN 에만 있던 KAGU_CODE — 가구(보관구역) 코드로 추정, 원본 2건만 사용';

create index if not exists fabric_balances_item_idx
  on public.fabric_balances (company_id, product_item_id, balance_date desc);
create index if not exists fabric_balances_lot_idx on public.fabric_balances (company_id, lot_no);

create table if not exists public.fabric_consumptions (
  id                  uuid primary key default gen_random_uuid(),
  company_id          uuid not null references public.companies (id) on delete cascade,
  customer_id         uuid not null references public.customers (id) on delete cascade,
  product_item_id     uuid not null references public.items (id) on delete cascade,
  consumption_type    integer not null,
  consumption_gubun   text not null,
  seq_no              text not null,
  yarn_item_id        uuid references public.items (id) on delete set null,
  tm                  integer,
  bon                 integer,
  denier              numeric(10, 3),
  hap                 integer,
  density             numeric(10, 3),
  weaving_width       numeric(10, 3),
  loss1               numeric(10, 3),
  loss2               numeric(10, 3),
  loss3               numeric(10, 3),
  consumption         numeric(14, 3),
  unit_qty            numeric(14, 3),
  total_consumption   numeric(14, 3),
  slip_date           date,
  machine_type        text,
  note                text,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  created_by          uuid references public.user_profiles (id) on delete set null,
  constraint fabric_consumptions_key
    unique (company_id, customer_id, product_item_id, consumption_type, consumption_gubun, seq_no)
);

comment on table public.fabric_consumptions is
  '생지별 원사 소요 기준/실적 — 원본 IM_SJ_SOYO (15,003건). 임직생산 등록의 상단 소요량 그리드';

create index if not exists fabric_consumptions_product_idx
  on public.fabric_consumptions (company_id, product_item_id, consumption_type);
create index if not exists fabric_consumptions_yarn_idx
  on public.fabric_consumptions (company_id, yarn_item_id);

create table if not exists public.fabric_memos (
  id               uuid primary key default gen_random_uuid(),
  company_id       uuid not null references public.companies (id) on delete cascade,
  source           text not null check (source in ('IM_SJ_MEMO', 'SJ_ETC')),
  gubun            text,
  memo_date        date,
  customer_id      uuid not null references public.customers (id) on delete cascade,
  product_item_id  uuid not null references public.items (id) on delete cascade,
  tm               integer,
  bon              integer,
  memo             text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  created_by       uuid references public.user_profiles (id) on delete set null
);

comment on table public.fabric_memos is
  '생지 관련 메모 — 원본 IM_SJ_MEMO(222건, 품목·연도·본수별) + SJ_ETC(185건, 일자별) 병합';

create unique index if not exists fabric_memos_item_key
  on public.fabric_memos (company_id, gubun, customer_id, product_item_id, tm, bon)
  where source = 'IM_SJ_MEMO';

create unique index if not exists fabric_memos_daily_key
  on public.fabric_memos (company_id, customer_id, product_item_id, memo_date)
  where source = 'SJ_ETC';

create table if not exists public.fabric_losses (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  slip_date         date not null,
  seq_no            text not null,
  customer_id       uuid references public.customers (id) on delete set null,
  product_item_id   uuid references public.items (id) on delete set null,
  lot_no            text,
  grade_rolls       integer[] not null default '{}',
  grade_qtys        integer[] not null default '{}',
  note              text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint fabric_losses_key unique (company_id, slip_date, seq_no)
);

comment on table public.fabric_losses is
  '생지 로스 — 원본 IM_SJ_LOSS (218건). 생지로스등록 화면의 주 테이블';

create index if not exists fabric_losses_lot_idx on public.fabric_losses (company_id, lot_no);

create table if not exists public.monthly_settlements (
  id                uuid primary key default gen_random_uuid(),
  company_id        uuid not null references public.companies (id) on delete cascade,
  slip_date         date not null,
  seq_no            text not null,
  customer_id       uuid references public.customers (id) on delete set null,
  product_item_id   uuid references public.items (id) on delete set null,
  unit_price        numeric(14, 2),
  qty               integer,
  amount            numeric(14, 2),
  tax_amount        numeric(14, 2),
  total_amount      numeric(14, 2),
  cost_amount       numeric(14, 2),
  start_date        date,
  end_date          date,
  invoice_no1       text,
  invoice_no2       text,
  invoice_date      date,
  billing_key       text,
  tmp_memo          text,
  memo              text,
  note              text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  created_by        uuid references public.user_profiles (id) on delete set null,
  constraint monthly_settlements_key unique (company_id, slip_date, seq_no)
);

comment on table public.monthly_settlements is
  '임직료(가공비) 정산 — 원본 IM_TOT (12,751건). 임직료집계등록·정산서 화면의 주 테이블';

create index if not exists monthly_settlements_customer_idx
  on public.monthly_settlements (company_id, customer_id, slip_date desc);
create index if not exists monthly_settlements_item_idx
  on public.monthly_settlements (company_id, product_item_id, slip_date desc);

drop trigger if exists companies_set_updated_at on public.companies;
create trigger companies_set_updated_at
  before update on public.companies
  for each row execute function public.set_updated_at();

drop trigger if exists user_profiles_set_updated_at on public.user_profiles;
create trigger user_profiles_set_updated_at
  before update on public.user_profiles
  for each row execute function public.set_updated_at();

drop trigger if exists company_settings_set_updated_at on public.company_settings;
create trigger company_settings_set_updated_at
  before update on public.company_settings
  for each row execute function public.set_updated_at();

drop trigger if exists common_codes_set_updated_at on public.common_codes;
create trigger common_codes_set_updated_at
  before update on public.common_codes
  for each row execute function public.set_updated_at();

drop trigger if exists customers_set_updated_at on public.customers;
create trigger customers_set_updated_at
  before update on public.customers
  for each row execute function public.set_updated_at();

drop trigger if exists items_set_updated_at on public.items;
create trigger items_set_updated_at
  before update on public.items
  for each row execute function public.set_updated_at();

drop trigger if exists consumption_standards_set_updated_at on public.consumption_standards;
create trigger consumption_standards_set_updated_at
  before update on public.consumption_standards
  for each row execute function public.set_updated_at();

drop trigger if exists yarn_transactions_set_updated_at on public.yarn_transactions;
create trigger yarn_transactions_set_updated_at
  before update on public.yarn_transactions
  for each row execute function public.set_updated_at();

drop trigger if exists yarn_balances_set_updated_at on public.yarn_balances;
create trigger yarn_balances_set_updated_at
  before update on public.yarn_balances
  for each row execute function public.set_updated_at();

drop trigger if exists yarn_consumptions_set_updated_at on public.yarn_consumptions;
create trigger yarn_consumptions_set_updated_at
  before update on public.yarn_consumptions
  for each row execute function public.set_updated_at();

drop trigger if exists yarn_losses_set_updated_at on public.yarn_losses;
create trigger yarn_losses_set_updated_at
  before update on public.yarn_losses
  for each row execute function public.set_updated_at();

drop trigger if exists beam_transactions_set_updated_at on public.beam_transactions;
create trigger beam_transactions_set_updated_at
  before update on public.beam_transactions
  for each row execute function public.set_updated_at();

drop trigger if exists beam_balances_set_updated_at on public.beam_balances;
create trigger beam_balances_set_updated_at
  before update on public.beam_balances
  for each row execute function public.set_updated_at();

drop trigger if exists sub_material_transactions_set_updated_at on public.sub_material_transactions;
create trigger sub_material_transactions_set_updated_at
  before update on public.sub_material_transactions
  for each row execute function public.set_updated_at();

drop trigger if exists sub_material_balances_set_updated_at on public.sub_material_balances;
create trigger sub_material_balances_set_updated_at
  before update on public.sub_material_balances
  for each row execute function public.set_updated_at();

drop trigger if exists weaving_logs_set_updated_at on public.weaving_logs;
create trigger weaving_logs_set_updated_at
  before update on public.weaving_logs
  for each row execute function public.set_updated_at();

drop trigger if exists fabric_outbound_set_updated_at on public.fabric_outbound;
create trigger fabric_outbound_set_updated_at
  before update on public.fabric_outbound
  for each row execute function public.set_updated_at();

drop trigger if exists fabric_grades_set_updated_at on public.fabric_grades;
create trigger fabric_grades_set_updated_at
  before update on public.fabric_grades
  for each row execute function public.set_updated_at();

drop trigger if exists fabric_balances_set_updated_at on public.fabric_balances;
create trigger fabric_balances_set_updated_at
  before update on public.fabric_balances
  for each row execute function public.set_updated_at();

drop trigger if exists fabric_consumptions_set_updated_at on public.fabric_consumptions;
create trigger fabric_consumptions_set_updated_at
  before update on public.fabric_consumptions
  for each row execute function public.set_updated_at();

drop trigger if exists fabric_memos_set_updated_at on public.fabric_memos;
create trigger fabric_memos_set_updated_at
  before update on public.fabric_memos
  for each row execute function public.set_updated_at();

drop trigger if exists fabric_losses_set_updated_at on public.fabric_losses;
create trigger fabric_losses_set_updated_at
  before update on public.fabric_losses
  for each row execute function public.set_updated_at();

drop trigger if exists monthly_settlements_set_updated_at on public.monthly_settlements;
create trigger monthly_settlements_set_updated_at
  before update on public.monthly_settlements
  for each row execute function public.set_updated_at();

-- 함수는 user_profiles 테이블을 참조하므로 테이블 생성 뒤, 정책 생성 전에 만든다.
-- 현재 요청의 테넌트(회사) id.
--  1) JWT 커스텀 클레임(company_id, app_metadata.company_id)
--  2) 없으면 user_profiles 에서 현재 로그인 사용자의 company_id 조회
--     (Supabase 대시보드의 Custom Access Token 훅 설정 없이도 동작하는 fallback)
--  security definer: user_profiles 의 RLS 를 우회해 정책 재귀 평가를 피한다.
create or replace function public.current_company_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
           nullif(auth.jwt() ->> 'company_id', '')::uuid,
           nullif(auth.jwt() -> 'app_metadata' ->> 'company_id', '')::uuid,
           (select p.company_id from public.user_profiles p where p.id = auth.uid())
         );
$$;

comment on function public.current_company_id() is
  '요청의 company_id(JWT 클레임 우선, 없으면 user_profiles). RLS 테넌트 격리 기준값';


alter table public.companies enable row level security;

drop policy if exists companies_self_select on public.companies;
create policy companies_self_select on public.companies
  for select to authenticated
  using (id = public.current_company_id());

drop policy if exists companies_self_update on public.companies;
create policy companies_self_update on public.companies
  for update to authenticated
  using (id = public.current_company_id())
  with check (id = public.current_company_id());

alter table public.user_profiles enable row level security;

drop policy if exists user_profiles_company_select on public.user_profiles;
create policy user_profiles_company_select on public.user_profiles
  for select to authenticated
  using (company_id = public.current_company_id());

drop policy if exists user_profiles_self_update on public.user_profiles;
create policy user_profiles_self_update on public.user_profiles
  for update to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

alter table public.company_settings enable row level security;

drop policy if exists company_settings_tenant on public.company_settings;
create policy company_settings_tenant on public.company_settings
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.common_codes enable row level security;

drop policy if exists common_codes_tenant on public.common_codes;
create policy common_codes_tenant on public.common_codes
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.customers enable row level security;

drop policy if exists customers_tenant on public.customers;
create policy customers_tenant on public.customers
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.items enable row level security;

drop policy if exists items_tenant on public.items;
create policy items_tenant on public.items
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.consumption_standards enable row level security;

drop policy if exists consumption_standards_tenant on public.consumption_standards;
create policy consumption_standards_tenant on public.consumption_standards
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.yarn_transactions enable row level security;

drop policy if exists yarn_transactions_tenant on public.yarn_transactions;
create policy yarn_transactions_tenant on public.yarn_transactions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.yarn_balances enable row level security;

drop policy if exists yarn_balances_tenant on public.yarn_balances;
create policy yarn_balances_tenant on public.yarn_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.yarn_consumptions enable row level security;

drop policy if exists yarn_consumptions_tenant on public.yarn_consumptions;
create policy yarn_consumptions_tenant on public.yarn_consumptions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.yarn_losses enable row level security;

drop policy if exists yarn_losses_tenant on public.yarn_losses;
create policy yarn_losses_tenant on public.yarn_losses
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.beam_transactions enable row level security;

drop policy if exists beam_transactions_tenant on public.beam_transactions;
create policy beam_transactions_tenant on public.beam_transactions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.beam_balances enable row level security;

drop policy if exists beam_balances_tenant on public.beam_balances;
create policy beam_balances_tenant on public.beam_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.sub_material_transactions enable row level security;

drop policy if exists sub_material_transactions_tenant on public.sub_material_transactions;
create policy sub_material_transactions_tenant on public.sub_material_transactions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.sub_material_balances enable row level security;

drop policy if exists sub_material_balances_tenant on public.sub_material_balances;
create policy sub_material_balances_tenant on public.sub_material_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.weaving_logs enable row level security;

drop policy if exists weaving_logs_tenant on public.weaving_logs;
create policy weaving_logs_tenant on public.weaving_logs
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.fabric_outbound enable row level security;

drop policy if exists fabric_outbound_tenant on public.fabric_outbound;
create policy fabric_outbound_tenant on public.fabric_outbound
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.fabric_grades enable row level security;

drop policy if exists fabric_grades_tenant on public.fabric_grades;
create policy fabric_grades_tenant on public.fabric_grades
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.fabric_balances enable row level security;

drop policy if exists fabric_balances_tenant on public.fabric_balances;
create policy fabric_balances_tenant on public.fabric_balances
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.fabric_consumptions enable row level security;

drop policy if exists fabric_consumptions_tenant on public.fabric_consumptions;
create policy fabric_consumptions_tenant on public.fabric_consumptions
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.fabric_memos enable row level security;

drop policy if exists fabric_memos_tenant on public.fabric_memos;
create policy fabric_memos_tenant on public.fabric_memos
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.fabric_losses enable row level security;

drop policy if exists fabric_losses_tenant on public.fabric_losses;
create policy fabric_losses_tenant on public.fabric_losses
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

alter table public.monthly_settlements enable row level security;

drop policy if exists monthly_settlements_tenant on public.monthly_settlements;
create policy monthly_settlements_tenant on public.monthly_settlements
  for all to authenticated
  using (company_id = public.current_company_id())
  with check (company_id = public.current_company_id());

revoke all on all tables in schema public from anon;
revoke all on all tables in schema public from public;

grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to service_role;

grant execute on function public.current_company_id() to authenticated, service_role;
grant execute on function public.set_updated_at() to authenticated, service_role;


-- ===========================================================================
-- 7. 회사(테넌트) 시드 — 한올텍스
-- ===========================================================================
insert into public.companies (code, name, representative_name)
values ('01', '한올텍스', '김창일')
on conflict (code) do nothing;


-- ---------------------------------------------------------------------------
-- 7-2. 이미 만들어 둔 Auth 계정이 있으면 첫 관리자로 연결
--      · 프로필이 하나도 없을 때만 동작합니다(이미 연결돼 있으면 아무 일도 안 함).
--      · 여러 계정이 있으면 가장 먼저 만든 계정이 owner 가 됩니다.
--      · 특정 이메일을 지정하려면 앱의 설정 화면이 만들어 주는 SQL 을 쓰세요.
-- ---------------------------------------------------------------------------
-- 대시보드에서 만든 계정이 "Email not confirmed" 로 로그인되지 않을 때를 위한 처리.
-- 가장 먼저 만든 계정 하나만, 아직 미인증일 때만 인증 처리합니다(그 뒤로는 아무 일도 안 함).
update auth.users u
set email_confirmed_at = coalesce(u.email_confirmed_at, now())
where u.id = (select uu.id from auth.users uu order by uu.created_at asc limit 1)
  and u.email_confirmed_at is null;

insert into public.user_profiles (id, company_id, name, email, role, is_active)
select u.id,
       c.id,
       coalesce(nullif(u.raw_user_meta_data ->> 'name', ''), split_part(coalesce(u.email, ''), '@', 1)),
       u.email,
       'owner',
       true
from auth.users u
cross join public.companies c
where c.code = '01'
  and not exists (select 1 from public.user_profiles)
  and u.id = (select uu.id from auth.users uu order by uu.created_at asc limit 1)
on conflict (id) do nothing;


-- ===========================================================================
-- 8. 새 Auth 사용자 자동 연결 트리거
--    · 첫 번째 사용자 → owner (관리자)
--    · 이후 사용자     → staff (등록·수정 가능, 삭제 불가)
--    · 역할 변경은 user_profiles.role 을 수정하세요.
--      (owner/admin: 전체, manager/staff: 등록·수정, viewer: 조회 전용)
-- ===========================================================================
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_company uuid;
  v_role    text := 'staff';
begin
  select c.id into v_company
  from public.companies c
  order by c.created_at
  limit 1;

  if v_company is null then
    return new;   -- 회사가 아직 없으면 프로필을 만들지 않는다(앱이 안내)
  end if;

  if not exists (
    select 1 from public.user_profiles p
    where p.company_id = v_company and p.role in ('owner', 'admin')
  ) then
    v_role := 'owner';
  end if;

  insert into public.user_profiles (id, company_id, name, email, role, is_active)
  values (
    new.id,
    v_company,
    coalesce(nullif(new.raw_user_meta_data ->> 'name', ''), split_part(coalesce(new.email, ''), '@', 1)),
    new.email,
    v_role,
    true
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

grant execute on function public.handle_new_user() to service_role;


-- ===========================================================================
-- 9. 확인
-- ===========================================================================
-- select count(*) from public.companies;      -- 1
-- select count(*) from public.user_profiles;  -- 계정을 만든 뒤 1 이상
-- select tablename from pg_tables where schemaname = 'public' order by 1;  -- 23개

-- 끝.
