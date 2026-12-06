-- 0003 · Support tickets, live chat and delivery personnel
--
-- 0001 already tracks a parcel: `shipments` and `shipment_events` hold the GIG
-- scans. What it has no room for is the rest of the customer's experience — the
-- question they ask when the parcel is late, the person carrying it, and the
-- conversation that follows. This adds those, and nothing that duplicates what
-- is already there.
--
-- Two rules shape the whole file:
--
--   A customer reaches their own records and nobody else's. That is enforced in
--   row-level security, not in the application, because there will be more than
--   one way into these tables.
--
--   Clocks are measured, never typed in. First response and resolution times are
--   set by triggers on the events that define them, so a metric cannot be made
--   to look better by writing a different number into a column.

-- ───────────────────────────────────────────────── staff and agents

-- 0001 has a single 'admin' role. Support and logistics need to be told apart:
-- a support agent has no business reassigning a rider, and a dispatcher has no
-- business reading a refund conversation.
create type staff_duty as enum ('support', 'logistics', 'finance', 'all');

create table staff_members (
  id         uuid primary key references profiles on delete cascade,
  duty       staff_duty not null default 'support',
  display_name text not null default '',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

comment on table staff_members is
  'Which part of operations a staff profile works in. Separate from profiles.role
   so that adding a duty does not mean touching everyone''s account.';

create or replace function is_staff(p_duty staff_duty default null)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from staff_members m
    where m.id = auth.uid() and m.active
      and (p_duty is null or m.duty = p_duty or m.duty = 'all')
  ) or is_admin()
$$;

