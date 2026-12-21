create table public.flowlane_workspaces(
 workspace bytea primary key, revision uuid not null, settings jsonb not null,
 updated_at timestamptz not null default now());
create table public.flowlane_boards(
 workspace bytea references public.flowlane_workspaces on delete cascade,
 id text, position integer not null, name text not null, activity jsonb not null,
 primary key(workspace,id));
create table public.flowlane_columns(
 workspace bytea, board_id text, id text, position integer not null, title text not null, collapsed boolean not null,
 primary key(workspace,board_id,id),
 foreign key(workspace,board_id) references public.flowlane_boards on delete cascade);
create table public.flowlane_tasks(
 workspace bytea, board_id text, id text, column_id text not null, position integer not null,
 title text not null, details jsonb not null,
 primary key(workspace,board_id,id),
 foreign key(workspace,board_id,column_id) references public.flowlane_columns on delete cascade);
create index flowlane_task_location on public.flowlane_tasks(workspace,board_id,column_id);
alter table public.flowlane_workspaces enable row level security;
revoke all on public.flowlane_workspaces from public,anon,authenticated;
alter table public.flowlane_boards enable row level security;
revoke all on public.flowlane_boards from public,anon,authenticated;
alter table public.flowlane_columns enable row level security;
revoke all on public.flowlane_columns from public,anon,authenticated;
alter table public.flowlane_tasks enable row level security;
revoke all on public.flowlane_tasks from public,anon,authenticated;
create function public.flowlane_load(secret uuid) returns jsonb language sql stable security definer set search_path='' as $$
select jsonb_build_object('revision',w.revision,'data',w.settings || jsonb_build_object('boards',(
 select jsonb_agg(jsonb_build_object('id',b.id,'name',b.name,'activity',b.activity,
 'columns',(select jsonb_agg(jsonb_build_object('id',c.id,'title',c.title,'collapsed',c.collapsed) order by c.position)
 from public.flowlane_columns c where c.workspace=w.workspace and c.board_id=b.id),
 'tasks',coalesce((select jsonb_agg(t.details || jsonb_build_object('id',t.id,'colId',t.column_id,'title',t.title) order by t.position)
 from public.flowlane_tasks t where t.workspace=w.workspace and t.board_id=b.id),'[]'::jsonb))
 order by b.position) from public.flowlane_boards b where b.workspace=w.workspace)))
 from public.flowlane_workspaces w where w.workspace=sha256(uuid_send(secret))
$$;
create function public.flowlane_save(secret uuid, previous uuid, change_id uuid, payload jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare k bytea:=sha256(uuid_send(secret)); rec record;
begin
 if jsonb_typeof(payload) is distinct from 'object' or coalesce(jsonb_array_length(payload->'boards'),0)<1 or octet_length(payload::text)>4000000 then raise exception 'Invalid workspace or size limit exceeded'; end if;
 insert into public.flowlane_workspaces(workspace,revision,settings)
 select k,change_id,payload-'boards' where previous is null on conflict do nothing;
 if not found then
  update public.flowlane_workspaces set revision=change_id,settings=payload-'boards',updated_at=now() where workspace=k and revision=previous;
  if not found then
   if exists(select from public.flowlane_workspaces where workspace=k and revision=change_id) then return change_id; end if;
   raise sqlstate 'PT409' using message='Workspace changed elsewhere';
  end if;
 end if;
 delete from public.flowlane_boards where workspace=k;
 for rec in select value as b,ordinality as pos from jsonb_array_elements(payload->'boards') with ordinality loop
  if coalesce(jsonb_array_length(rec.b->'columns'),0)<1 then raise exception 'Missing columns'; end if;
  insert into public.flowlane_boards values(k,rec.b->>'id',rec.pos,rec.b->>'name',rec.b->'activity');
  insert into public.flowlane_columns select k,rec.b->>'id',value->>'id',ordinality,value->>'title',coalesce((value->>'collapsed')::boolean,false) from jsonb_array_elements(rec.b->'columns') with ordinality;
  insert into public.flowlane_tasks select k,rec.b->>'id',value->>'id',value->>'colId',ordinality,value->>'title',value-array['id','title','colId'] from jsonb_array_elements(rec.b->'tasks') with ordinality;
 end loop;
 return change_id;
end $$;
revoke execute on function public.flowlane_load(uuid),public.flowlane_save(uuid,uuid,uuid,jsonb) from public;
grant execute on function public.flowlane_load(uuid),public.flowlane_save(uuid,uuid,uuid,jsonb) to anon,authenticated;
