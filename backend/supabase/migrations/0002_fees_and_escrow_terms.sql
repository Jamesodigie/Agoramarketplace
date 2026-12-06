-- 0002 · Agora's fee, what the processor takes, and the release clock
--
-- Three things 0001 had nowhere to put:
--
--   1. Agora's own fee. 0001 charged the seller 5% in application code
--      (AGORA_COMMISSION) and charged the buyer nothing. The schedule approved on
--      6 December 2026 is 2.5% from each side plus a flat ₦150 on the buyer's half.
--      A fee nobody can see in the database is a fee nobody can audit.
--
--   2. What Bachs actually took. Without it, margin is a guess. The November brief
--      guessed, and its stated margin was more than double the real one.
--
--   3. A release clock measured in days rather than hours, with a backstop for
--      parcels the carrier never confirms.
--
-- Money becomes integer kobo. 2.5% of ₦2,999 is ₦74.975, and in whole naira that
-- fraction has nowhere to go; Bachs settles in kobo regardless. Existing rows are
-- multiplied by 100, which is exact.

-- ───────────────────────────────────────────────── money becomes kobo

-- `total` is a generated column over subtotal and delivery_fee, so it has to go
-- before either can be renamed, and comes back at the end of this section.
alter table orders drop column total;

alter table products  rename column price        to price_kobo;
alter table orders    rename column subtotal     to subtotal_kobo;
alter table orders    rename column delivery_fee to delivery_fee_kobo;
alter table shipments rename column price        to price_kobo;

update products  set price_kobo        = price_kobo * 100;
update orders    set subtotal_kobo     = subtotal_kobo * 100,
                     delivery_fee_kobo = delivery_fee_kobo * 100;
update shipments set price_kobo        = price_kobo * 100;

comment on column products.price_kobo       is 'Integer kobo. ₦1 = 100.';
comment on column orders.subtotal_kobo      is 'Product value, integer kobo. Excludes fees and delivery.';
comment on column orders.delivery_fee_kobo  is 'Quoted to the buyer by GIG, integer kobo.';
comment on column shipments.price_kobo      is 'Integer kobo.';

-- Items are a jsonb snapshot of what was bought, priced at the time. Older rows
-- hold naira; the flag says which, so nothing has to guess later.
alter table orders add column items_in_kobo boolean not null default false;
comment on column orders.items_in_kobo is
  'False on rows written before migration 0002, whose items[].price is in naira.';

-- ───────────────────────────────────────────────── Agora's fee

alter table orders
  add column buyer_fee_kobo  integer not null default 0 check (buyer_fee_kobo  >= 0),
  add column seller_fee_kobo integer not null default 0 check (seller_fee_kobo >= 0);

comment on column orders.buyer_fee_kobo  is 'Agora''s fee added on top of the product price. Rate plus the flat component.';
comment on column orders.seller_fee_kobo is 'Agora''s fee deducted from the seller''s proceeds. Rate only.';

-- What the buyer is actually charged. Generated, so it cannot drift from its parts
-- and no caller has to remember the formula.
alter table orders
  add column charged_total_kobo integer
  generated always as (subtotal_kobo + buyer_fee_kobo + delivery_fee_kobo) stored;

comment on column orders.charged_total_kobo is
  'What the buyer pays at checkout: product value + Agora''s buyer fee + delivery.';

-- ───────────────────────────────────────────────── what the processor took

alter table orders
  add column collection_cost_kobo integer check (collection_cost_kobo >= 0),
  add column payout_cost_kobo     integer check (payout_cost_kobo     >= 0),
  add column payment_method       text
    check (payment_method in ('card', 'bank_transfer', 'virtual_account'));

comment on column orders.collection_cost_kobo is
  'What Bachs charged to collect the payment. Null until the payment settles.';
comment on column orders.payout_cost_kobo is
  'What Bachs charged to pay the seller. Null until the payout is sent.';
comment on column orders.payment_method is
  'How the buyer paid. On Bachs a transfer is 1.5% capped at ₦2,000 and a card is 2%
   with no published cap, so this is the difference between a known cost and an
   unbounded one on a large order.';

-- Margin per order, once both sides have settled. A view rather than a stored
-- column because every input can arrive late and out of order.
create view order_margins as
select
  o.id,
  o.status,
  o.subtotal_kobo,
  o.buyer_fee_kobo,
  o.seller_fee_kobo,
  (o.buyer_fee_kobo + o.seller_fee_kobo)::bigint as fee_income_kobo,
  o.collection_cost_kobo,
  o.payout_cost_kobo,
  o.payment_method,
  case
    when o.collection_cost_kobo is null then null
    else (o.buyer_fee_kobo + o.seller_fee_kobo
          - o.collection_cost_kobo
          - coalesce(o.payout_cost_kobo, 0))::bigint
  end as margin_kobo