-- The person actually carrying the parcel. A GIG rider or an Agora one; the
-- customer sees a name and, where the carrier supports it, a way to call them.
create table delivery_agents (
  id          uuid primary key default gen_random_uuid(),
  full_name   text not null,
  phone       text,
  carrier     text not null default 'gig',
  vehicle     text,
  base_city   text not null default '',
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

alter table shipments add column agent_id uuid references delivery_agents;
alter table shipments add column attempts_made integer not null default 0
  check (attempts_made >= 0);
alter table shipments add column failure_reason text;

comment on column shipments.attempts_made is
  'Delivery attempts. A second failed attempt increments this rather than
   overwriting the first, so a disputed delivery is answerable from the record.';

create index on shipments (agent_id);

-- ───────────────────────────────────────────────── what the customer is told

-- The carrier has eight internal stages. A buyer needs five plain phrases, and
-- the two should not be the same vocabulary: operations can rename a stage, or
-- add one, without changing what anyone is told.
create or replace function customer_delivery_status(p_stage ship_stage, p_order order_status)
returns text language sql immutable as $$
  select case
    when p_order = 'cancelled'                       then 'Cancelled'
    when p_stage = 'cancelled'                       then 'Cancelled'
    when p_stage = 'failed'                          then 'Delivery failed'
    when p_stage = 'delivered'                       then 'Delivered'
    when p_stage in ('transit', 'arrived', 'out')    then 'On the way'
    when p_stage = 'picked'                          then 'Dispatched'
    when p_stage = 'booked' and p_order = 'held'     then 'Ready for dispatch'
    when p_order = 'held'                            then 'Processing'
    when p_order = 'awaiting_payment'                then 'Awaiting payment'
    else 'Order confirmed' end
$$;

comment on function customer_delivery_status is
  'The eight carrier stages mapped onto the words a buyer reads. One source for
   that wording, rather than a case statement in every client.';

-- ───────────────────────────────────────────────── support tickets

create type ticket_category as enum
  ('order', 'payment', 'delivery', 'account', 'transaction', 'refund', 'general');
create type ticket_priority as enum ('low', 'normal', 'high', 'urgent');
create type ticket_state as enum
  ('open', 'in_progress', 'awaiting_customer', 'resolved', 'closed');

create sequence ticket_number_seq;

create table support_tickets (
  id              uuid primary key default gen_random_uuid(),
  number          text not null unique
                    default 'AG-T-' || lpad(nextval('ticket_number_seq')::text, 5, '0'),
  customer_id     uuid not null references profiles on delete cascade,
  order_id        text references orders on delete set null,
  category        ticket_category not null default 'general',
  priority        ticket_priority not null default 'normal',
  status          ticket_state not null default 'open',
  subject         text not null check (length(trim(subject)) between 1 and 160),
  agent_id        uuid references profiles,
  -- Measured by trigger, never written by a caller. See below.
  first_response_at timestamptz,
  resolved_at     timestamptz,
  satisfaction    smallint check (satisfaction between 1 and 5),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create index on support_tickets (customer_id, created_at desc);
create index on support_tickets (status) where status in ('open', 'in_progress');
create index on support_tickets (agent_id) where agent_id is not null;
create index on support_tickets (order_id) where order_id is not null;

create type message_author as enum ('customer', 'agent', 'system');

create table ticket_messages (
  id         uuid primary key default gen_random_uuid(),
  ticket_id  uuid not null references support_tickets on delete cascade,
  author     message_author not null,
  author_id  uuid references profiles,
  body       text not null check (length(trim(body)) > 0),
  -- An internal note is a note to a colleague. It is never shown to the
  -- customer, and it deliberately does not stop the first-response clock.
  internal   boolean not null default false,
  attachments text[] not null default '{}',
  created_at timestamptz not null default now()
);

create index on ticket_messages (ticket_id, created_at);

-- A customer's own message can never be internal: the flag exists to hide text
-- from them, and hiding their own words from them makes no sense.
alter table ticket_messages add constraint customer_messages_are_never_internal
  check (not (author = 'customer' and internal));

/**
 * The response clocks.
 *
 * first_response_at is set by the first *public* agent reply. An internal note
 * leaves it null, because a note to a colleague has not answered anybody.
 * Resolution is cleared when a ticket reopens, so a resolved date never sits on
 * an open ticket.
 */
create or replace function ticket_message_clocks() returns trigger
language plpgsql as $$
begin
  update support_tickets t
     set first_response_at = case
           when t.first_response_at is null and new.author = 'agent' and not new.internal
             then new.created_at else t.first_response_at end,
         -- A customer writing back reopens a resolved ticket. They are telling
         -- you it was not resolved.
         status = case
           when new.author = 'customer' and t.status in ('resolved', 'closed') then 'open'
           when new.author = 'customer' and t.status = 'awaiting_customer' then 'in_progress'
           else t.status end,
         resolved_at = case
           when new.author = 'customer' and t.status in ('resolved', 'closed') then null
           else t.resolved_at end,
         updated_at = now()
   where t.id = new.ticket_id;
  return new;
end $$;

create trigger ticket_message_clocks after insert on ticket_messages
  for each row execute function ticket_message_clocks();

create or replace function ticket_status_clocks() returns trigger
language plpgsql as $$
begin
  if new.status in ('resolved', 'closed') and old.status not in ('resolved', 'closed') then
    new.resolved_at := now();
  elsif new.status not in ('resolved', 'closed') then
    new.resolved_at := null;
  end if;
  new.updated_at := now();
  return new;
end $$;

create trigger ticket_status_clocks before update on support_tickets
  for each row execute function ticket_status_clocks();

-- How long a ticket may wait before it is late, by priority. An urgent payment
-- problem and a general enquiry are not the same promise.
create or replace function ticket_overdue_after(p ticket_priority)
returns interval language sql immutable as $$
  select case p
    when 'urgent' then interval '1 hour'
    when 'high'   then interval '4 hours'
    else interval '24 hours' end
$$;

create view ticket_board as
select
  t.*,
  p.full_name as customer_name,
  p.phone     as customer_phone,
  a.full_name as agent_name,
  (select count(*) from ticket_messages m
    where m.ticket_id = t.id and not m.internal) as message_count,
  (select max(m.created_at) from ticket_messages m where m.ticket_id = t.id) as last_message_at,
  (t.first_response_at is null
     and t.status not in ('resolved', 'closed')
     and now() - t.created_at > ticket_overdue_after(t.priority)) as overdue,
  case when t.first_response_at is null then null
       else extract(epoch from t.first_response_at - t.created_at)::bigint / 60 end
    as first_response_mins,
  case when t.resolved_at is null then null
       else extract(epoch from t.resolved_at - t.created_at)::bigint / 60 end
    as resolution_mins
from support_tickets t
join profiles p on p.id = t.customer_id
left join profiles a on a.id = t.agent_id;

comment on view ticket_board is
  'Tickets with their measured clocks. `overdue` compares the wait against the
   promise for that priority rather than one flat threshold for everything.';

-- ───────────────────────────────────────────────── live chat

create type chat_state as enum ('waiting', 'active', 'closed');

create table chat_conversations (
  id          uuid primary key default gen_random_uuid(),
  customer_id uuid not null references profiles on delete cascade,
  agent_id    uuid references profiles,
  state       chat_state not null default 'waiting',
  ticket_id   uuid references support_tickets on delete set null,
  created_at  timestamptz not null default now(),
  last_message_at timestamptz not null default now()
);

create index on chat_conversations (customer_id, last_message_at desc);
create index on chat_conversations (state) where state <> 'closed';

create table chat_messages (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references chat_conversations on delete cascade,
  author          message_author not null,
  author_id       uuid references profiles,
  body            text not null check (length(trim(body)) > 0),
  image_url       text,
  read_at         timestamptz,
  created_at      timestamptz not null default now()
);

create index on chat_messages (conversation_id, created_at);

-- Who is waiting is decided by who spoke last, not by a field somebody has to
-- remember to set.
create or replace function chat_touch() returns trigger
language plpgsql as $$
begin
  update chat_conversations c
     set last_message_at = new.created_at,
         state = case
           when new.author = 'customer' and c.state <> 'closed' then 'waiting'::chat_state
           when new.author = 'agent' then 'active'::chat_state
           else c.state end,
         agent_id = case when new.author = 'agent' then coalesce(c.agent_id, new.author_id)
                         else c.agent_id end
   where c.id = new.conversation_id;
  return new;
end $$;

create trigger chat_touch after insert on chat_messages
  for each row execute function chat_touch();

-- Is anyone actually there? The app asks this before offering live chat, and
-- shows the offline message and a ticket form when the answer is no.
create or replace function support_is_online() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from staff_members m
    where m.active and m.duty in ('support', 'all')
  )
$$;

/**
 * Turns a conversation into a ticket, carrying the transcript across so the
 * customer does not have to explain it twice.
 */
create or replace function escalate_chat(p_conversation uuid, p_subject text, p_category ticket_category)
returns support_tickets language plpgsql security definer set search_path = public as $$
declare
  c chat_conversations;
  t support_tickets;
  transcript text;
begin
  select * into c from chat_conversations where id = p_conversation;
  if c is null then raise exception 'Conversation not found'; end if;
  if not (c.customer_id = auth.uid() or is_staff('support')) then
    raise exception 'Not your conversation';
  end if;
  if c.ticket_id is not null then
    select * into t from support_tickets where id = c.ticket_id;
    return t;   -- already escalated; escalating twice would split the thread
  end if;

  insert into support_tickets (customer_id, category, subject)
  values (c.customer_id, p_category, left(coalesce(nullif(trim(p_subject), ''), 'Escalated from chat'), 160))
  returning * into t;

  select string_agg(
           case when m.author = 'customer' then 'Customer: ' else 'Agent: ' end || m.body,
           E'\n' order by m.created_at)
    into transcript
    from chat_messages m where m.conversation_id = c.id;

  insert into ticket_messages (ticket_id, author, body)
  values (t.id, 'system', 'Escalated from live chat.' ||
          coalesce(E'\n\n' || transcript, ''));

  update chat_conversations set ticket_id = t.id where id = c.id;
  return t;
end $$;

-- ───────────────────────────────────────────────── notifications

create type notice_kind as enum (
  'order_dispatched', 'order_on_the_way', 'order_delivered', 'delivery_delayed',
  'delivery_failed', 'ticket_created', 'ticket_reply', 'ticket_status', 'chat_reply');

create table notifications (
  id          uuid primary key default gen_random_uuid(),
  profile_id  uuid not null references profiles on delete cascade,
  kind        notice_kind not null,
  title       text not null,
  body        text not null default '',
  -- Where tapping it goes. One of these is set, and the app routes on it.
  order_id    text references orders on delete cascade,
  ticket_id   uuid references support_tickets on delete cascade,
  conversation_id uuid references chat_conversations on delete cascade,
  read_at     timestamptz,
  created_at  timestamptz not null default now()
);

create index on notifications (profile_id, created_at desc);
create index on notifications (profile_id) where read_at is null;

comment on table notifications is
  'A notification nobody can act on is noise, so each one carries the record it
   refers to and the app opens that record directly.';

create or replace function notify(
  p_profile uuid, p_kind notice_kind, p_title text, p_body text default '',
  p_order text default null, p_ticket uuid default null, p_conversation uuid default null)
returns void language sql security definer set search_path = public as $$
  insert into notifications (profile_id, kind, title, body, order_id, ticket_id, conversation_id)
  values (p_profile, p_kind, p_title, p_body, p_order, p_ticket, p_conversation)
$$;

-- Tell the customer when their ticket is answered or its status moves. Done in
-- the database so every route into the table raises the same notification.
create or replace function notify_ticket_reply() returns trigger
language plpgsql security definer set search_path = public as $$
declare t support_tickets;
begin
  if new.author <> 'agent' or new.internal then return new; end if;
  select * into t from support_tickets where id = new.ticket_id;
  perform notify(t.customer_id, 'ticket_reply', 'Support replied to ' || t.number,
                 left(new.body, 120), null, t.id, null);
  return new;
end $$;

create trigger notify_ticket_reply after insert on ticket_messages
  for each row execute function notify_ticket_reply();

create or replace function notify_chat_reply() returns trigger
language plpgsql security definer set search_path = public as $$
declare c chat_conversations;
begin
  if new.author <> 'agent' then return new; end if;
  select * into c from chat_conversations where id = new.conversation_id;
  perform notify(c.customer_id, 'chat_reply', 'Support replied', left(new.body, 120),
                 null, null, c.id);
  return new;
end $$;

create trigger notify_chat_reply after insert on chat_messages
  for each row execute function notify_chat_reply();

-- Delivery milestones. Fired from the shipment row so a GIG scan and a manual
-- admin change both reach the customer the same way.
create or replace function notify_shipment_stage() returns trigger
language plpgsql security definer set search_path = public as $$
declare buyer uuid; says text;
begin
  if new.stage is not distinct from old.stage then return new; end if;
  select o.buyer_id into buyer from orders o where o.id = new.order_id;
  if buyer is null then return new; end if;
  says := customer_delivery_status(new.stage, 'held');

  if new.stage = 'picked' then
    perform notify(buyer, 'order_dispatched', 'Your order has been dispatched',
                   'It is on its way to you.', new.order_id);
  elsif new.stage in ('transit', 'out') then
    perform notify(buyer, 'order_on_the_way', 'Your order is on the way', says, new.order_id);
  elsif new.stage = 'delivered' then
    perform notify(buyer, 'order_delivered', 'Your order was delivered',
                   'Confirm it arrived as described so the seller can be paid.', new.order_id);
  elsif new.stage = 'failed' then
    perform notify(buyer, 'delivery_failed', 'Delivery could not be completed',
                   coalesce(new.failure_reason, 'We will try again.'), new.order_id);
  end if;
  return new;
end $$;

create trigger notify_shipment_stage after update on shipments
  for each row execute function notify_shipment_stage();

-- ───────────────────────────────────────────────── who can see what

alter table staff_members      enable row level security;
alter table delivery_agents    enable row level security;
alter table support_tickets    enable row level security;
alter table ticket_messages    enable row level security;
alter table chat_conversations enable row level security;
alter table chat_messages      enable row level security;
alter table notifications      enable row level security;

create policy "staff read staff" on staff_members for select using (id = auth.uid() or is_admin());
create policy "admin writes staff" on staff_members for all using (is_admin());

-- A customer sees the agent carrying their parcel, and nobody else's roster.
create policy "agent on my delivery" on delivery_agents for select using (
  is_staff('logistics') or exists (
    select 1 from shipments s join orders o on o.id = s.order_id
    where s.agent_id = delivery_agents.id and o.buyer_id = auth.uid()));
create policy "logistics manages agents" on delivery_agents for all using (is_staff('logistics'));

create policy "my tickets" on support_tickets for select
  using (customer_id = auth.uid() or is_staff('support'));
create policy "i open my ticket" on support_tickets for insert
  with check (customer_id = auth.uid() and status = 'open');
-- A customer cannot reassign, reprioritise or resolve their own ticket. Those
-- are support's to decide, and a self-resolved ticket is not a measurement.
create policy "support edits tickets" on support_tickets for update using (is_staff('support'));

-- The internal flag is enforced here, not in the client. This is the single
-- line that keeps an internal note off a customer's screen.
create policy "messages i may read" on ticket_messages for select using (
  is_staff('support') or (not internal and exists (
    select 1 from support_tickets t
    where t.id = ticket_id and t.customer_id = auth.uid())));

create policy "i reply to my ticket" on ticket_messages for insert with check (
  (is_staff('support') and author in ('agent', 'system'))
  or (author = 'customer' and not internal and exists (
    select 1 from support_tickets t
    where t.id = ticket_id and t.customer_id = auth.uid())));

create policy "my conversations" on chat_conversations for select
  using (customer_id = auth.uid() or is_staff('support'));
create policy "i start a chat" on chat_conversations for insert
  with check (customer_id = auth.uid());
create policy "support manages chats" on chat_conversations for update using (is_staff('support'));

create policy "my chat messages" on chat_messages for select using (exists (
  select 1 from chat_conversations c
  where c.id = conversation_id and (c.customer_id = auth.uid() or is_staff('support'))));
create policy "i send chat messages" on chat_messages for insert with check (
  (is_staff('support') and author = 'agent')
  or (author = 'customer' and exists (
    select 1 from chat_conversations c
    where c.id = conversation_id and c.customer_id = auth.uid())));

create policy "my notifications" on notifications for select using (profile_id = auth.uid());
create policy "i mark mine read" on notifications for update using (profile_id = auth.uid());

-- The app subscribes to these for live updates.
alter publication supabase_realtime add table
  support_tickets, ticket_messages, chat_conversations, chat_messages, notifications;

-- ───────────────────────────────────────────────── operations figures

create view delivery_board as
select
  s.id, s.order_id, s.waybill, s.stage, s.service, s.price_kobo,
  s.attempts_made, s.failure_reason, s.eta, s.updated_at,
  o.status as order_status,
  customer_delivery_status(s.stage, o.status) as customer_status,
  o.ship_name, o.ship_phone, o.ship_address, o.ship_city, o.ship_state,
  o.dispatched_at, o.delivered_at,
  g.full_name as agent_name, g.phone as agent_phone,
  case when o.delivered_at is not null and o.dispatched_at is not null
       then extract(epoch from o.delivered_at - o.dispatched_at)::bigint / 3600 end as transit_hours,
  (s.stage in ('transit', 'out') and o.dispatched_at < now() - interval '3 days') as delayed
from shipments s
join orders o on o.id = s.order_id
left join delivery_agents g on g.id = s.agent_id;

create or replace function support_metrics()
returns table (
  total bigint, open bigint, in_progress bigint, awaiting bigint,
  resolved bigint, overdue bigint, unassigned bigint,
  avg_first_response_mins bigint, avg_resolution_mins bigint, satisfaction numeric)
language sql stable as $$
  select
    count(*),
    count(*) filter (where status = 'open'),
    count(*) filter (where status = 'in_progress'),
    count(*) filter (where status = 'awaiting_customer'),
    count(*) filter (where status in ('resolved', 'closed')),
    count(*) filter (where overdue),
    count(*) filter (where agent_id is null and status not in ('resolved', 'closed')),
    avg(first_response_mins)::bigint,
    avg(resolution_mins)::bigint,
    round(avg(satisfaction), 2)
  from ticket_board
$$;

create or replace function logistics_metrics()
returns table (
  total bigint, pending_dispatch bigint, on_the_way bigint, delivered bigint,
  failed bigint, delayed bigint, avg_transit_hours bigint, completion_pct integer)
language sql stable as $$
  select
    count(*),
    count(*) filter (where stage in ('booked')),
    count(*) filter (where stage in ('transit', 'arrived', 'out')),
    count(*) filter (where stage = 'delivered'),
    count(*) filter (where stage in ('failed', 'cancelled')),
    count(*) filter (where delayed),
    avg(transit_hours)::bigint,
    -- Measured against finished deliveries only. Counting parcels still in
    -- transit as failures would make a healthy week look like a bad one.
    case when count(*) filter (where stage in ('delivered', 'failed', 'cancelled')) = 0 then null
         else (100 * count(*) filter (where stage = 'delivered')
               / count(*) filter (where stage in ('delivered', 'failed', 'cancelled')))::integer end
  from delivery_board
$$;

create view agent_performance as
select
  g.id, g.full_name, g.phone, g.carrier, g.base_city, g.active,
  count(s.*) filter (where s.stage in ('transit', 'arrived', 'out')) as carrying,
  count(s.*) filter (where s.stage = 'delivered') as delivered,
  count(s.*) filter (where s.stage = 'failed')    as failed,
  case when count(s.*) filter (where s.stage in ('delivered', 'failed')) = 0 then null
       else (100 * count(s.*) filter (where s.stage = 'delivered')
             / count(s.*) filter (where s.stage in ('delivered', 'failed')))::integer end
    as completion_pct
from delivery_agents g
left join shipments s on s.agent_id = g.id
group by g.id;
