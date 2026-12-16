create table public.michelon_push_devices (
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  endpoint text not null check (length(endpoint) between 20 and 1024),
  p256dh text not null check (p256dh ~ '^[A-Za-z0-9_-]{87}$'),
  auth_key text not null check (auth_key ~ '^[A-Za-z0-9_-]{22}$'),
  primary key (user_id, endpoint)
);
alter table public.michelon_push_devices enable row level security;
revoke all on public.michelon_push_devices from public, anon, authenticated;
grant select, insert, update, delete on public.michelon_push_devices to authenticated, service_role;
create policy michelon_push_owner on public.michelon_push_devices to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

create table public.michelon_push_deliveries (
  user_id uuid not null,
  endpoint text not null,
  event_id text not null,
  departure timestamptz not null,
  lead_hours integer not null,
  claimed_at timestamptz not null default now(),
  sent_at timestamptz,
  primary key (user_id, endpoint, event_id, departure, lead_hours),
  foreign key (user_id, endpoint) references public.michelon_push_devices on delete cascade
);
alter table public.michelon_push_deliveries enable row level security;
revoke all on public.michelon_push_deliveries from public, anon, authenticated;
grant select, insert, update, delete on public.michelon_push_deliveries to service_role;

create function public.michelon_push_config()
returns jsonb language sql security definer set search_path = '' as $$
  select decrypted_secret::jsonb from vault.decrypted_secrets where name = 'michelon_agenda_push_config';
$$;
revoke all on function public.michelon_push_config() from public, anon, authenticated;
grant execute on function public.michelon_push_config() to service_role;

create function public.michelon_push_claim()
returns table (
  user_id uuid, endpoint text, event_id text, departure timestamptz, lead_hours integer,
  claimed_at timestamptz, p256dh text, auth_key text
) language sql set search_path = '' as $$
  with states as materialized (
    select s.user_id, s.dados from public.michelon_estado_usuario s
    where exists (select 1 from public.michelon_push_devices d where d.user_id = s.user_id)
  ), trips as (
    select s.user_id, 'viagem-' || (t.item->>'id') || '-' || p.ordinality as event_id,
      p.period->>'availabilityStart' as starts
    from states s
    cross join lateral jsonb_array_elements(s.dados->'trips') t(item)
    cross join lateral jsonb_array_elements(
      case when jsonb_typeof(t.item->'availabilityPeriods') = 'array'
          then (select jsonb_agg(jsonb_build_object('availabilityStart', r->>'start'))
                from jsonb_array_elements(t.item->'availabilityPeriods') r)
        else jsonb_build_array(t.item) end
    ) with ordinality p(period, ordinality)
    where (t.item->>'status' = 'Pago' or t.item->>'status' like 'Reserva confirmada%')
      and t.item->>'availabilityAllDay' is distinct from 'true'
    union all
    select s.user_id, 'pacote-' || (p.item->>'id') || '-' || (t.slot->>'id'), t.slot->>'availabilityStart'
    from states s
    cross join lateral jsonb_array_elements(s.dados->'pacotes') p(item)
    cross join lateral jsonb_array_elements(p.item->'slots') t(slot)
    where t.slot->>'status' = 'Agendada'
  ), departures as (
    select t.user_id,t.event_id,case when pg_input_is_valid(t.starts,'timestamp with time zone')
      and t.starts ~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}.*(Z|[+-]\d{2}:\d{2})$'
      then t.starts::timestamptz end as departure
    from trips t where t.event_id is not null
  ), pending as (
    select distinct d.user_id,d.endpoint,t.event_id,t.departure,notice.lead_hours
    from departures t join public.michelon_push_devices d on d.user_id=t.user_id
    cross join (values (24, interval '6 hours'),(1, interval '1 hour')) notice(lead_hours,grace)
    where t.departure>now() and now() >= t.departure - notice.lead_hours * interval '1 hour'
      and now() < t.departure - notice.lead_hours * interval '1 hour' + notice.grace
      and not exists (
        select 1 from public.michelon_push_deliveries l
        where (l.user_id,l.endpoint,l.event_id,l.departure,l.lead_hours)=
              (d.user_id,d.endpoint,t.event_id,t.departure,notice.lead_hours)
          and (l.sent_at is not null or l.claimed_at >= now() - interval '3 minutes')
      )
    order by t.departure limit 40
  ), claimed as (
    insert into public.michelon_push_deliveries as l (user_id,endpoint,event_id,departure,lead_hours)
      select p.user_id,p.endpoint,p.event_id,p.departure,p.lead_hours from pending p
    on conflict on constraint michelon_push_deliveries_pkey do update set claimed_at=now()
      where l.sent_at is null and l.claimed_at < now() - interval '3 minutes'
    returning l.*
  )
  select c.user_id,c.endpoint,c.event_id,c.departure,c.lead_hours,c.claimed_at,d.p256dh,d.auth_key
    from claimed c join public.michelon_push_devices d using (user_id,endpoint);
$$;
revoke all on function public.michelon_push_claim() from public, anon, authenticated;
grant execute on function public.michelon_push_claim() to service_role;
alter function public.michelon_push_claim() security definer;
create extension if not exists pg_cron;
create extension if not exists pg_net;
select cron.schedule('michelon-agenda-push','* * * * *',$job$
  select net.http_post(
    url := 'https://tabdtuujeuwplckpzjvm.supabase.co/functions/v1/michelon-agenda-push',
    headers := jsonb_build_object('Content-Type','application/json','x-michelon-cron',public.michelon_push_config()->>'token'),
    timeout_milliseconds := 20000
  );
$job$);
select cron.schedule('michelon-agenda-push-cleanup','15 6 * * *',$job$
  delete from public.michelon_push_deliveries where departure < now() - interval '7 days';
$job$);