from orders o;

comment on view order_margins is
  'Agora''s fee income less what Bachs took. Null margin means the payment has not
   settled yet, which is different from a margin of zero.';

-- ───────────────────────────────────────────────── the release clock

-- 0001 released 72 hours after delivery. The approved terms are seven days from
-- confirmed delivery, and a parcel the carrier never confirms escalates to a human
-- at twenty-one days from dispatch rather than paying out on a guess.
alter table orders
  add column dispatched_at   timestamptz,
  add column release_due_at  timestamptz,
  add column escalated_at    timestamptz,
  add column refund_reason   text;

comment on column orders.release_due_at is
  'When the hold expires and the seller is paid without the buyer confirming.
   Set from delivered_at, never from paid_at: a clock started at payment pays the
   seller while the parcel is still moving, on exactly the orders where escrow
   is meant to matter.';
comment on column orders.escalated_at is
  'Set when an order passes the backstop without a confirmed delivery. Escalation
   is a person looking at it, not a payment.';

create index on orders (release_due_at) where released_at is null;
create index on orders (dispatched_at)  where delivered_at is null;

-- ───────────────────────────────────────────────── settings

-- The fee lived in an environment variable, where changing it leaves no trace and
-- nobody can answer "what were we charging in March". One row per setting, and the
-- change is visible in the table.
create table settings (
  key         text primary key,
  value       jsonb not null,
  description text not null default '',
  updated_at  timestamptz not null default now(),
  updated_by  uuid references profiles
);

alter table settings enable row level security;
create policy "staff read settings"  on settings for select using (is_admin());
create policy "staff write settings" on settings for all    using (is_admin());

insert into settings (key, value, description) values
  ('fees.buyer_rate_bp',    '250'::jsonb,   'Agora''s fee on the buyer, basis points. 250 = 2.5%'),
  ('fees.seller_rate_bp',   '250'::jsonb,   'Agora''s fee on the seller, basis points. 250 = 2.5%'),
  ('fees.buyer_flat_kobo',  '15000'::jsonb, 'Flat component of the buyer fee, kobo. ₦150'),
  ('fees.minimum_order_kobo','0'::jsonb,    'Orders below this are refused. 0 disables the floor'),
  ('release.hold_days',     '7'::jsonb,     'Days from confirmed delivery to automatic release'),
  ('release.backstop_days', '21'::jsonb,    'Days from dispatch before an unconfirmed order escalates'),
  ('payments.preferred_method', '"bank_transfer"'::jsonb,
     'Default checkout method. Transfer is 1.5% capped at ₦2,000; card is 2% uncapped')
on conflict (key) do nothing;

create or replace function setting_int(k text) returns integer
language sql stable as $$ select (value #>> '{}')::integer from settings where key = k $$;

-- ───────────────────────────────────────────────── quoting a fee

-- One definition of the fee, callable from SQL and mirrored in the edge functions'
-- fee module. Rounding is half away from zero, declared here once so that two
-- parts of the system cannot round a half-kobo in opposite directions.
create or replace function quote_fees(p_subtotal_kobo integer)
returns table (buyer_fee_kobo integer, seller_fee_kobo integer)
language sql stable as $$
  select
    (round(p_subtotal_kobo * setting_int('fees.buyer_rate_bp')::numeric / 10000)
      + setting_int('fees.buyer_flat_kobo'))::integer,
    round(p_subtotal_kobo * setting_int('fees.seller_rate_bp')::numeric / 10000)::integer
$$;

comment on function quote_fees is
  'Agora''s fee on one order. The buyer''s half carries the flat component because
   the processor''s own flat charge does not scale down, and without it every small
   order costs Agora money.';

-- What the seller receives. Delivery was collected for GIG and is not the
-- seller's, and the payout cost is Agora's to bear, not the seller's.
create or replace function seller_proceeds_kobo(p_order_id text)
returns integer language sql stable as $$
  select (subtotal_kobo - seller_fee_kobo)::integer from orders where id = p_order_id
$$;

-- ───────────────────────────────────────────────── backfilling what exists

-- Rows written before this migration were quoted under the old terms: 5% from the
-- seller, nothing from the buyer. They keep those terms. Rewriting history to the
-- new schedule would mean telling a seller they were charged something they were
-- not, so the old rate is recorded explicitly rather than recomputed.
update orders
   set seller_fee_kobo = round(subtotal_kobo * 0.05)::integer
 where seller_fee_kobo = 0
   and status <> 'awaiting_payment';

-- Orders already delivered get a release date under the old 72-hour rule, so the
-- change of terms does not retroactively hold money that was due.
update orders
   set release_due_at = delivered_at + interval '72 hours'
 where delivered_at is not null
   and release_due_at is null;
