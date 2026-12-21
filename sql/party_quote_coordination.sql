-- Preparar después de 752, 768 y 770. Requiere pg_cron.
begin;
set local lock_timeout = '3s';
-- Guardar solo respuestas de fiesta. El cliente puede leer sus quotes por otras rutas.
create schema if not exists party_internal;
revoke all on schema party_internal from public, anon, authenticated;
create table party_internal.answers (
  quote_id uuid primary key references public.quotes on delete cascade,
  reply jsonb not null,
  currency text not null,
  answered_at timestamptz not null default now()
);
revoke all on party_internal.answers from public, anon, authenticated;
alter table public.quotes drop constraint quotes_status_check;
alter table public.quotes add constraint quotes_status_check check
  (status in ('pending','quoted','accepted','rejected','expired','blocked_no_visa','party_answered'));

create function public.client_request_party_quotes(p_event_id uuid, p_version timestamptz,
  p_covered text, p_size text, p_sound text, p_guests integer, p_type text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $$
declare
  ev events;
  party party_proposals;
  item party_proposal_items;
  candidate groups;
  created quotes;
  services jsonb;
  suggestions jsonb;
  recipient_found boolean;
begin
  select * into strict ev from events where id=p_event_id and client_id=auth.uid() for update;
  select * into strict party from party_proposals where event_id=ev.id and status <> 'closed' for update;
  if party.status='requested' then return party.id; end if;
  if party.updated_at is distinct from p_version then raise exception 'party_changed'; end if;
  if ev.status is distinct from 'active' or ev.event_date < current_date or
     coalesce(p_guests,0)<1 or nullif(trim(ev.address),'') is null or
     nullif(trim(ev.event_municipio),'') is null or nullif(trim(ev.event_estado),'') is null
     then raise exception 'party_details'; end if;
  perform pg_advisory_xact_lock(hashtextextended(ev.client_id::text, 42));
  select jsonb_agg(jsonb_build_object('categoria',category,'genero',genre,
    'slot_no',slot_no,'duration_hours',duration_hours,'category_details',category_details))
  into services from party_proposal_items where proposal_id=party.id and item_status='suggested';
  if services is null or jsonb_array_length(services) +
    (select count(*) from quotes where client_id=ev.client_id and created_at>=now()-interval '24 hours') > 15
    then raise exception 'party_limit'; end if;
  suggestions := client_suggest_party(ev.id,services,'strict');
  for item in select * from party_proposal_items where proposal_id=party.id and item_status='suggested'
      order by group_id for update loop
    select * into strict candidate from groups where id=item.group_id for share;
    if not exists (
      select 1 from jsonb_array_elements(suggestions->'servicios') s,
        lateral jsonb_array_elements(jsonb_build_array(s->'sugerido') || coalesce(s->'alternativas','[]')) provider
      where s->>'categoria'=item.category and s->>'genero' is not distinct from item.genre
        and (s->>'slot_no')::int=item.slot_no and provider->>'group_id'=item.group_id::text
    ) or exists (select 1 from quotes where client_id=ev.client_id and group_id=item.group_id
        and event_id=ev.id and status in ('pending','party_answered','quoted','accepted'))
      or (select count(*) from quotes where client_id=ev.client_id and group_id=item.group_id and status='pending')>=3
      then raise exception 'party_provider'; end if;
    insert into quotes(client_id,group_id,event_id,event_type,event_date,event_time,event_address,
      event_municipio,event_estado,duration_hours,num_personas,venue_covered,venue_size,needs_sound,category_details)
    values(ev.client_id,item.group_id,ev.id,coalesce(ev.event_type,p_type),ev.event_date,
      to_char(coalesce(item.start_time,ev.event_time::time),'HH24:MI'),ev.address,ev.event_municipio,
      ev.event_estado,item.duration_hours,p_guests,p_covered,p_size,
      case when item.category in ('comida','renta') then 'no' else p_sound end,item.category_details)
    returning * into created;
    if created.status <> 'pending' then raise exception 'party_provider'; end if;
    update party_proposal_items set quote_id=created.id,item_status='requested',updated_at=now() where id=item.id;
    if (notify_quote_request(created.id)->>'ok') is distinct from 'true' then raise exception 'party_notify'; end if;
    select exists(select 1 from notifications where data->>'quote_id'=created.id::text
        and type='new_quote_request') into recipient_found;
    if not recipient_found then raise exception 'party_notify'; end if;
  end loop;
  update party_proposals set status='requested',requested_at=now(),updated_at=clock_timestamp() where id=party.id;
  return party.id;
end $$;
revoke all on function public.client_request_party_quotes(uuid,timestamptz,text,text,text,int,text) from public,anon;
grant execute on function public.client_request_party_quotes(uuid,timestamptz,text,text,text,int,text) to authenticated;

-- Corre después de los controles de precio y del snapshot de descansos.
create function party_internal.stage() returns trigger language plpgsql security definer
set search_path=pg_catalog,public as $$
declare
  currency text;
  provider groups;
begin
  if not exists(select 1 from party_proposal_items where quote_id=old.id) then
    if new.status='party_answered' then raise exception 'invalid_party'; end if;
    return new;
  end if;
  if new.status='accepted' and old.status not in ('quoted','accepted') then raise exception 'party_incomplete'; end if;
  if old.status='party_answered' and new.status='quoted' and
     not exists(select 1 from party_internal.answers where quote_id=old.id) then return new; end if;
  if new.status='party_answered' or old.status='party_answered' then raise exception 'already_answered'; end if;
  if new.status<>'quoted' or old.status='quoted' then return new; end if;
  select * into strict provider from groups where id=old.group_id for share;
  if old.status<>'pending' or new.total_amount is null or new.total_amount<=0 or
    new.commission_amount is null or new.group_earnings is null or
    new.total_amount<>new.group_earnings+new.commission_amount or
    (case when provider.concierge_mode then exists(select 1 from profiles where id=auth.uid()
      and (role='admin' or (role='admin_ops' and admin_country_scope=country_code_of(provider.country))))
     else provider.owner_id=auth.uid() end) is not true then raise exception 'invalid_party_answer'; end if;
  select currency_code into strict currency from countries where id=provider.country_id;
  insert into party_internal.answers values(old.id,to_jsonb(new),currency,now());
  new := old;
  new.status := 'party_answered';
  return new;
end $$;
create trigger zz_party_stage before update on public.quotes for each row
  when (new.status in ('party_answered','quoted','accepted') or old.status='party_answered')
  execute function party_internal.stage();

create function party_internal.suppress_single() returns trigger language plpgsql security definer
set search_path=pg_catalog,public as $$
begin
  if exists(select 1 from party_proposal_items i join quotes q on q.id=i.quote_id
    where i.quote_id::text=new.data->>'quote_id' and q.client_id=new.user_id) then return null; end if;
  return new;
end $$;
create trigger party_single before insert on public.notifications for each row
  when (new.type='quote_received') execute function party_internal.suppress_single();

-- La publicación se ejecuta después de confirmar las respuestas concurrentes.
create function party_internal.process_party(pid uuid) returns void language plpgsql security definer
set search_path=pg_catalog,public as $$
declare
  party party_proposals;
  ev events;
  remaining int;
  service record;
  totals text;
  released quotes;
begin
  select * into party from party_proposals where id=pid and status='requested'
    and ready_notified_at is null for update skip locked;
  if not found then return; end if;
  select * into strict ev from events where id=party.event_id;
  if ev.status is distinct from 'active' or ev.event_date<current_date then return; end if;
  perform q.id from quotes q join party_proposal_items i on i.quote_id=q.id
    where i.proposal_id=pid and i.item_status='requested' order by q.id for update of q;
  select count(*) filter(where q.status='pending') into remaining
    from party_proposal_items i join quotes q on q.id=i.quote_id
    where i.proposal_id=pid and i.item_status='requested';
  if exists(select 1 from party_proposal_items i left join quotes q on q.id=i.quote_id
    where i.proposal_id=pid and i.item_status in ('suggested','requested')
      and (q.id is null or q.status not in ('pending','party_answered'))) then return; end if;
  if remaining=1 then
    for service in
      select q.id,g.name,g.country,p.phone from party_proposal_items i join quotes q on q.id=i.quote_id
        join groups g on g.id=q.group_id left join profiles p on p.id=g.owner_id
      where i.proposal_id=pid and i.item_status='requested' and q.status='pending'
        and q.escalated_48h_at is null and q.created_at<=now()-interval '48 hours'
        and exists(select 1 from party_proposal_items other where other.proposal_id=pid
          and other.item_status='requested' and other.id<>i.id)
    loop
      insert into notifications(user_id,type,title,body,data)
      select id,'admin_alert','Arma mi fiesta · Falta una cotización',
        format('Los demás ya respondieron. Llama a %s para el evento del %s.',service.name,ev.event_date),
        jsonb_build_object('screen','Notifications','party_followup',true,'quote_id',service.id)
      from profiles where (role='admin' and not admin_is_country_muted(service.country,id))
        or (role='admin_ops' and admin_country_scope=country_code_of(service.country));
      if found then update quotes set escalated_48h_at=now() where id=service.id; end if;
    end loop;
  end if;
  if remaining>0 then return; end if;
  for service in select q.id,a.reply,a.currency,c.currency_code from party_proposal_items i
    join quotes q on q.id=i.quote_id join groups g on g.id=q.group_id
    left join countries c on c.id=g.country_id left join party_internal.answers a on a.quote_id=q.id
    where i.proposal_id=pid and i.item_status='requested'
  loop
    if service.reply is null or service.currency is distinct from service.currency_code then
      raise exception 'party_currency';
    end if;
    released := jsonb_populate_record(null::quotes,service.reply);
    delete from party_internal.answers where quote_id=service.id;
    update quotes set status='quoted',base_price=released.base_price,travel_cost=released.travel_cost,
      price_per_hour=released.price_per_hour,commission_amount=released.commission_amount,
      commission_pct=released.commission_pct,total_amount=released.total_amount,
      group_earnings=released.group_earnings,group_notes=released.group_notes,
      num_integrantes=released.num_integrantes,member_distribution=released.member_distribution,
      overtime_1h_price=released.overtime_1h_price,overtime_2h_price=released.overtime_2h_price,
      overtime_3h_price=released.overtime_3h_price where id=service.id;
  end loop;
  select string_agg(amount::text || ' ' || currency, ' · ' order by currency) into totals from (
    select sum(q.total_amount) amount,c.currency_code currency from party_proposal_items i
    join quotes q on q.id=i.quote_id join groups g on g.id=q.group_id join countries c on c.id=g.country_id
    where i.proposal_id=pid and i.item_status='requested' group by c.currency_code
  ) amounts;
  if totals is null then return; end if;
  update party_proposals set ready_notified_at=now(),updated_at=clock_timestamp() where id=pid;
  insert into notifications(user_id,type,title,body,data) values(ev.client_id,'system',
    'Tu fiesta ya está cotizada','Total cotizado: ' || totals,
    jsonb_build_object('screen','PartyResult','event_id',ev.id));
end $$;

create function party_internal.process_queue() returns void language plpgsql security definer
set search_path=pg_catalog,public as $$
declare pid uuid;
begin
  for pid in select p.id from party_proposals p join events e on e.id=p.event_id
    where p.status='requested' and p.ready_notified_at is null and e.event_date>=current_date
  loop
    begin
      perform party_internal.process_party(pid);
    exception when others then raise warning 'Party %: %',pid,sqlstate;
    end;
  end loop;
end $$;
revoke all on all functions in schema party_internal from public,anon,authenticated;
select cron.schedule('party-quote-publication','* * * * *','select party_internal.process_queue()');

create function public.client_party_result(p_event_id uuid) returns jsonb
language sql stable security definer set search_path=pg_catalog,public as $$
  with entries as (
    select i.position,g.name,i.category,q.id,q.status,q.total_amount,c.currency_code,
      p.ready_notified_at is not null and q.status in ('quoted','accepted')
        and q.total_amount>0 and c.currency_code is not null as visible
    from events e join party_proposals p on p.event_id=e.id join party_proposal_items i on i.proposal_id=p.id
    join quotes q on q.id=i.quote_id join groups g on g.id=q.group_id left join countries c on c.id=g.country_id
    where e.id=p_event_id and e.client_id=auth.uid() and p.status='requested' and i.item_status='requested'
  ), amounts as (
    select currency_code,sum(total_amount) amount from entries group by currency_code
  )
  select jsonb_build_object('ready',ready,'items',(select jsonb_agg(jsonb_build_object(
    'name',name,'category',category,'status',status,'id',id,
    'amount',case when ready then total_amount end,'currency',currency_code) order by position) from entries),
    'totals',case when ready then (select jsonb_object_agg(currency_code,amount) from amounts) end)
  from (select bool_and(visible is true) ready from entries) progress
$$;
revoke all on function public.client_party_result(uuid) from public,anon;
grant execute on function public.client_party_result(uuid) to authenticated;
-- El cliente escoge explícitamente el sustituto. Revalidar al confirmar.
create function public.client_party_replacement(p_quote uuid, p_group uuid default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare
  party party_proposals;
  item party_proposal_items;
  original quotes;
  replacement quotes;
  next_item uuid := gen_random_uuid();
  service jsonb;
  choices jsonb;
begin
  select p.* into strict party from party_proposals p join events e on e.id=p.event_id
    join party_proposal_items i on i.proposal_id=p.id
    where i.quote_id=p_quote and i.item_status='requested' and e.client_id=auth.uid()
      and e.status='active' and p.status='requested' and p.ready_notified_at is null for update of p;
  select * into strict item from party_proposal_items where quote_id=p_quote and item_status='requested';
  select * into strict original from quotes where id=p_quote and client_id=auth.uid()
    and status in ('rejected','expired','blocked_no_visa') and event_date>=current_date for update;
  service := client_suggest_party(party.event_id,jsonb_build_array(jsonb_build_object(
    'categoria',item.category,'genero',item.genre,'slot_no',1,'duration_hours',item.duration_hours,
    'category_details',item.category_details)),'strict')->'servicios'->0;
  select coalesce(jsonb_agg(candidate),'[]') into choices from jsonb_array_elements(
    jsonb_build_array(service->'sugerido') || coalesce(service->'alternativas','[]')) candidate
    where candidate->>'group_id' is not null and not exists (
      select 1 from party_proposal_items used where used.proposal_id=party.id
        and used.group_id::text=candidate->>'group_id');
  if p_group is null then return choices; end if;
  if not exists(select 1 from jsonb_array_elements(choices) c where c->>'group_id'=p_group::text)
    then raise exception 'party_provider'; end if;
  insert into quotes(client_id,group_id,event_id,event_type,event_date,event_time,event_address,
    event_municipio,event_estado,duration_hours,num_personas,venue_covered,venue_size,needs_sound,category_details)
  values(original.client_id,p_group,original.event_id,original.event_type,original.event_date,
    original.event_time,original.event_address,original.event_municipio,original.event_estado,
    original.duration_hours,original.num_personas,original.venue_covered,original.venue_size,
    original.needs_sound,original.category_details) returning * into replacement;
  if replacement.status<>'pending' then raise exception 'party_provider'; end if;
  update party_proposal_items set item_status='replaced',replaced_by_item_id=next_item,
    updated_at=now() where id=item.id;
  insert into party_proposal_items(id,proposal_id,category,genre,slot_no,group_id,quote_id,
    item_status,duration_hours,start_time,category_details,position)
  values(next_item,party.id,item.category,item.genre,item.slot_no,p_group,replacement.id,
    'requested',item.duration_hours,item.start_time,item.category_details,item.position);
  if (notify_quote_request(replacement.id)->>'ok') is distinct from 'true' then raise exception 'party_notify'; end if;
  if not exists(select 1 from notifications where data->>'quote_id'=replacement.id::text and type='new_quote_request')
    then raise exception 'party_notify'; end if;
  update party_proposals set updated_at=clock_timestamp() where id=party.id;
  return jsonb_build_object('ok',true);
end $$;
revoke all on function public.client_party_replacement(uuid,uuid) from public,anon;
grant execute on function public.client_party_replacement(uuid,uuid) to authenticated;
create function public.party_followup_contact(p_quote uuid) returns text
language sql stable security definer set search_path=pg_catalog,public as $$
  select owner.phone from quotes q join groups g on g.id=q.group_id
    join profiles owner on owner.id=g.owner_id join profiles actor on actor.id=auth.uid()
    join party_proposal_items i on i.quote_id=q.id join party_proposals p on p.id=i.proposal_id
  where q.id=p_quote and q.status='pending' and q.escalated_48h_at is not null
    and p.status='requested' and i.item_status='requested' and q.event_date>=current_date
    and (actor.role='admin' or (actor.role='admin_ops' and actor.admin_country_scope=country_code_of(g.country)))
$$;
revoke all on function public.party_followup_contact(uuid) from public,anon;
grant execute on function public.party_followup_contact(uuid) to authenticated;
commit;
