-- Run against the existing DRE booking schema.
drop trigger if exists publish_split_reservations on public.michelon_estado_usuario;
drop function if exists michelon_private.publish_split_reservations();
do $migration$
declare
  definition text := pg_get_functiondef('michelon_booking_private.slots(jsonb)'::regprocedure);
  anchor text := $anchor$  if coalesce(t->>'availabilityStart','')<>'' and$anchor$;
begin
  if strpos(definition, 'availabilityPeriods') > 0 then return; end if;
  if strpos(definition, anchor) = 0 or strpos(definition, 'dt date;') = 0 then
    raise exception 'A função de agenda tem outra versão.';
  end if;
  definition := replace(definition, 'dt date;', 'dt date; first_start timestamptz; first_end timestamptz; second_start timestamptz; second_end timestamptz;');
  execute replace(definition, anchor, $split$  if jsonb_typeof(t->'availabilityPeriods') = 'array' then
   if jsonb_array_length(t->'availabilityPeriods') <> 2 then
    raise exception 'Informe os dois períodos da reserva.';
   end if;
   first_start := (t->'availabilityPeriods'->0->>'start')::timestamptz;
   first_end := (t->'availabilityPeriods'->0->>'end')::timestamptz;
   second_start := (t->'availabilityPeriods'->1->>'start')::timestamptz;
   second_end := (t->'availabilityPeriods'->1->>'end')::timestamptz;
   if (first_start < first_end and first_end < second_start and second_start < second_end
       and first_start = (t->>'availabilityStart')::timestamptz
       and second_end = (t->>'availabilityEnd')::timestamptz
       and (first_start at time zone 'America/Sao_Paulo')::date = (t->>'outboundDate')::date
       and (first_end at time zone 'America/Sao_Paulo')::date = (t->>'outboundDate')::date
       and (second_start at time zone 'America/Sao_Paulo')::date = (t->>'pickupDate')::date
       and (second_end at time zone 'America/Sao_Paulo')::date = (t->>'pickupDate')::date) is not true then
    raise exception 'Confira o início e o fim da ocupação na ida e na volta.';
   end if;
   start_at := first_start; end_at := first_end; return next;
   trip_key := 'retorno:' || trip_key;
   start_at := second_start; end_at := second_end; return next;
   continue;
  end if;
$split$ || anchor);
end;
$migration$;
